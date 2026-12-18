'use strict';

const express = require('express');
const { rateLimit } = require('express-rate-limit');
const crypto = require('crypto');
const { log, shortId } = require('./logger');
const { ok, fail, bearerToken } = require('./http-util');
const { CLOSE_TIMEOUT } = require('./radio');

const RECORD_JSON = 0x01;
const SESSION_PATH_RE = /^\/v1\/radio\/http\/([^/]+)(?:\/(down|up))?\/?$/i;
const RECORD_AUDIO = 0x02;
const RECORD_HEADER_LEN = 5;

/** Encode one record: type(1) || length(4, uint32 BE) || body */
function encodeRecord(type, body) {
  const header = Buffer.alloc(RECORD_HEADER_LEN);
  header[0] = type;
  header.writeUInt32BE(body.length, 1);
  return Buffer.concat([header, body]);
}

/** Decode a sequence of records. Returns [{ type, body }] or null if malformed. */
function decodeRecords(buf) {
  const out = [];
  let off = 0;
  while (off < buf.length) {
    if (buf.length - off < RECORD_HEADER_LEN) return null;
    const type = buf[off];
    const len = buf.readUInt32BE(off + 1);
    off += RECORD_HEADER_LEN;
    if (len > buf.length - off) return null;
    if (type !== RECORD_JSON && type !== RECORD_AUDIO) return null;
    out.push({ type, body: buf.subarray(off, off + len) });
    off += len;
  }
  return out;
}

const AUTH_ERROR_MAP = {
  invalid_token: [401, 'unauthorized'],
  banned: [403, 'banned'],
  policy_required: [403, 'policy_required'],
  protocol_unsupported: [400, 'protocol_unsupported'],
  too_many_sessions: [409, 'too_many_sessions'],
};

/**
 * HTTPS fallback transport (PROTOCOL 9.6) for watchOS when low-level
 * networking (WebSocket) is not available. Same messages as the WebSocket,
 * wrapped in records; downstream via long-lived streamed GET with a cursor,
 * upstream via POST of record batches.
 */
