'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { WebSocket } = require('ws');
const { loadConfig } = require('../src/config');
const { createApp } = require('../src/app');
const { encodeRecord, decodeRecords } = require('../src/http-transport');

const ADMIN_TOKEN = 'test-admin-token-0123456789abcdef';
const VECTORS = JSON.parse(fs.readFileSync(path.join(__dirname, '..', '..', '..', 'docs', 'test-vectors.json'), 'utf8'));
const DEFAULT_CLIENT = { platform: 'watchos', app: '1.0.0', protocol: 1 };

function vector(name) {
  const v = VECTORS.cases.find((c) => c.name === name);
  if (!v) throw new Error('unknown vector ' + name);
  return v;
}

function isObj(v) {
  return v && typeof v === 'object' && !Array.isArray(v);
}

function deepMerge(target, src) {
  for (const [k, v] of Object.entries(src || {})) {
    if (isObj(v) && isObj(target[k])) deepMerge(target[k], v);
    else target[k] = v;
  }
  return target;
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

/**
 * Start a backend on an ephemeral port with a temporary database.
 * opts.manualClock: inject a controllable clock (srv.clock.advance(ms)).
 * opts.config: deep-merged config overrides. opts.env: extra env vars.
 * opts.host: bind address (default 127.0.0.1); srv.url always uses 127.0.0.1.
 */
async function startServer(opts = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wptt-test-'));
  const policyFile = path.join(dir, 'privacy-policy.md');
  fs.writeFileSync(policyFile, '# Testrichtlinie\n\nNur ein Test.\n');
  const config = loadConfig({
    ADMIN_TOKEN,
    TOKEN_SECRET: 'f'.repeat(64),
    DB_PATH: path.join(dir, 'test.db'),
    POLICY_FILE: policyFile,
    POLICY_VERSION: '1.0',
    DSGVO_ENABLED: 'false',
    LOG_LEVEL: 'minimalLOG',
    ...(opts.env || {}),
  });
  config.logQuiet = true;
  config.rateLimit.globalMax = 1000000;
  config.rateLimit.authMax = 1000000;
  config.httpTransport.pollTimeoutMs = 300;
  deepMerge(config, opts.config || {});

  let clock = null;
  let now = Date.now;
  if (opts.manualClock) {
    clock = {
      t: Date.now(),
      advance(ms) {
        this.t += ms;
      },
    };
    now = () => clock.t;
  }

  const backend = createApp(config, { now });
  const addr = await backend.listen(0, opts.host || '127.0.0.1');
  const url = `http://127.0.0.1:${addr.port}`;
  const wsUrl = `ws://127.0.0.1:${addr.port}/v1/radio`;

  const srv = {
    backend,
    config,
    clock,
    dir,
    url,
    wsUrl,
    policyFile,
    clients: [],
    async api(method, p, { body, token, headers = {}, raw } = {}) {
      const h = { ...headers };
      if (token) h.authorization = `Bearer ${token}`;
      let payload;
      if (raw !== undefined) {
        payload = raw;
      } else if (body !== undefined) {
        h['content-type'] = 'application/json';
        payload = typeof body === 'string' ? body : JSON.stringify(body);
      }
      const res = await fetch(url + p, { method, headers: h, body: payload });
      const text = await res.text();
      let json = null;
      try {
        json = JSON.parse(text);
      } catch {
        json = null;
      }
      return { status: res.status, body: json, text, headers: res.headers };
    },
    admin(method, p, body) {
      return srv.api(method, p, { body, headers: { 'x-admin-token': ADMIN_TOKEN } });
    },
    async close() {
      for (const c of srv.clients) c.terminate();
      await backend.close();
      fs.rmSync(dir, { recursive: true, force: true });
    },
  };
  return srv;
}

// Auto-assigned call numbers come from 200-399; tests use explicit numbers outside this range.
let numberCounter = 199;
function nextNumber() {
  numberCounter = numberCounter >= 399 ? 200 : numberCounter + 1;
  return numberCounter;
}

/** Create an invite via the admin API and return the plain code. */
async function adminInvite(srv, role = 'user', extra = {}) {
  const r = await srv.admin('POST', '/admin/invites', { role, ...extra });
  if (r.status !== 200) throw new Error('invite failed: ' + r.text);
  return r.body.data.invite;
}

/** Create a user (via admin invite + redeem). Returns { token, user, device }. */
async function createUser(srv, { role = 'user', name, number, platform = 'android', deviceName } = {}) {
  const invite = await adminInvite(srv, role);
  const callNumber = number || nextNumber();
  const r = await srv.api('POST', '/v1/auth/redeem', {
    body: {
      code: invite.code,
      displayName: name || `User ${callNumber}`,
      callNumber,
      policyVersion: srv.backend.policy.getVersion(),
      device: { platform, name: deviceName || `Device ${callNumber}` },
    },
  });
  if (r.status !== 200) throw new Error('redeem failed: ' + r.text);
  return { token: r.body.data.deviceToken, user: r.body.data.user, device: r.body.data.device };
}

/** Add another device (enroll code flow) for an existing user. */
async function addDevice(srv, ownerToken, platform = 'watchos', name = 'Watch') {
  const c = await srv.api('POST', '/v1/devices/enroll-code', { token: ownerToken });
  if (c.status !== 200) throw new Error('enroll-code failed: ' + c.text);
  const r = await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: c.body.data.enrollCode, device: { platform, name } } });
  if (r.status !== 200) throw new Error('enroll failed: ' + r.text);
  return { token: r.body.data.deviceToken, device: r.body.data.device };
}

