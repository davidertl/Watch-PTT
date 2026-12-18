'use strict';

const express = require('express');
const logger = require('./logger');
const { log, shortId } = logger;
const { ok, fail, isLoopbackAddress } = require('./http-util');
const { timingSafeEqualStr } = require('./tokens');
const { isGroup, isCallNumber, isRole, normalizeNote, isPlainObject } = require('./validate');
const { toPublicUser, NumberTakenError } = require('./users');
const { toCreatedInvite, toListedInvite, parseExpiresInHours } = require('./invites');

/**
 * Admin API (PROTOCOL 8), used by the admin CLI service.sh.
 * Header x-admin-token (constant-time compare). Only reachable over loopback
 * or HTTPS.
 */
function createAdminRouter({ config, users, invites, dsgvo, policy, radio, txlog, services }) {
  const router = express.Router();

  router.use((req, res, next) => {
    if (!isLoopbackAddress(req.ip) && req.protocol !== 'https') {
      log('admin', 'attackLOG', `Admin request over plain HTTP rejected from ${req.ip}`);
      return fail(res, 403, 'https_required');
    }
    const token = req.get('x-admin-token') || '';
    if (!config.adminToken || !timingSafeEqualStr(token, config.adminToken)) {
      log('admin', 'attackLOG', `Admin auth failed from ${req.ip} for ${req.method} ${req.path}`);
      return fail(res, 403, 'forbidden');
    }
    return next();
  });

  function body(req) {
    return isPlainObject(req.body) ? req.body : {};
  }

  /** Resolve { userId } or { callNumber } to a user row. */
  function resolveUser(b) {
    if (typeof b.userId === 'string' && b.userId) return { user: users.getById(b.userId) };
    if (b.callNumber !== undefined) {
      if (!isCallNumber(b.callNumber)) return { error: 'bad_request' };
      return { user: users.getByNumber(b.callNumber) };
    }
    return { error: 'bad_request' };
  }

  function reasonOf(v) {
    if (typeof v !== 'string') return null;
    const s = v.replace(/\p{Cc}/gu, ' ').trim();
    return s ? s.slice(0, 200) : null;
  }

  // --- Policy ---

  router.post('/reload', (req, res) => {
    const r = policy.reload();
    ok(res, { policyVersion: r.version, loaded: r.loaded, length: r.length });
  });

  // --- DSGVO ---

  router.get('/dsgvo/status', (req, res) => ok(res, dsgvo.getStatus()));

  router.post('/dsgvo/toggle', (req, res) => {
    const { enabled } = body(req);
    if (typeof enabled !== 'boolean') return fail(res, 400, 'bad_request', 'missing boolean "enabled"');
    dsgvo.setEnabled(enabled);
    ok(res, dsgvo.getStatus());
  });

  router.post('/dsgvo/debug', (req, res) => {
    const { enabled } = body(req);
    if (typeof enabled !== 'boolean') return fail(res, 400, 'bad_request', 'missing boolean "enabled"');
    dsgvo.setDebugMode(enabled);
    ok(res, dsgvo.getStatus());
  });

  router.post('/dsgvo/delete-user', (req, res) => {
    const r = resolveUser(body(req));
    if (r.error) return fail(res, 400, 'bad_request', 'userId or callNumber required');
    if (!r.user) return fail(res, 404, 'not_found');
    const result = services.deleteAccount(r.user.id, 'deleted');
    log('admin', 'minimalLOG', `User ${shortId(r.user.id)} deleted (admin)`);
    ok(res, result);
  });

  router.post('/dsgvo/cleanup', (req, res) => ok(res, dsgvo.runCleanup()));

  router.post('/dsgvo/delete-and-ban', (req, res) => {
    const b = body(req);
    const r = resolveUser(b);
    if (r.error) return fail(res, 400, 'bad_request', 'userId or callNumber required');
    if (!r.user) return fail(res, 404, 'not_found');
    const result = services.deleteAndBan(r.user, reasonOf(b.reason));
    log('admin', 'minimalLOG', `Delete+Ban user ${shortId(r.user.id)} -> ${result.kicked} session(s) kicked`);
    ok(res, result);
  });

  // --- Bans ---

  router.post('/ban', (req, res) => {
    const b = body(req);
    const r = resolveUser(b);
    if (r.error) return fail(res, 400, 'bad_request', 'userId or callNumber required');
    if (!r.user) return fail(res, 404, 'not_found');
    const { kicked, invitesRevoked } = services.ban(r.user, reasonOf(b.reason));
    log('admin', 'minimalLOG', `Banned user ${shortId(r.user.id)} -> ${kicked} session(s) kicked, ${invitesRevoked} invite(s) revoked`);
    ok(res, { userId: r.user.id, callNumber: r.user.call_number, banned: true, kicked, invitesRevoked });
  });

  router.post('/unban', (req, res) => {
    const { userId } = body(req);
    if (typeof userId !== 'string' || !userId) return fail(res, 400, 'bad_request', 'missing userId');
    const removed = dsgvo.unbanUser(userId);
    log('admin', 'minimalLOG', `Unban user ${shortId(userId)} -> removed=${removed}`);
    ok(res, { removed });
  });

  router.get('/bans', (req, res) => ok(res, { bans: dsgvo.listBanned() }));

  // --- Log levels ---

  router.get('/log-level', (req, res) => ok(res, logger.getStatus()));

  router.post('/log-level', (req, res) => {
    const { service, level } = body(req);
    if (!level || !logger.VALID_LEVELS.includes(level)) {
      return fail(res, 400, 'bad_request', 'invalid level (valid: ' + logger.VALID_LEVELS.join(', ') + ')');
    }
    const target = service || 'all';
    try {
      logger.setLevel(target, level);
    } catch (err) {
      return fail(res, 400, 'bad_request', err.message);
    }
    log('admin', 'minimalLOG', `Log-level set: ${target} -> ${level}`);
    return ok(res, logger.getStatus());
  });

  // --- Invites ---

  router.post('/invites', (req, res) => {
    const b = body(req);
    if (!isRole(b.role)) return fail(res, 400, 'bad_request', 'role must be user, moderator or admin');
    const expiresInHours = parseExpiresInHours(b.expiresInHours);
    if (expiresInHours === null) return fail(res, 400, 'bad_request', 'expiresInHours must be an integer 1-168');
    const note = normalizeNote(b.note);
    if (note === undefined) return fail(res, 400, 'bad_request', 'note must be at most 64 characters');
    const { row, code } = invites.create({ role: b.role, expiresInHours, note, createdBy: null });
    log('admin', 'minimalLOG', `Invite (${b.role}) created via admin API`);
    ok(res, { invite: toCreatedInvite(row, code) });
  });

  router.get('/invites', (req, res) => {
    ok(res, { invites: invites.list().map((r) => ({ ...toListedInvite(r), status: invites.status(r) })) });
  });

  router.delete('/invites/:id', (req, res) => {
    const inv = invites.get(req.params.id);
    if (!inv) return fail(res, 404, 'not_found');
    invites.revoke(inv.id);
    ok(res, { revoked: true });
  });

  // --- Users ---

  router.get('/users', (req, res) => {
    const list = users.list().map((r) => ({
      ...toPublicUser(r),
      devices: r.device_count,
      online: radio.isOnline(r.id),
      banned: !!r.banned,
    }));
    ok(res, { users: list });
  });

  router.post('/users/:id/role', (req, res) => {
    const { role } = body(req);
    if (!isRole(role)) return fail(res, 400, 'bad_request', 'role must be user, moderator or admin');
    if (!users.getById(req.params.id)) return fail(res, 404, 'not_found');
    const user = users.setRole(req.params.id, role);
    // Rank rule also after a demotion: unused codes the user may no longer create are revoked
    const invitesRevoked = invites.revokeNotCreatableBy(user.id, role);
    log('admin', 'minimalLOG', `Role of user ${shortId(user.id)} set to ${role} (${invitesRevoked} invite(s) revoked)`);
    ok(res, { user: toPublicUser(user), invitesRevoked });
  });

  router.post('/users/:id/number', (req, res) => {
    const { callNumber } = body(req);
    if (!isCallNumber(callNumber)) return fail(res, 400, 'bad_request', 'callNumber must be an integer 100-999');
    if (!users.getById(req.params.id)) return fail(res, 404, 'not_found');
    let user;
    try {
      user = users.update(req.params.id, { callNumber });
    } catch (err) {
      if (err instanceof NumberTakenError) return fail(res, 409, 'number_taken');
      throw err;
    }
    radio.onUserUpdated(user);
    log('admin', 'minimalLOG', `Number of user ${shortId(user.id)} set to ${callNumber}`);
    return ok(res, { user: toPublicUser(user) });
  });

  router.post('/users/:id/revoke-devices', (req, res) => {
    if (!users.getById(req.params.id)) return fail(res, 404, 'not_found');
    const r = services.revokeAllDevices(req.params.id);
    log('admin', 'minimalLOG', `Revoked ${r.revoked} device(s) of user ${shortId(req.params.id)}`);
    ok(res, r);
  });

  // --- Radio ---

  router.get('/sessions', (req, res) => ok(res, { sessions: radio.listSessions() }));

  router.get('/tx/recent', (req, res) => {
    const raw = typeof req.query.limit === 'string' ? parseInt(req.query.limit, 10) : NaN;
    const limit = Math.min(Math.max(Number.isFinite(raw) ? raw : 50, 1), 1000);
    let group = null;
    if (typeof req.query.group === 'string') {
      group = Number(req.query.group);
      if (!isGroup(group)) return fail(res, 400, 'bad_request', 'group must be 100-999');
    }
    return ok(res, { events: txlog.listRecent(limit, group) });
  });

  router.post('/tx/test', (req, res) => {
    const { group, action } = body(req);
    if (!isGroup(group)) return fail(res, 400, 'bad_request', 'group must be 100-999');
    if (action !== 'start' && action !== 'stop') return fail(res, 400, 'bad_request', 'action must be start or stop');
    return ok(res, radio.txTest(group, action));
  });

  router.get('/stats', (req, res) => ok(res, radio.getStats()));

  return router;
}

module.exports = { createAdminRouter };