function createHttpTransport({ radio, config, now = Date.now }) {
  const hc = config.httpTransport;
  /** sessionId -> transport state */
  const hsessions = new Map();

  // Own limiter per authenticated session (PROTOCOL 9.6). Runs after
  // sessionAuth, so the key is a real session and not an attacker-chosen id.
  const radioLimiter = rateLimit({
    windowMs: config.rateLimit.radioHttpWindowMs,
    limit: config.rateLimit.radioHttpMax,
    standardHeaders: 'draft-7',
    legacyHeaders: false,
    keyGenerator: (req) => 'radio-http:' + req.hs.id,
    handler: (req, res) => {
      log('http', 'attackLOG', 'HTTPS fallback rate limit hit for session', shortId(req.hs.id));
      fail(res, 429, 'rate_limited');
    },
  });

  // ---------------------------------------------------------------------------
  // Downstream buffer
  // ---------------------------------------------------------------------------

  function prune(hs) {
    const t = now();
    while (hs.queue.length && (hs.queue.length > hc.bufferRecords || t - hs.queue[0].at > hc.bufferMs)) {
      hs.queue.shift();
    }
  }

  function enqueue(hs, type, body) {
    if (hs.closed) return;
    hs.queue.push({ seq: hs.nextSeq++, buf: encodeRecord(type, body), at: now() });
    prune(hs);
    flushDown(hs);
  }

  function writeHeaders(d, startSeq) {
    d.res.writeHead(200, {
      'Content-Type': 'application/octet-stream',
      'Cache-Control': 'no-store',
      'X-Cursor-Start': String(startSeq),
    });
    d.headersSent = true;
  }

  function finishDown(hs, d) {
    if (d.done) return;
    d.done = true;
    clearTimeout(d.timer);
    try {
      if (!d.headersSent) writeHeaders(d, d.next);
      d.res.end();
    } catch {
      /* client already gone */
    }
    if (hs.down === d) hs.down = null;
    hs.lastDownAt = now();
    if (!hs.closed) radio.touch(hs.session);
  }

  function flushDown(hs) {
    const d = hs.down;
    if (!d || d.done) return;
    if (hs.queue.length) {
      const first = hs.queue[0].seq;
      if (d.next < first) d.next = first; // older records were lost (buffer limit)
      for (let i = d.next - first; i < hs.queue.length; i++) {
        const e = hs.queue[i];
        if (!d.headersSent) writeHeaders(d, e.seq);
        d.res.write(e.buf);
        d.written += e.buf.length;
        d.next = e.seq + 1;
        if (d.written >= hc.maxResponseBytes) {
          finishDown(hs, d);
          return;
        }
      }
    }
    if (hs.closed) finishDown(hs, d);
  }

  function makeConn(hs) {
    return {
      sendJson(obj) {
        enqueue(hs, RECORD_JSON, Buffer.from(JSON.stringify(obj), 'utf8'));
      },
      sendBinary(buf) {
        enqueue(hs, RECORD_AUDIO, buf);
      },
      close(code, reason) {
        if (hs.closed) return;
        hs.closed = { code, reason, at: now() };
        flushDown(hs);
      },
    };
  }

  // ---------------------------------------------------------------------------
  // Routes
  // ---------------------------------------------------------------------------

  const router = express.Router();

  /** POST /v1/radio/http/session: authenticate, create a radio session. */
  router.post('/session', (req, res) => {
    const token = bearerToken(req);
    const client = req.body && typeof req.body === 'object' ? req.body.client : undefined;
    const hs = {
      id: null,
      tokenHash: crypto.createHash('sha256').update(String(token || '')).digest(),
      session: null,
      queue: [],
      nextSeq: 0,
      down: null,
      closed: null,
      lastDownAt: now(),
    };
    const result = radio.openSession({ token, client, transport: 'http', conn: makeConn(hs) });
    if (!result.ok) {
      const [status, error] = AUTH_ERROR_MAP[result.reason] || [400, 'bad_request'];
      return fail(res, status, error);
    }
    hs.id = result.session.id;
    hs.session = result.session;
    hsessions.set(hs.id, hs);
    const { type: _type, ...authOk } = result.authOk;
    ok(res, { ...authOk, pollTimeoutMs: hc.pollTimeoutMs });
    radio.activate(result.session);
  });

  /** The transport session for sessionId if the bearer token belongs to it, else null. */
  function authorizedSession(sessionId, token) {
    if (!token || typeof sessionId !== 'string') return null;
    const hs = hsessions.get(sessionId);
    if (!hs) return null;
    const given = crypto.createHash('sha256').update(token).digest();
    return crypto.timingSafeEqual(given, hs.tokenHash) ? hs : null;
  }

  /** Resolve :sessionId and check that the bearer token belongs to its device. */
  function sessionAuth(req, res, next) {
    const token = bearerToken(req);
    if (!token) return fail(res, 401, 'unauthorized');
    if (!hsessions.has(req.params.sessionId)) return fail(res, 404, 'not_found');
    const hs = authorizedSession(req.params.sessionId, token);
    if (!hs) {
      log('http', 'attackLOG', 'HTTPS fallback: token does not match session', shortId(req.params.sessionId));
      return fail(res, 401, 'unauthorized');
    }
    req.hs = hs;
    next();
  }

  /** GET /v1/radio/http/:sessionId/down?cursor=<n>: streamed records. */
  router.get('/:sessionId/down', sessionAuth, radioLimiter, (req, res) => {
    const hs = req.hs;
    let cursor = 0;
    if (req.query.cursor !== undefined) {
      if (typeof req.query.cursor !== 'string' || !/^\d{1,15}$/.test(req.query.cursor)) {
        return fail(res, 400, 'bad_request', 'cursor must be a non-negative integer');
      }
      cursor = Number(req.query.cursor);
    }
    // Records below the cursor were received by the client
    while (hs.queue.length && hs.queue[0].seq < cursor) hs.queue.shift();
    prune(hs);

    if (hs.closed && !(hs.queue.length && hs.queue[hs.queue.length - 1].seq >= cursor)) {
      hsessions.delete(hs.id);
      return fail(res, 404, 'not_found', 'session_closed');
    }

    if (hs.down) finishDown(hs, hs.down); // only one downstream request per session
    hs.lastDownAt = now();
    if (!hs.closed) radio.touch(hs.session);

    const d = { res, next: Math.min(cursor, hs.nextSeq), written: 0, headersSent: false, timer: null, done: false };
    hs.down = d;
    d.timer = setTimeout(() => finishDown(hs, d), hc.pollTimeoutMs);
    res.on('close', () => {
      if (d.done) return;
      d.done = true;
      clearTimeout(d.timer);
      if (hs.down === d) hs.down = null;
      hs.lastDownAt = now();
      if (!hs.closed) radio.touch(hs.session);
    });
    flushDown(hs);
  });

  /** POST /v1/radio/http/:sessionId/up: a sequence of records. */
  router.post(
    '/:sessionId/up',
    sessionAuth,
    radioLimiter,
    express.raw({ type: () => true, limit: hc.maxUpBytes }),
    (req, res) => {
      const hs = req.hs;
      if (hs.closed) return fail(res, 404, 'not_found', 'session_closed');
      const body = Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0);
      if (!Buffer.isBuffer(req.body) && req.body !== undefined && Object.keys(req.body).length) {
        return fail(res, 400, 'bad_request', 'body must be application/octet-stream records');
      }
      const records = decodeRecords(body);
      if (!records) return fail(res, 400, 'bad_request', 'malformed records');
      radio.touch(hs.session);
      for (const r of records) {
        if (hs.closed) break;
        if (r.type === RECORD_AUDIO) {
          radio.handleFrame(hs.session, r.body);
          continue;
        }
        let msg;
        try {
          msg = JSON.parse(r.body.toString('utf8'));
        } catch {
          msg = null; // -> bad_message (rate limited like any control message)
        }
        radio.handleControl(hs.session, msg);
      }
      ok(res, { records: records.length });
    }
  );

  /** DELETE /v1/radio/http/:sessionId: end the session. */
  router.delete('/:sessionId', sessionAuth, radioLimiter, (req, res) => {
    const hs = req.hs;
    if (!hs.closed) {
      hs.closed = { code: 1000, reason: 'closed', at: now() };
      radio.disconnect(hs.session);
    }
    if (hs.down) finishDown(hs, hs.down);
    hsessions.delete(hs.id);
    ok(res, { closed: true });
  });

  // ---------------------------------------------------------------------------
  // Maintenance
  // ---------------------------------------------------------------------------

  /** Idle expiry (no downstream call for idleTimeoutMs), tombstones, buffer limits. */
  function sweep() {
    const t = now();
    for (const hs of [...hsessions.values()]) {
      if (hs.closed) {
        if (t - hs.closed.at > hc.closedGraceMs) {
          if (hs.down) finishDown(hs, hs.down);
          hsessions.delete(hs.id);
        }
        continue;
      }
      if (!hs.down && t - hs.lastDownAt > hc.idleTimeoutMs) {
        log('radio', 'debugLOG', `HTTPS fallback session idle: user ${shortId(hs.session.userId)}`);
        hs.closed = { code: CLOSE_TIMEOUT, reason: 'timeout', at: t };
        radio.disconnect(hs.session);
        hsessions.delete(hs.id);
        continue;
      }
      prune(hs);
    }
  }

  function closeAll() {
    for (const hs of hsessions.values()) {
      if (hs.down) finishDown(hs, hs.down);
    }
    hsessions.clear();
  }

  /**
   * True for a request of an existing session with the matching bearer token
   * (GET down, POST up, DELETE). Used at app level, before routing, to exempt
   * exactly these requests from the global per-IP limiter: unknown session
   * ids, wrong tokens and POST .../session stay under the global limiter.
   * Matching mirrors Express routing (case-insensitive, optional trailing slash).
   */
  function isAuthenticatedSessionRequest(req) {
    const m = SESSION_PATH_RE.exec(req.path);
    if (!m) return false;
    const op = (m[2] || '').toLowerCase();
    const method = req.method;
    if (!((op === 'down' && method === 'GET') || (op === 'up' && method === 'POST') || (op === '' && method === 'DELETE'))) {
      return false;
    }
    let sessionId;
    try {
      sessionId = decodeURIComponent(m[1]);
    } catch {
      return false;
    }
    return authorizedSession(sessionId, bearerToken(req)) !== null;
  }

  return { router, sweep, closeAll, isAuthenticatedSessionRequest, count: () => hsessions.size };
}

module.exports = { createHttpTransport, encodeRecord, decodeRecords, RECORD_JSON, RECORD_AUDIO };