/**
 * Message queue with predicate waiting, used by the WebSocket and HTTPS
 * fallback test clients.
 */
class Inbox {
  constructor() {
    this.items = [];
    this.waiters = [];
  }

  push(item) {
    for (let i = 0; i < this.waiters.length; i++) {
      const w = this.waiters[i];
      if (w.pred(item)) {
        this.waiters.splice(i, 1);
        clearTimeout(w.timer);
        w.resolve(item);
        return;
      }
    }
    this.items.push(item);
  }

  waitFor(pred, timeoutMs = 2000, label = 'message') {
    const idx = this.items.findIndex(pred);
    if (idx >= 0) return Promise.resolve(this.items.splice(idx, 1)[0]);
    return new Promise((resolve, reject) => {
      const w = { pred, resolve, reject, timer: null };
      w.timer = setTimeout(() => {
        const i = this.waiters.indexOf(w);
        if (i >= 0) this.waiters.splice(i, 1);
        reject(new Error(`timeout waiting for ${label}; queued: ${JSON.stringify(this.items.map((m) => (Buffer.isBuffer(m) ? `<bin ${m.length}>` : m))).slice(0, 800)}`));
      }, timeoutMs);
      this.waiters.push(w);
    });
  }

  async expectNone(pred, ms = 150, label = 'message') {
    await sleep(ms);
    const found = this.items.find(pred);
    if (found) throw new Error(`unexpected ${label}: ${Buffer.isBuffer(found) ? found.toString('hex') : JSON.stringify(found)}`);
  }

  drain() {
    const items = this.items;
    this.items = [];
    return items;
  }
}

/** WebSocket radio test client. */
class WsClient {
  constructor(ws) {
    this.ws = ws;
    this.json = new Inbox();
    this.bin = new Inbox();
    this.closed = null;
    this.closeWaiters = [];
    ws.on('message', (data, isBinary) => {
      if (isBinary) this.bin.push(Buffer.from(data));
      else this.json.push(JSON.parse(data.toString('utf8')));
    });
    ws.on('close', (code, reason) => {
      this.closed = { code, reason: reason.toString() };
      for (const r of this.closeWaiters) r(this.closed);
      this.closeWaiters = [];
    });
    ws.on('error', () => {});
  }

  static connect(srv, { headers } = {}) {
    return new Promise((resolve, reject) => {
      const ws = new WebSocket(srv.wsUrl, { headers });
      const client = new WsClient(ws);
      srv.clients.push(client);
      ws.once('open', () => resolve(client));
      ws.once('unexpected-response', (req, res) => {
        let body = '';
        res.on('data', (c) => (body += c));
        res.on('end', () => {
          const err = new Error('unexpected response ' + res.statusCode);
          err.statusCode = res.statusCode;
          err.body = body;
          reject(err);
        });
      });
      ws.once('error', reject);
    });
  }

  /** Connect + authenticate; resolves with auth_ok. */
  static async open(srv, token, client = DEFAULT_CLIENT) {
    const c = await WsClient.connect(srv);
    const ok = await c.auth(token, client);
    if (ok.type !== 'auth_ok') throw new Error('auth failed: ' + JSON.stringify(ok));
    c.authOk = ok;
    return c;
  }

  send(obj) {
    this.ws.send(JSON.stringify(obj));
  }

  sendRaw(text) {
    this.ws.send(text);
  }

  sendBinary(buf) {
    this.ws.send(buf, { binary: true });
  }

  auth(token, client = DEFAULT_CLIENT) {
    this.send({ type: 'auth', token, client });
    return this.json.waitFor((m) => m.type === 'auth_ok' || m.type === 'auth_error', 2000, 'auth result');
  }

