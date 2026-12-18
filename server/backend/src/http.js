'use strict';

const express = require('express');
const helmet = require('helmet');
const cors = require('cors');
const { rateLimit } = require('express-rate-limit');
const { log, shortId } = require('./logger');
const { ok, fail, bearerToken, isLoopbackAddress } = require('./http-util');
const { normalizeInviteCode, sha256Hex, PAIRING_CODE_RE } = require('./tokens');
const {
  isCallNumber,
  isRole,
  normalizeDisplayName,
  normalizeDevice,
  normalizeNote,
  isPlainObject,
} = require('./validate');
const { toPublicUser, NumberTakenError } = require('./users');
const { toPublicDevice } = require('./devices');
const {
  canCreateRole,
  canManageInvites,
  toCreatedInvite,
  toListedInvite,
  parseExpiresInHours,
} = require('./invites');

/** Public/info endpoints: no user data, always allowed over plain HTTP. */
const PUBLIC_PATHS = new Set(['/health', '/server-status', '/privacy-policy']);

/**
 * POST /v1/pairing/poll as Express routes it (case-insensitive, optional
 * trailing slash).
 */
function isPairingPollRequest(req) {
  return req.method === 'POST' && /^\/v1\/pairing\/poll\/?$/i.test(req.path);
}

class BrowserOriginError extends Error {
  constructor() {
    super('Browser requests not allowed');
    this.code = 'browser_origin';
  }
}

class RedeemRaceError extends Error {}

/**
 * Express application: security middleware (helmet, CORS rejecting browser
 * Origins, rate limiters, DSGVO HTTPS enforcement) and all REST routes.
 */
function createHttpApp(deps) {
  const {
    db,
    config,
    users,
    invites,
    devices,
    pairing,
    policy,
    dsgvo,
    radio,
    httpTransport,
    adminRouter,
    services,
    getAudioProfile,
  } = deps;

  const app = express();
  app.disable('x-powered-by');

  // Trust X-Forwarded-Proto / X-Forwarded-For only from a loopback peer
  // (Traefik on the same host, see install.sh). A client that reaches the
  // backend directly (e.g. BIND_HOST=0.0.0.0) cannot spoof its IP or HTTPS:
  // req.ip / req.protocol then come from the socket. Same rule as the
  // WebSocket upgrade path in app.js.
  app.set('trust proxy', 'loopback');

  // Security headers
  app.use(helmet());

  // CORS policy: reject requests from browsers (native apps send no Origin)
  app.use(
    cors({
      origin: (origin, cb) => {
        if (!origin) return cb(null, true);
        return cb(new BrowserOriginError());
      },
    })
  );

  // DSGVO HTTPS enforcement: when compliance mode is enabled, reject any
  // request that did not arrive via HTTPS (through Traefik). Exempt: public
  // info endpoints and loopback connections (admin CLI service.sh).
  app.use((req, res, next) => {
    if (PUBLIC_PATHS.has(req.path)) return next();
    if (isLoopbackAddress(req.ip)) return next();
    if (dsgvo.isEnabled() && req.protocol !== 'https') {
      log('http', 'attackLOG', `DSGVO: rejected non-HTTPS request ${req.method} ${req.path} from ${req.ip}`);
      return fail(
        res,
        403,
        'https_required',
        'HTTPS required | DSGVO compliance mode is active. Connect via https:// through the reverse proxy.'
      );
    }
    return next();
  });

  // Global rate limiter (per IP). Exempt, because they have their own limiter:
  // - requests of an authenticated HTTPS fallback session (token checked
  //   here already, so unknown session ids and wrong tokens still count)
  // - POST /v1/pairing/poll: decided at the route once the body is parsed
  //   (known pairing -> per-pairing limiter, otherwise this limiter)
  // An exempted request that ends in an error before reaching its own
  // limiter (e.g. malformed JSON) is counted here after all (error handler).
  const globalLimiter = rateLimit({
    windowMs: config.rateLimit.windowMs,
    limit: config.rateLimit.globalMax,
    standardHeaders: 'draft-7',
    legacyHeaders: false,
    skip: (req) => {
      if (req.forceGlobalLimit) return false;
      const exempt = httpTransport.isAuthenticatedSessionRequest(req) || isPairingPollRequest(req);
      if (exempt) req.globalLimitSkipped = true;
      return exempt;
    },
    handler: (req, res) => {
      log('http', 'attackLOG', `Global rate limit hit: ${req.ip} ${req.method} ${req.path}`);
      fail(res, 429, 'rate_limited');
    },
  });
  app.use(globalLimiter);

  // Watch pairing poll: per active pairing (the watch polls every
  // pollIntervalMs for up to 5 minutes)
  const pairingPollLimiter = rateLimit({
    windowMs: config.rateLimit.pairingPollWindowMs,
    limit: config.rateLimit.pairingPollMax,
    standardHeaders: 'draft-7',
    legacyHeaders: false,
    keyGenerator: (req) => 'pairing-poll:' + sha256Hex(req.body.pairingId),
    handler: (req, res) => {
      log('auth', 'attackLOG', `Pairing poll rate limit hit: ${req.ip}`);
      fail(res, 429, 'rate_limited');
    },
  });

  function pollLimiter(req, res, next) {
    const pairingId = isPlainObject(req.body) ? req.body.pairingId : undefined;
    if (typeof pairingId === 'string' && pairing.isKnownPairing(pairingId)) return pairingPollLimiter(req, res, next);
    req.forceGlobalLimit = true; // unknown pairing: counts against the global per-IP limit
    return globalLimiter(req, res, next);
  }

  // Auth-specific rate limiter (stricter, like KRT: 20 requests per 15 min)
  const authLimiter = rateLimit({
    windowMs: config.rateLimit.windowMs,
    limit: config.rateLimit.authMax,
    standardHeaders: 'draft-7',
    legacyHeaders: false,
    handler: (req, res) => {
      log('auth', 'attackLOG', `Auth rate limit hit: ${req.ip} ${req.path}`);
      fail(res, 429, 'rate_limited');
    },
  });

  app.use(express.json({ limit: config.bodyLimit }));

  // ---------------------------------------------------------------------------
  // Auth helpers
  // ---------------------------------------------------------------------------

  function requireAuth(req, res, next) {
    const token = bearerToken(req);
    if (!token) return fail(res, 401, 'unauthorized');
    const auth = devices.authenticate(token);
    if (!auth) {
      log('auth', 'attackLOG', `Invalid device token from ${req.ip} for ${req.method} ${req.path}`);
      return fail(res, 401, 'unauthorized');
    }
    if (dsgvo.isBanned(auth.user.id)) return fail(res, 403, 'banned');
    req.auth = auth;
    return next();
  }

  function requirePolicy(req, res, next) {
    if (!dsgvo.hasPolicyAcceptance(req.auth.user.id, policy.getVersion())) {
      return fail(res, 403, 'policy_required');
    }
    return next();
  }

  function requireInviteManager(req, res, next) {
    if (!canManageInvites(req.auth.user.role)) return fail(res, 403, 'forbidden');
    return next();
  }

  const authed = [requireAuth, requirePolicy];

  function body(req) {
    return isPlainObject(req.body) ? req.body : {};
  }

  /** The phone that issued an enroll code / approved a pairing must still be a device of the user. */
  function issuerValid(userId, deviceId) {
    if (!deviceId) return false;
    const d = devices.get(deviceId);
    return !!d && d.user_id === userId;
  }

  function issueDevice(userId, device) {
    const { token, device: row } = devices.create({ userId, platform: device.platform, name: device.name });
    const user = users.getById(userId);
    return { deviceToken: token, device: toPublicDevice(row, row.id), user: toPublicUser(user) };
  }

  // ---------------------------------------------------------------------------
  // Public endpoints
  // ---------------------------------------------------------------------------

  app.get('/health', (req, res) => res.json({ ok: true }));

  app.get('/server-status', (req, res) => {
    const status = dsgvo.getStatus();
    ok(res, {
      version: config.appVersion,
      protocol: config.radio.protocol,
      dsgvoEnabled: status.dsgvoEnabled,
      debugMode: status.debugMode,
      retentionDays: status.retentionDays,
      policyVersion: policy.getVersion(),
      audio: getAudioProfile(),
    });
  });

  app.get('/privacy-policy', (req, res) => {
    ok(res, { version: policy.getVersion(), text: policy.getText() });
  });

  // ---------------------------------------------------------------------------
  // Registration (phone app)
  // ---------------------------------------------------------------------------

  /**
   * An invite is only honoured while its creator may still issue it: not
   * banned and the creator's current role satisfies the rank rule.
   * created_by NULL = admin CLI (or the creator was deleted, which deletes
   * the creator's invites as well).
   */
  function creatorStillAllows(invite) {
    if (!invite.created_by) return true;
    if (dsgvo.isBanned(invite.created_by)) return false;
    const creator = users.getById(invite.created_by);
    return !!creator && canCreateRole(creator.role, invite.role);
  }

  /** Resolve an invite code to { invite } or { error, status }. */
  function lookupInvite(rawCode) {
    const canonical = normalizeInviteCode(rawCode);
    const invite = canonical ? invites.findByCode(canonical) : null;
    if (!invite) return { error: 'invalid_code', status: 404 };
    const st = invites.status(invite);
    if (st === 'revoked') return { error: 'invalid_code', status: 404 };
    if (st === 'used') return { error: 'code_used', status: 410 };
    if (st === 'expired') return { error: 'code_expired', status: 410 };
    if (!creatorStillAllows(invite)) {
      log('auth', 'attackLOG', `Invite of a banned or demoted creator rejected (${shortId(invite.created_by)})`);
      return { error: 'invalid_code', status: 404 };
    }
    return { invite };
  }

  app.post('/v1/auth/check-number', authLimiter, (req, res) => {
    const { code, callNumber } = body(req);
    if (typeof code !== 'string') return fail(res, 400, 'bad_request', 'code is required');
    if (!isCallNumber(callNumber)) return fail(res, 400, 'bad_request', 'callNumber must be an integer 100-999');
    const r = lookupInvite(code);
    // Only valid (unused, unexpired) codes may query numbers
    if (r.error) return fail(res, 404, 'invalid_code');
    ok(res, { callNumber, available: !users.getByNumber(callNumber) });
  });

  const redeemTx = db.transaction((inviteId, role, data) => {
    const user = users.create({ displayName: data.displayName, callNumber: data.callNumber, role });
    if (!invites.markUsed(inviteId, user.id)) throw new RedeemRaceError();
    dsgvo.acceptPolicy(user.id, data.policyVersion);
    return user;
  });

  app.post('/v1/auth/redeem', authLimiter, (req, res) => {
    const b = body(req);
    if (typeof b.code !== 'string') return fail(res, 400, 'bad_request', 'code is required');
    const displayName = normalizeDisplayName(b.displayName);
    if (!displayName) return fail(res, 400, 'bad_request', 'displayName must be 1-32 characters without control characters');
    if (!isCallNumber(b.callNumber)) return fail(res, 400, 'bad_request', 'callNumber must be an integer 100-999');
    if (typeof b.policyVersion !== 'string') return fail(res, 400, 'bad_request', 'policyVersion is required');
    const device = normalizeDevice(b.device);
    if (!device) return fail(res, 400, 'bad_request', 'device { platform, name } is invalid');

    const r = lookupInvite(b.code);
    if (r.error) return fail(res, r.status, r.error);
    if (b.policyVersion !== policy.getVersion()) return fail(res, 403, 'policy_required');

    let user;
    try {
      user = redeemTx(r.invite.id, r.invite.role, { displayName, callNumber: b.callNumber, policyVersion: b.policyVersion });
    } catch (err) {
      if (err instanceof NumberTakenError) return fail(res, 409, 'number_taken');
      if (err instanceof RedeemRaceError) return fail(res, 410, 'code_used');
      throw err;
    }
    log('auth', 'minimalLOG', `Invite redeemed: new ${user.role} #${user.call_number} (${shortId(user.id)})`);
    ok(res, issueDevice(user.id, device));
  });

  app.post('/v1/auth/policy', requireAuth, (req, res) => {
    const { policyVersion } = body(req);
    if (typeof policyVersion !== 'string' || policyVersion !== policy.getVersion()) {
      return fail(res, 400, 'bad_request', 'policyVersion must equal the current policy version');
    }
    dsgvo.acceptPolicy(req.auth.user.id, policyVersion);
    ok(res, { policyVersion, accepted: true });
  });

  // ---------------------------------------------------------------------------
  // Watch enrollment (PROTOCOL 5)
  // ---------------------------------------------------------------------------

  app.post('/v1/devices/enroll-code', ...authed, (req, res) => {
    ok(res, pairing.createEnrollCode(req.auth.user.id, req.auth.device.id));
  });

  app.post('/v1/devices/enroll', authLimiter, (req, res) => {
    const b = body(req);
    if (typeof b.enrollCode !== 'string') return fail(res, 400, 'bad_request', 'enrollCode is required');
    const device = normalizeDevice(b.device);
    if (!device) return fail(res, 400, 'bad_request', 'device { platform, name } is invalid');
    const r = pairing.consumeEnrollCode(b.enrollCode);
    if (r.error) return fail(res, r.error === 'invalid_code' ? 404 : 410, r.error);
    const user = users.getById(r.userId);
    if (!user) return fail(res, 404, 'invalid_code');
    if (dsgvo.isBanned(user.id)) return fail(res, 403, 'banned');
    if (!issuerValid(user.id, r.deviceId)) {
      log('auth', 'attackLOG', `Enroll code of a revoked device rejected (user ${shortId(user.id)})`);
      return fail(res, 404, 'invalid_code');
    }
    log('auth', 'debugLOG', `Watch enrolled (${device.platform}) for user ${shortId(user.id)}`);
    ok(res, issueDevice(user.id, device));
  });

  app.post('/v1/pairing/start', authLimiter, (req, res) => {
    const device = normalizeDevice(body(req).device);
    if (!device) return fail(res, 400, 'bad_request', 'device { platform, name } is invalid');
    const p = pairing.startPairing(device);
    if (!p) return fail(res, 429, 'rate_limited', 'too many active pairings');
    ok(res, p);
  });

  app.post('/v1/pairing/confirm', ...authed, (req, res) => {
    let { code } = body(req);
    if (typeof code === 'number' && Number.isInteger(code) && code >= 0) code = String(code).padStart(6, '0');
    if (typeof code !== 'string') return fail(res, 400, 'bad_request', 'code is required');
    code = code.replace(/\s+/g, '');
    if (!PAIRING_CODE_RE.test(code)) return fail(res, 400, 'bad_request', 'code must be 6 digits');
    const r = pairing.confirm(req.auth.user.id, code, req.auth.device.id);
    if (r.error === 'rate_limited') return fail(res, 429, 'rate_limited');
    if (r.error) return fail(res, 404, 'invalid_code');
    ok(res, { device: r.device });
  });

  app.post('/v1/pairing/poll', pollLimiter, (req, res) => {
    const { pairingId } = body(req);
    if (typeof pairingId !== 'string' || pairingId.length < 16 || pairingId.length > 128) {
      return fail(res, 400, 'bad_request', 'pairingId is required');
    }
    const r = pairing.poll(pairingId);
    if (r.status !== 'approved') return ok(res, { status: r.status });
    const user = users.getById(r.userId);
    if (!user) return ok(res, { status: 'expired' });
    if (dsgvo.isBanned(user.id)) return fail(res, 403, 'banned');
    if (!issuerValid(user.id, r.deviceId)) {
      log('auth', 'attackLOG', `Pairing approved by a revoked device withdrawn (user ${shortId(user.id)})`);
      return ok(res, { status: 'expired' });
    }
    log('auth', 'debugLOG', `Watch paired (${r.device.platform}) for user ${shortId(user.id)}`);
    ok(res, { status: 'approved', ...issueDevice(user.id, r.device) });
  });

  // ---------------------------------------------------------------------------
  // Profile, devices, directory (PROTOCOL 6)
  // ---------------------------------------------------------------------------

  app.get('/v1/me', requireAuth, (req, res) => {
    const version = policy.getVersion();
    ok(res, {
      user: toPublicUser(req.auth.user),
      policy: { version, accepted: dsgvo.hasPolicyAcceptance(req.auth.user.id, version) },
      audio: getAudioProfile(),
    });
  });

  app.patch('/v1/me', ...authed, (req, res) => {
    const b = body(req);
    const patch = {};
    if (b.displayName !== undefined) {
      const name = normalizeDisplayName(b.displayName);
      if (!name) return fail(res, 400, 'bad_request', 'displayName must be 1-32 characters without control characters');
      patch.displayName = name;
    }
    if (b.callNumber !== undefined) {
      if (!isCallNumber(b.callNumber)) return fail(res, 400, 'bad_request', 'callNumber must be an integer 100-999');
      patch.callNumber = b.callNumber;
    }
    if (!Object.keys(patch).length) return fail(res, 400, 'bad_request', 'nothing to update');
    let user;
    try {
      user = users.update(req.auth.user.id, patch);
    } catch (err) {
      if (err instanceof NumberTakenError) return fail(res, 409, 'number_taken');
      throw err;
    }
    radio.onUserUpdated(user);
    ok(res, { user: toPublicUser(user) });
  });

  app.delete('/v1/me', requireAuth, (req, res) => {
    services.deleteAccount(req.auth.user.id, 'deleted');
    ok(res, { deleted: true });
  });

  app.get('/v1/me/devices', ...authed, (req, res) => {
    const list = devices.listForUser(req.auth.user.id).map((d) => toPublicDevice(d, req.auth.device.id));
    ok(res, { devices: list });
  });

  app.delete('/v1/me/devices/:id', ...authed, (req, res) => {
    const d = devices.get(req.params.id);
    if (!d || d.user_id !== req.auth.user.id) return fail(res, 404, 'not_found');
    services.revokeDevice(d.id);
    log('auth', 'debugLOG', `Device ${shortId(d.id)} revoked by its user`);
    ok(res, { revoked: true });
  });

  app.get('/v1/directory/:number', ...authed, (req, res) => {
    const raw = req.params.number;
    const number = /^\d{3}$/.test(raw) ? Number(raw) : NaN;
    if (!isCallNumber(number)) return fail(res, 400, 'bad_request', 'number must be 100-999');
    const u = users.getByNumber(number);
    if (!u) return fail(res, 404, 'not_found');
    ok(res, { callNumber: u.call_number, displayName: u.display_name, online: radio.isOnline(u.id) });
  });

  // ---------------------------------------------------------------------------
  // Invites (PROTOCOL 7)
  // ---------------------------------------------------------------------------

  app.post('/v1/invites', ...authed, requireInviteManager, (req, res) => {
    const b = body(req);
    if (!isRole(b.role)) return fail(res, 400, 'bad_request', 'role must be user, moderator or admin');
    if (!canCreateRole(req.auth.user.role, b.role)) return fail(res, 403, 'forbidden', 'rank rule');
    const expiresInHours = parseExpiresInHours(b.expiresInHours);
    if (expiresInHours === null) return fail(res, 400, 'bad_request', 'expiresInHours must be an integer 1-168');
    const note = normalizeNote(b.note);
    if (note === undefined) return fail(res, 400, 'bad_request', 'note must be at most 64 characters');
    const { row, code } = invites.create({ role: b.role, expiresInHours, note, createdBy: req.auth.user.id });
    log('auth', 'debugLOG', `Invite (${b.role}) created by user ${shortId(req.auth.user.id)}`);
    ok(res, { invite: toCreatedInvite(row, code) });
  });

  app.get('/v1/invites', ...authed, requireInviteManager, (req, res) => {
    const rows = req.auth.user.role === 'admin' ? invites.list() : invites.list({ createdBy: req.auth.user.id });
    ok(res, { invites: rows.map(toListedInvite) });
  });

  app.delete('/v1/invites/:id', ...authed, requireInviteManager, (req, res) => {
    const inv = invites.get(req.params.id);
    if (!inv) return fail(res, 404, 'not_found');
    if (req.auth.user.role !== 'admin' && inv.created_by !== req.auth.user.id) return fail(res, 403, 'forbidden');
    invites.revoke(inv.id);
    ok(res, { revoked: true });
  });

  // ---------------------------------------------------------------------------
  // Radio HTTPS fallback transport (PROTOCOL 9.6) and admin API (PROTOCOL 8)
  // ---------------------------------------------------------------------------

  app.use('/v1/radio/http', httpTransport.router);
  app.use('/admin', adminRouter);

  // 404
  app.use((req, res) => fail(res, 404, 'not_found'));

  // A request exempted from the global limiter that failed before its own
  // limiter ran (body parser error, ...) is counted globally now.
  app.use((err, req, res, next) => {
    if (!req.globalLimitSkipped || req.forceGlobalLimit) return next(err);
    req.forceGlobalLimit = true;
    return globalLimiter(req, res, () => next(err));
  });

  // Error handler
  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, next) => {
    if (res.headersSent) return undefined;
    if (err instanceof BrowserOriginError) {
      log('http', 'attackLOG', `Rejected browser Origin ${req.get('origin')} for ${req.method} ${req.path}`);
      return fail(res, 403, 'forbidden', 'Browser requests not allowed');
    }
    if (err && err.type === 'entity.too.large') return fail(res, 400, 'bad_request', 'payload too large');
    if (err && err.type === 'entity.parse.failed') return fail(res, 400, 'bad_request', 'invalid JSON');
    if (err && Number.isInteger(err.status) && err.status >= 400 && err.status < 500) {
      return fail(res, 400, 'bad_request', err.expose ? err.message : undefined);
    }
    log('http', 'minimalLOG', `Unhandled error for ${req.method} ${req.path}:`, err && err.stack ? err.stack : err);
    return fail(res, 500, 'server_error');
  });

  return app;
}

module.exports = { createHttpApp, PUBLIC_PATHS };