  next(type, timeoutMs = 2000, extra = () => true) {
    return this.json.waitFor((m) => m.type === type && extra(m), timeoutMs, type);
  }

  nextBinary(timeoutMs = 2000) {
    return this.bin.waitFor(() => true, timeoutMs, 'binary frame');
  }

  expectNo(type, ms = 150) {
    return this.json.expectNone((m) => m.type === type, ms, type);
  }

  expectNoBinary(ms = 150) {
    return this.bin.expectNone(() => true, ms, 'binary frame');
  }

  waitClose(timeoutMs = 2000) {
    if (this.closed) return Promise.resolve(this.closed);
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('timeout waiting for close')), timeoutMs);
      this.closeWaiters.push((c) => {
        clearTimeout(timer);
        resolve(c);
      });
    });
  }

  terminate() {
    try {
      this.ws.terminate();
    } catch {
      /* ignore */
    }
  }

  close() {
    this.ws.close();
    return this.waitClose();
  }
}

/** HTTPS fallback transport test client (PROTOCOL 9.6). */
class HttpRadioClient {
  constructor(srv, token) {
    this.srv = srv;
    this.token = token;
    this.cursor = 0;
    this.json = new Inbox();
    this.bin = new Inbox();
    this.polling = false;
    this.stopped = false;
  }

  async open(client = DEFAULT_CLIENT) {
    const r = await this.srv.api('POST', '/v1/radio/http/session', { token: this.token, body: { client } });
    if (r.status === 200) this.sessionId = r.body.data.sessionId;
    return r;
  }

  /** One downstream call. Returns { status, cursorStart, records }. */
  async down(cursor = this.cursor, token = this.token) {
    const res = await fetch(`${this.srv.url}/v1/radio/http/${this.sessionId}/down?cursor=${cursor}`, {
      headers: { authorization: `Bearer ${token}` },
    });
    const buf = Buffer.from(await res.arrayBuffer());
    if (res.status !== 200) {
      let body = null;
      try {
        body = JSON.parse(buf.toString('utf8'));
      } catch {
        body = null;
      }
      return { status: res.status, body, records: [] };
    }
    const start = Number(res.headers.get('x-cursor-start'));
    const decoded = decodeRecords(buf);
    if (!decoded) throw new Error('malformed downstream records');
    const records = decoded.map((r, i) => ({
      seq: start + i,
      type: r.type,
      json: r.type === 1 ? JSON.parse(r.body.toString('utf8')) : null,
      buf: r.type === 2 ? Buffer.from(r.body) : null,
    }));
    if (records.length) this.cursor = records[records.length - 1].seq + 1;
    return { status: 200, cursorStart: start, records, contentType: res.headers.get('content-type') };
  }

  /** Background long-poll loop feeding the inboxes. */
  startPolling() {
    if (this.polling) return;
    this.polling = true;
    const loop = async () => {
      while (!this.stopped) {
        let r;
        try {
          r = await this.down();
        } catch {
          break;
        }
        if (r.status !== 200) {
          this.lastStatus = r.status;
          break;
        }
        for (const rec of r.records) {
          if (rec.type === 1) this.json.push(rec.json);
          else this.bin.push(rec.buf);
        }
      }
      this.polling = false;
    };
    this.loopPromise = loop();
  }

  async stop() {
    this.stopped = true;
    if (this.loopPromise) await this.loopPromise;
  }

  /** Upstream: records = [{ json } | { frame }] */
  async up(records, token = this.token) {
    const raw = Buffer.concat(
      records.map((r) => (r.frame ? encodeRecord(2, r.frame) : encodeRecord(1, Buffer.from(JSON.stringify(r.json), 'utf8'))))
    );
    return this.srv.api('POST', `/v1/radio/http/${this.sessionId}/up`, {
      token,
      raw,
      headers: { 'content-type': 'application/octet-stream' },
    });
  }

  send(obj) {
    return this.up([{ json: obj }]);
  }

  next(type, timeoutMs = 3000, extra = () => true) {
    return this.json.waitFor((m) => m.type === type && extra(m), timeoutMs, type);
  }

  nextBinary(timeoutMs = 3000) {
    return this.bin.waitFor(() => true, timeoutMs, 'binary frame');
  }
}

module.exports = {
  ADMIN_TOKEN,
  VECTORS,
  DEFAULT_CLIENT,
  vector,
  sleep,
  startServer,
  adminInvite,
  createUser,
  addDevice,
  nextNumber,
  WsClient,
  HttpRadioClient,
  Inbox,
};
