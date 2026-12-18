'use strict';

const crypto = require('crypto');
const { log, shortId } = require('./logger');
const { isGroup, isCallNumber } = require('./validate');
const { generateSessionId, hmacHex } = require('./tokens');
const { toPublicUser } = require('./users');

// --- Audio frame format (PROTOCOL 9.4) ---
const FRAME_VERSION = 1;
const KIND_GROUP = 1;
const KIND_PRIVATE = 2;
const HEADER_LEN = 12;
const NONCE_LEN = 12;
const TAG_LEN = 16;
const MIN_FRAME_LEN = HEADER_LEN + NONCE_LEN + 1 + TAG_LEN; // 41
const MAX_FRAME_LEN = 1500;

// --- Close codes (PROTOCOL 9.1) ---
const CLOSE_TIMEOUT = 4000;
const CLOSE_AUTH = 4001;
const CLOSE_KICKED = 4003;
const CLOSE_REPLACED = 4009;
const CLOSE_PROTOCOL = 4400;

/** Basic frame validation: length bounds and version. */
function isValidFrame(buf) {
  return Buffer.isBuffer(buf) && buf.length >= MIN_FRAME_LEN && buf.length <= MAX_FRAME_LEN && buf[0] === FRAME_VERSION;
}

/**
 * Server-side header rewrite (PROTOCOL 9.4): only bytes 2-5 change.
 * Group:   sender = sender number; channel (group) unchanged.
 * Private: channel = sender number; sender = sender number.
 * Returns a new buffer; the input is not modified.
 */
function rewriteFrame(buf, senderNumber) {
  const out = Buffer.from(buf);
  if (out[1] === KIND_PRIVATE) out.writeUInt16BE(senderNumber, 2);
  out.writeUInt16BE(senderNumber, 4);
  return out;
}

function pairKeyOf(a, b) {
  return a < b ? `${a}|${b}` : `${b}|${a}`;
}

/**
 * Transport-agnostic relay core: sessions, groups, private calls, keys,
 * frame validation/rewrite/forwarding, TX events.
 *
 * A transport hands in a `conn` object:
 *   { sendJson(obj), sendBinary(buf), close(code, reason) }
 */
function createRadio({ db, devices, dsgvo, policy, txlog, config, now = Date.now, tokenSecret, getAudioProfile }) {
  const rc = config.radio;

  /** sessionId -> session */
  const sessions = new Map();
  /** deviceId -> session (one session per device) */
  const byDevice = new Map();
  /** userId -> Set<session> */
  const byUser = new Map();
  /** group -> Set<session> */
  const groupSubs = new Map();
  /** group -> { key: Buffer, keyId } */
  const groupKeys = new Map();
  /** group -> last keyId (kept after key deletion so the next key increments) */
  const lastGroupKeyId = new Map();
  /** pairKey -> { key, keyId, lastActivity } */
  const pairKeys = new Map();
  /**
   * pairKey -> { keyId, at }: keyId of a deleted pair key, so that the next
   * key of the pair gets keyId + 1. Pruned after pairKeyIdRetentionMs and
   * when a user is deleted.
   */
  const lastPairKeyId = new Map();
  /**
   * deviceId -> control limiter state of the device's last session, so that a
   * quick reconnect does not start with fresh token buckets. Pruned after
   * controlOverrunWindowMs.
   */
  const limiterByDevice = new Map();

  const stats = {
    framesIn: 0,
    framesForwarded: 0,
    framesDropped: 0,
    framesRateLimited: 0,
    controlRateLimited: 0,
    txStartRateLimited: 0,
    sessionsClosedForOverrun: 0,
  };

  const stmts = {
    insertSession: db.prepare(`
      INSERT OR REPLACE INTO radio_sessions (id, user_id, device_id, transport, platform, app_version, created_at_ms, last_seen_ms)
      VALUES (@id, @user_id, @device_id, @transport, @platform, @app_version, @created_at_ms, @last_seen_ms)
    `),
    touchSession: db.prepare('UPDATE radio_sessions SET last_seen_ms = ? WHERE id = ?'),
    deleteSession: db.prepare('DELETE FROM radio_sessions WHERE id = ?'),
    insertListener: db.prepare(
      'INSERT OR REPLACE INTO group_listeners (session_id, user_id, group_id, joined_at_ms) VALUES (?, ?, ?, ?)'
    ),
    deleteListener: db.prepare('DELETE FROM group_listeners WHERE session_id = ? AND group_id = ?'),
    deleteListenersOfSession: db.prepare('DELETE FROM group_listeners WHERE session_id = ?'),
    userById: db.prepare('SELECT * FROM users WHERE id = ?'),
    userByNumber: db.prepare('SELECT * FROM users WHERE call_number = ?'),
  };

  // Clean up stale rows from a previous crash/restart (KRT parity)
  db.prepare('DELETE FROM group_listeners').run();
  db.prepare('DELETE FROM radio_sessions').run();

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  function send(session, obj) {
    if (session.closed) return;
    try {
      session.conn.sendJson(obj);
    } catch (err) {
      log('radio', 'debugLOG', 'send failed:', err.message);
    }
  }

  function sendError(session, op, reason, extra = {}) {
    send(session, { type: 'error', op: op ?? null, reason, ...extra });
  }

  function userSessions(userId) {
    return byUser.get(userId) || new Set();
  }

  function isOnline(userId) {
    const set = byUser.get(userId);
    return !!set && set.size > 0;
  }

  /** Current display info of a user (fresh from the DB: name/number can change). */
  function userInfo(userId) {
    const u = stmts.userById.get(userId);
    return u ? { number: u.call_number, name: u.display_name } : { number: 0, name: '' };
  }

  function newGroupKey(group) {
    const keyId = lastGroupKeyId.has(group) ? (lastGroupKeyId.get(group) + 1) & 0xff : 0;
    lastGroupKeyId.set(group, keyId);
    const entry = { key: crypto.randomBytes(32), keyId };
    groupKeys.set(group, entry);
    log('radio', 'debugLOG', `Generated key for group ${group} (keyId ${keyId})`);
    return entry;
  }

  /** Pair key of two users. Returns { entry, created }. */
  function ensurePairKey(userA, userB) {
    const pk = pairKeyOf(userA, userB);
    let entry = pairKeys.get(pk);
    if (entry) return { entry, created: false };
    const last = lastPairKeyId.get(pk);
    const keyId = last ? (last.keyId + 1) & 0xff : 0;
    lastPairKeyId.delete(pk); // the active entry carries the keyId from now on
    entry = { key: crypto.randomBytes(32), keyId, lastActivity: now() };
    pairKeys.set(pk, entry);
    log('radio', 'debugLOG', `Generated private key (keyId ${keyId})`);
    return { entry, created: true };
  }

  function deletePairKey(pk) {
    const entry = pairKeys.get(pk);
    if (!entry) return;
    pairKeys.delete(pk);
    lastPairKeyId.set(pk, { keyId: entry.keyId, at: now() });
    log('radio', 'debugLOG', 'Deleted private key');
  }

  /** Number under which session s opened a call to peerId, or null. */
  function callNumberIn(s, peerId) {
    for (const [n, p] of s.calls) if (p === peerId) return n;
    return null;
  }

  /** True if any session of userId has a call open to peerId. */
  function hasCallTo(userId, peerId) {
    for (const s of userSessions(userId)) if (callNumberIn(s, peerId) !== null) return true;
    return false;
  }

  /**
   * Sessions that hold the key of the private channel between userA and
   * userB: sessions with an own call entry to the peer, plus every session
   * of a user whose peer opened the call (they got call_ready unsolicited).
   * Returns [{ session, peerId }].
   */
  function pairAudience(userA, userB) {
    const out = [];
    const aOpened = hasCallTo(userA, userB);
    const bOpened = hasCallTo(userB, userA);
    for (const [me, peer, peerOpened] of [
      [userA, userB, bOpened],
      [userB, userA, aOpened],
    ]) {
      for (const s of userSessions(me)) {
        if (peerOpened || callNumberIn(s, peer) !== null) out.push({ session: s, peerId: peer });
      }
    }
    return out;
  }

  /** call_ready for the channel userA<->userB, as seen from session s (peer = peerId). */
  function callReadyFor(s, peerId, entry, info) {
    const n = callNumberIn(s, peerId);
    return {
      type: 'call_ready',
      number: n ?? info.number,
      name: info.name,
      online: isOnline(peerId),
      key: entry.key.toString('base64'),
      keyId: entry.keyId,
    };
  }

  /**
   * Send the current pair key (call_ready) to every session that knows the
   * channel. Used whenever a pair key is (re)generated, so that no session
   * of either user keeps an outdated keyId (e.g. phone + watch of one user).
   */
  function distributePairKey(userA, userB, entry) {
    const info = { [userA]: userInfo(userA), [userB]: userInfo(userB) };
    for (const { session, peerId } of pairAudience(userA, userB)) {
      send(session, callReadyFor(session, peerId, entry, info[peerId]));
    }
  }

  function groupCount(group) {
    const set = groupSubs.get(group);
    return set ? set.size : 0;
  }

  function broadcastListeners(group, exceptSession = null) {
    const set = groupSubs.get(group);
    if (!set) return;
    const msg = { type: 'listeners', group, count: set.size };
    for (const s of set) if (s !== exceptSession) send(s, msg);
  }

  /** Parse a tx target. Returns { target } or { error, extra }. */
  function parseTarget(t) {
    if (!t || typeof t !== 'object') return { error: 'bad_message', extra: {} };
    if (t.kind === 'group') {
      if (!isGroup(t.group)) return { error: 'bad_group', extra: typeof t.group === 'number' ? { group: t.group } : {} };
      return { target: { kind: 'group', group: t.group } };
    }
    if (t.kind === 'private') {
      if (!isCallNumber(t.number)) return { error: 'bad_number', extra: typeof t.number === 'number' ? { number: t.number } : {} };
      return { target: { kind: 'private', number: t.number } };
    }
    return { error: 'bad_message', extra: {} };
  }

  function targetKey(t) {
    return t.kind === 'group' ? `g${t.group}` : `p${t.number}`;
  }

  /** Sessions that receive audio / rx events for a target of a sender session. */
  function recipientsFor(session, target) {
    const out = [];
    if (target.kind === 'group') {
      const set = groupSubs.get(target.group);
      if (!set) return out;
      for (const s of set) {
        if (s.userId === session.userId) continue; // no echo to own devices
        if (s.muted.has(target.group)) continue;
        out.push(s);
      }
    } else {
      const peerId = session.calls.get(target.number);
      if (!peerId) return out;
      for (const s of userSessions(peerId)) out.push(s);
    }
    return out;
  }

  /**
   * rx_start / rx_stop of a sender session. The identity is the session's
   * cached number/name (kept current by onUserUpdated), i.e. the same number
   * the server writes into the audio frames.
   */
  function rxMessage(type, session, target, from = { number: session.number, name: session.name }) {
    const msg = { type, kind: target.kind };
    if (target.kind === 'group') msg.group = target.group;
    msg.from = { number: from.number, name: from.name };
    return msg;
  }

  /**
   * Bring one receiving session in line with the group transmissions in
   * progress (type rx_start after join/unmute, rx_stop before leave/mute).
   */
  function announceGroupTx(session, group, type) {
    const set = groupSubs.get(group);
    if (!set) return;
    const target = { kind: 'group', group };
    const key = targetKey(target);
    for (const sender of set) {
      if (sender.userId === session.userId) continue; // no echo to own devices
      if (sender.openTx.has(key)) send(session, rxMessage(type, sender, target));
    }
  }

  function logTx(session, target, action) {
    try {
      txlog.add({
        kind: target.kind,
        group: target.group,
        targetNumber: target.number,
        targetUserId: target.kind === 'private' ? session.calls.get(target.number) : null,
        senderUserId: session.userId,
        senderNumber: session.number,
        action,
      });
    } catch (err) {
      log('radio', 'minimalLOG', 'Failed to store TX event:', err.message);
    }
  }

  /** End an open transmission: store event, send rx_stop (+ listeners for groups). */
  function endTx(session, key) {
    const target = session.openTx.get(key);
    if (!target) return;
    session.openTx.delete(key);
    logTx(session, target, 'stop');
    const msg = rxMessage('rx_stop', session, target);
    for (const s of recipientsFor(session, target)) send(s, msg);
    if (target.kind === 'group') broadcastListeners(target.group); // KRT: after every rx_stop
  }

  // ---------------------------------------------------------------------------
  // Session lifecycle
  // ---------------------------------------------------------------------------

  /**
   * Authenticate a new session.
   * Returns { ok: true, session, authOk } or { ok: false, reason }.
   * After sending auth_ok the transport must call activate(session).
   */
  function openSession({ token, client, transport, conn }) {
    if (!client || typeof client !== 'object' || client.protocol !== rc.protocol) {
      return { ok: false, reason: 'protocol_unsupported' };
    }
    const auth = devices.authenticate(token);
    if (!auth) {
      log('auth', 'attackLOG', `Radio auth failed (${transport}): invalid token`);
      return { ok: false, reason: 'invalid_token' };
    }
    const { device, user } = auth;
    if (dsgvo.isBanned(user.id)) return { ok: false, reason: 'banned' };
    if (!dsgvo.hasPolicyAcceptance(user.id, policy.getVersion())) return { ok: false, reason: 'policy_required' };

    // One device = one session: replace the old one (fast reconnect after network change)
    const old = byDevice.get(device.id);
    if (old) kickSession(old, 'replaced', CLOSE_REPLACED);

    if (userSessions(user.id).size >= rc.maxSessionsPerUser) {
      return { ok: false, reason: 'too_many_sessions' };
    }

    const t = now();
    const id = generateSessionId();
    const session = {
      id,
      dbId: hmacHex(tokenSecret, id),
      userId: user.id,
      number: user.call_number, // cached for the frame hot path, see onUserUpdated()
      name: user.display_name, // cached for rx_start/rx_stop, see onUserUpdated()
      deviceId: device.id,
      deviceName: device.name,
      platform: typeof client.platform === 'string' ? client.platform.slice(0, 16) : device.platform,
      appVersion: typeof client.app === 'string' ? client.app.slice(0, 32) : null,
      transport,
      conn,
      groups: new Set(),
      muted: new Set(),
      calls: new Map(), // number (as opened) -> peer userId
      openTx: new Map(), // targetKey -> target
      createdAt: t,
      lastSeen: t,
      lastDbTouch: t,
      frameWindowStart: t,
      frameCount: 0,
      // token buckets for control messages and transmission starts (per device,
      // carried over from a previous session of the same device)
      limiter: takeLimiterState(device.id, t),
      activated: false,
      closed: false,
    };
    sessions.set(id, session);
    byDevice.set(device.id, session);
    if (!byUser.has(user.id)) byUser.set(user.id, new Set());
    byUser.get(user.id).add(session);

    try {
      stmts.insertSession.run({
        id: session.dbId,
        user_id: user.id,
        device_id: device.id,
        transport,
        platform: session.platform,
        app_version: session.appVersion,
        created_at_ms: t,
        last_seen_ms: t,
      });
    } catch (err) {
      log('radio', 'minimalLOG', 'Failed to persist session:', err.message);
    }

    log('radio', 'debugLOG', `Auth OK (${transport}): user ${shortId(user.id)} #${user.call_number} device ${shortId(device.id)}`);

    const authOk = {
      type: 'auth_ok',
      sessionId: id,
      user: toPublicUser(user),
      audio: getAudioProfile(),
      heartbeatMs: rc.heartbeatMs,
    };
    return { ok: true, session, authOk };
  }

  /** Sessions of other users that have a call open to userId, grouped by caller user. */
  function callersOf(userId) {
    const out = new Map(); // callerUserId -> [session]
    for (const other of sessions.values()) {
      if (other.userId === userId || other.closed) continue;
      if (callNumberIn(other, userId) === null) continue;
      if (!out.has(other.userId)) out.set(other.userId, []);
      out.get(other.userId).push(other);
    }
    return out;
  }

  /**
   * Called by the transport after auth_ok was delivered. Delivers private
   * call keys of calls other users opened to this user, updates the
   * reachability of this user for those callers and announces private
   * transmissions to this user that are already in progress (rx_start).
   */
  function activate(session) {
    if (session.closed || session.activated) return;
    session.activated = true;
    const uid = session.userId;
    const firstSession = userSessions(uid).size === 1;
    const callers = callersOf(uid);
    for (const [callerId, callerSessions] of callers) {
      const { entry, created } = ensurePairKey(uid, callerId);
      if (created) {
        // new key: every session of both users that knows the channel needs it
        distributePairKey(uid, callerId, entry);
        continue;
      }
      send(session, callReadyFor(session, callerId, entry, userInfo(callerId)));
      if (firstSession) {
        const me = userInfo(uid);
        for (const other of callerSessions) send(other, callReadyFor(other, uid, entry, me));
      }
    }
    for (const callerSessions of callers.values()) {
      for (const other of callerSessions) {
        for (const target of other.openTx.values()) {
          if (target.kind === 'private' && other.calls.get(target.number) === uid) {
            send(session, rxMessage('rx_start', other, target));
          }
        }
      }
    }
  }

  /** Remove a session from all structures (idempotent). Does not close the connection. */
  function closeSession(session) {
    if (session.closed) return;
    session.closed = true; // nothing more is sent to this session from here on
    // rx_stop for every open transmission (PROTOCOL 9.3)
    for (const key of [...session.openTx.keys()]) endTx(session, key);

    for (const group of [...session.groups]) removeFromGroup(session, group);
    session.calls.clear();

    sessions.delete(session.id);
    if (byDevice.get(session.deviceId) === session) byDevice.delete(session.deviceId);
    limiterByDevice.set(session.deviceId, { ...session.limiter, closedAt: now() });
    const set = byUser.get(session.userId);
    if (set) {
      set.delete(session);
      if (set.size === 0) {
        byUser.delete(session.userId);
        userWentOffline(session.userId);
      }
    }
    try {
      stmts.deleteListenersOfSession.run(session.dbId);
      stmts.deleteSession.run(session.dbId);
    } catch (err) {
      log('radio', 'minimalLOG', 'Failed to delete session rows:', err.message);
    }
    log('radio', 'debugLOG', `Session closed: user ${shortId(session.userId)} (${session.transport})`);
  }

  /** Last session of a user ended: drop unused pair keys, tell callers (online: false). */
  function userWentOffline(userId) {
    for (const pk of [...pairKeys.keys()]) {
      const [a, b] = pk.split('|');
      if (a !== userId && b !== userId) continue;
      const peer = a === userId ? b : a;
      if (!isOnline(peer)) deletePairKey(pk);
    }
    for (const callerId of callersOf(userId).keys()) {
      // the user has no session left: the audience is the callers' sessions with a call to it
      const { entry } = ensurePairKey(userId, callerId);
      distributePairKey(userId, callerId, entry);
    }
  }

  /** Send kicked + close the connection. */
  function kickSession(session, reason, code = CLOSE_KICKED) {
    if (session.closed) return;
    send(session, { type: 'kicked', reason });
    closeSession(session);
    try {
      session.conn.close(code, reason);
    } catch {
      /* ignore */
    }
    log('radio', 'debugLOG', `Kicked session of user ${shortId(session.userId)}: ${reason}`);
  }

  /** Transport reports that the connection is gone. */
  function disconnect(session) {
    closeSession(session);
  }

  /**
   * Rotate the keys of groups a removed (banned/revoked/deleted) session was
   * subscribed to, so that the remaining members get a fresh key (group_key).
   */
  function rotateGroupKey(group) {
    const set = groupSubs.get(group);
    if (!set || set.size === 0) return;
    const entry = newGroupKey(group);
    const msg = { type: 'group_key', group, key: entry.key.toString('base64'), keyId: entry.keyId };
    for (const s of set) send(s, msg);
  }

  function kickMany(list, reason) {
    const groups = new Set();
    for (const s of list) for (const g of s.groups) groups.add(g);
    for (const s of list) kickSession(s, reason, CLOSE_KICKED);
    for (const g of groups) rotateGroupKey(g);
    return list.length;
  }

  /** Kick all sessions of a user (ban, delete). Returns number of sessions kicked. */
  function kickUser(userId, reason) {
    return kickMany([...userSessions(userId)], reason);
  }

  /** Kick the session of a device (revoke). */
  function kickDevice(deviceId, reason) {
    const s = byDevice.get(deviceId);
    return s ? kickMany([s], reason) : 0;
  }

  /** Mark activity (any message, HTTPS fallback poll). */
  function touch(session) {
    session.lastSeen = now();
  }

  // ---------------------------------------------------------------------------
  // Groups
  // ---------------------------------------------------------------------------

  function removeFromGroup(session, group) {
    session.groups.delete(group);
    const set = groupSubs.get(group);
    if (set) {
      set.delete(session);
      if (set.size === 0) {
        groupSubs.delete(group);
        groupKeys.delete(group); // forward secrecy: key deleted with the last subscriber
        log('radio', 'debugLOG', `Deleted key for group ${group} (no subscribers)`);
      } else {
        broadcastListeners(group);
      }
    }
    try {
      stmts.deleteListener.run(session.dbId, group);
    } catch (err) {
      log('radio', 'minimalLOG', 'Failed to delete listener row:', err.message);
    }
  }

  function handleJoin(session, msg) {
    const group = msg.group;
    if (!isGroup(group)) return sendError(session, 'join', 'bad_group', typeof group === 'number' ? { group } : {});
    let set = groupSubs.get(group);
    if (session.groups.has(group)) {
      const k = groupKeys.get(group);
      return send(session, { type: 'joined', group, key: k.key.toString('base64'), keyId: k.keyId, listeners: set.size });
    }
    if (session.groups.size >= rc.maxGroupsPerSession) return sendError(session, 'join', 'too_many_groups', { group });
    if (!set) {
      set = new Set();
      groupSubs.set(group, set);
    }
    set.add(session);
    session.groups.add(group);
    const k = groupKeys.get(group) || newGroupKey(group);
    try {
      stmts.insertListener.run(session.dbId, session.userId, group, now());
    } catch (err) {
      log('radio', 'minimalLOG', 'Failed to persist listener:', err.message);
    }
    log('radio', 'debugLOG', `Join group ${group} by user ${shortId(session.userId)}`);
    send(session, { type: 'joined', group, key: k.key.toString('base64'), keyId: k.keyId, listeners: set.size });
    broadcastListeners(group, session);
    // transmissions already in progress: audio follows, so announce the speakers
    if (!session.muted.has(group)) announceGroupTx(session, group, 'rx_start');
  }

  function handleLeave(session, msg) {
    const group = msg.group;
    if (!isGroup(group)) return sendError(session, 'leave', 'bad_group', typeof group === 'number' ? { group } : {});
    if (!session.groups.has(group)) return sendError(session, 'leave', 'not_joined', { group });
    endTx(session, targetKey({ kind: 'group', group }));
    if (!session.muted.has(group)) announceGroupTx(session, group, 'rx_stop');
    removeFromGroup(session, group);
    log('radio', 'debugLOG', `Leave group ${group} by user ${shortId(session.userId)}`);
    send(session, { type: 'left', group });
  }

  function handleMute(session, msg, muted) {
    const group = msg.group;
    const op = muted ? 'mute' : 'unmute';
    if (!isGroup(group)) return sendError(session, op, 'bad_group', typeof group === 'number' ? { group } : {});
    const changed = session.muted.has(group) !== muted;
    const joined = session.groups.has(group);
    // close the open receptions before muting, announce them after unmuting
    if (muted && changed && joined) announceGroupTx(session, group, 'rx_stop');
    if (muted) session.muted.add(group);
    else session.muted.delete(group);
    send(session, { type: 'muted', group, muted });
    if (!muted && changed && joined) announceGroupTx(session, group, 'rx_start');
  }

  // ---------------------------------------------------------------------------
  // Private calls
  // ---------------------------------------------------------------------------

  function handleCallOpen(session, msg) {
    const number = msg.number;
    if (!isCallNumber(number)) return sendError(session, 'call_open', 'bad_number', typeof number === 'number' ? { number } : {});
    const peer = stmts.userByNumber.get(number);
    if (!peer) return sendError(session, 'call_open', 'unknown_number', { number });
    if (peer.id === session.userId) return sendError(session, 'call_open', 'self', { number });
    if (!session.calls.has(number) && session.calls.size >= rc.maxCallsPerSession) {
      return sendError(session, 'call_open', 'too_many_calls', { number });
    }
    session.calls.set(number, peer.id);
    const { entry: pk, created } = ensurePairKey(session.userId, peer.id);
    pk.lastActivity = now();
    if (created) {
      // new key (first call or after deletion): the opener, all peer sessions and
      // every other session of both users that still knows the channel
      distributePairKey(session.userId, peer.id, pk);
    } else {
      const key = pk.key.toString('base64');
      send(session, { type: 'call_ready', number, name: peer.display_name, online: isOnline(peer.id), key, keyId: pk.keyId });
      for (const s of userSessions(peer.id)) {
        send(s, { type: 'call_ready', number: session.number, name: session.name, online: true, key, keyId: pk.keyId });
      }
    }
    log('radio', 'debugLOG', `Call open by user ${shortId(session.userId)} to #${number}`);
  }

  function handleCallClose(session, msg) {
    const number = msg.number;
    if (!isCallNumber(number)) return sendError(session, 'call_close', 'bad_number', typeof number === 'number' ? { number } : {});
    if (!session.calls.has(number)) return sendError(session, 'call_close', 'no_call', { number });
    endTx(session, targetKey({ kind: 'private', number }));
    session.calls.delete(number);
    send(session, { type: 'call_closed', number });
  }

  // ---------------------------------------------------------------------------
  // TX signalling
  // ---------------------------------------------------------------------------

  function handleTx(session, msg, start) {
    const op = start ? 'tx_start' : 'tx_stop';
    const parsed = parseTarget(msg.target);
    if (parsed.error) return sendError(session, op, parsed.error, parsed.extra);
    const target = parsed.target;
    const key = targetKey(target);
    if (!start) {
      endTx(session, key); // no-op when nothing is open
      return;
    }
    if (target.kind === 'group' && !session.groups.has(target.group)) {
      return sendError(session, op, 'not_joined', { group: target.group });
    }
    if (target.kind === 'private' && !session.calls.has(target.number)) {
      return sendError(session, op, 'no_call', { number: target.number });
    }
    const recipients = recipientsFor(session, target);
    if (!session.openTx.has(key)) {
      // Each opened transmission is stored and fanned out: separate, tighter limit
      if (!takeToken(session.limiter.tx, rc.maxTxStartPerSecond, rc.txStartBurst, now())) {
        stats.txStartRateLimited++;
        return overrun(session, 'tx_start');
      }
      session.openTx.set(key, target);
      logTx(session, target, 'start');
      const rx = rxMessage('rx_start', session, target);
      for (const s of recipients) send(s, rx);
    }
    send(session, { type: 'tx_ack', target, listeners: recipients.length });
  }

  // ---------------------------------------------------------------------------
  // Control rate limiting
  // ---------------------------------------------------------------------------

  function takeLimiterState(deviceId, t) {
    const prev = limiterByDevice.get(deviceId);
    limiterByDevice.delete(deviceId);
    if (prev) {
      const { closedAt: _closedAt, ...state } = prev;
      return state;
    }
    return {
      ctrl: { tokens: rc.controlBurst, at: t },
      tx: { tokens: rc.txStartBurst, at: t },
      overrunWindowStart: t,
      overrunCount: 0,
    };
  }

  /** Token bucket: refill perSecond tokens per second up to burst; take one. */
  function takeToken(bucket, perSecond, burst, t) {
    if (t < bucket.at) bucket.at = t; // clock went backwards
    bucket.tokens = Math.min(burst, bucket.tokens + ((t - bucket.at) * perSecond) / 1000);
    bucket.at = t;
    if (bucket.tokens < 1) return false;
    bucket.tokens -= 1;
    return true;
  }

  /**
   * A control message was dropped because of a rate limit. Messages are
   * dropped silently (no amplification); a session that keeps overrunning
   * is closed with 4400.
   */
  function overrun(session, op) {
    const t = now();
    const lim = session.limiter;
    if (t - lim.overrunWindowStart >= rc.controlOverrunWindowMs || t < lim.overrunWindowStart) {
      lim.overrunWindowStart = t;
      lim.overrunCount = 0;
    }
    if (++lim.overrunCount === 1) {
      log('radio', 'attackLOG', `Control rate limit hit (${op}): user ${shortId(session.userId)} (${session.transport})`);
    }
    if (lim.overrunCount >= rc.controlOverrunCloseAfter) {
      // the count stays: a quick reconnect that keeps flooding is closed again at once
      stats.sessionsClosedForOverrun++;
      log('radio', 'attackLOG', `Session closed after persistent control overrun: user ${shortId(session.userId)}`);
      closeSession(session);
      try {
        session.conn.close(CLOSE_PROTOCOL, 'rate_limited');
      } catch {
        /* ignore */
      }
    }
  }

  /** tx_stop that ends an open transmission is never dropped (no stuck receivers). */
  function endsOpenTx(session, msg) {
    if (!msg || typeof msg !== 'object' || msg.type !== 'tx_stop') return false;
    const parsed = parseTarget(msg.target);
    return !parsed.error && session.openTx.has(targetKey(parsed.target));
  }

  // ---------------------------------------------------------------------------
  // Message dispatch
  // ---------------------------------------------------------------------------

  /**
   * Handle a JSON control message of an authenticated session. msg is the
   * parsed message, or null when the text could not be parsed (bad_message).
   * Every control message, valid or not, counts against the session's
   * control rate limit.
   */
  function handleControl(session, msg) {
    if (session.closed) return;
    const t = now();
    session.lastSeen = t;
    if (!takeToken(session.limiter.ctrl, rc.maxControlPerSecond, rc.controlBurst, t) && !endsOpenTx(session, msg)) {
      stats.controlRateLimited++;
      return overrun(session, msg && typeof msg.type === 'string' ? msg.type.slice(0, 32) : 'invalid');
    }
    if (!msg || typeof msg !== 'object' || Array.isArray(msg) || typeof msg.type !== 'string') {
      return sendError(session, null, 'bad_message');
    }
    switch (msg.type) {
      case 'auth': // only valid as the first message of a connection
        return sendError(session, 'auth', 'bad_message');
      case 'ping':
        return send(session, { type: 'pong', t: now() });
      case 'join':
        return handleJoin(session, msg);
      case 'leave':
        return handleLeave(session, msg);
      case 'mute':
        return handleMute(session, msg, true);
      case 'unmute':
        return handleMute(session, msg, false);
      case 'call_open':
        return handleCallOpen(session, msg);
      case 'call_close':
        return handleCallClose(session, msg);
      case 'tx_start':
        return handleTx(session, msg, true);
      case 'tx_stop':
        return handleTx(session, msg, false);
      default:
        return sendError(session, msg.type.slice(0, 32), 'bad_message');
    }
  }

  /** Handle a binary audio frame of an authenticated session. */
  function handleFrame(session, buf) {
    if (session.closed) return;
    const t = now();
    session.lastSeen = t;
    stats.framesIn++;
    if (!isValidFrame(buf)) {
      stats.framesDropped++;
      return;
    }
    if (t - session.frameWindowStart >= 1000) {
      session.frameWindowStart = t;
      session.frameCount = 0;
    }
    if (++session.frameCount > rc.maxFramesPerSecond) {
      stats.framesRateLimited++;
      return;
    }
    const kind = buf[1];
    const channel = buf.readUInt16BE(2);
    let recipients;
    if (kind === KIND_GROUP) {
      if (!session.groups.has(channel)) {
        stats.framesDropped++;
        return;
      }
      recipients = recipientsFor(session, { kind: 'group', group: channel });
    } else if (kind === KIND_PRIVATE) {
      const peerId = session.calls.get(channel);
      if (!peerId) {
        stats.framesDropped++;
        return;
      }
      const pk = pairKeys.get(pairKeyOf(session.userId, peerId));
      if (pk) pk.lastActivity = t;
      recipients = [...userSessions(peerId)]; // offline peer: dropped (no mailbox)
    } else {
      stats.framesDropped++;
      return;
    }
    if (recipients.length === 0) return;
    const out = rewriteFrame(buf, session.number);
    for (const s of recipients) {
      if (s.closed) continue;
      try {
        s.conn.sendBinary(out);
        stats.framesForwarded++;
      } catch (err) {
        log('radio', 'debugLOG', 'sendBinary failed:', err.message);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Maintenance & admin
  // ---------------------------------------------------------------------------

  /** Heartbeat timeout, DB/device touch, idle private keys. */
  function sweep() {
    const t = now();
    for (const s of [...sessions.values()]) {
      if (t - s.lastSeen > rc.heartbeatTimeoutMs) {
        log('radio', 'debugLOG', `Heartbeat timeout: user ${shortId(s.userId)} (${s.transport})`);
        closeSession(s);
        try {
          s.conn.close(CLOSE_TIMEOUT, 'timeout');
        } catch {
          /* ignore */
        }
        continue;
      }
      if (t - s.lastDbTouch >= rc.dbTouchIntervalMs) {
        s.lastDbTouch = t;
        try {
          stmts.touchSession.run(t, s.dbId);
          devices.touch(s.deviceId); // an active radio session counts as device usage
        } catch (err) {
          log('radio', 'minimalLOG', 'touch failed:', err.message);
        }
      }
    }
    for (const [pk, entry] of [...pairKeys]) {
      if (t - entry.lastActivity > rc.pairKeyIdleMs) deletePairKey(pk);
    }
    for (const [pk, last] of [...lastPairKeyId]) {
      if (t - last.at > rc.pairKeyIdRetentionMs) lastPairKeyId.delete(pk);
    }
    for (const [deviceId, st] of [...limiterByDevice]) {
      if (t - st.closedAt > rc.controlOverrunWindowMs) limiterByDevice.delete(deviceId);
    }
  }

  /** A user was deleted: forget every pair key (and keyId) that involves the user. */
  function forgetUser(userId) {
    const involves = (pk) => {
      const [a, b] = pk.split('|');
      return a === userId || b === userId;
    };
    for (const pk of [...pairKeys.keys()]) if (involves(pk)) pairKeys.delete(pk);
    for (const pk of [...lastPairKeyId.keys()]) if (involves(pk)) lastPairKeyId.delete(pk);
  }

  /**
   * A user's profile changed (name and/or call number, PATCH /v1/me or the
   * admin API). Keeps every party consistent:
   * - the user's sessions: cached number/name (frame header, rx_start/rx_stop);
   *   transmissions in progress are re-announced (rx_stop with the old
   *   identity, rx_start with the new one) so receivers can match them;
   * - peers with a call to the user: their call entry moves from the old to
   *   the new number (an open transmission to the old number ends), they get
   *   call_closed(old) and call_ready(new number/name, same pair key);
   * - peers the user has a call open to (they know the user by its old
   *   number from the unsolicited call_ready): call_closed(old) + call_ready.
   */
  function onUserUpdated(userRow) {
    if (!userRow) return;
    const uid = userRow.id;
    const newNumber = userRow.call_number;
    const own = [...userSessions(uid)];
    const oldNumber = own.length ? own[0].number : null;
    const numberChanged = oldNumber !== null && oldNumber !== newNumber;

    // 1. Own sessions: end the old identity of open transmissions, refresh the cache
    const reannounce = [];
    for (const s of own) {
      const before = { number: s.number, name: s.name };
      if (before.number !== newNumber) {
        for (const target of s.openTx.values()) {
          const stop = rxMessage('rx_stop', s, target, before);
          for (const r of recipientsFor(s, target)) send(r, stop);
          reannounce.push([s, target]);
        }
      }
      s.number = newNumber;
      s.name = userRow.display_name;
    }

    // 2. Peers' call entries pointing to this user under an old number
    const peerUsers = new Set();
    const remapped = new Set();
    for (const other of [...sessions.values()]) {
      if (other.userId === uid) continue;
      for (const [number, peerId] of [...other.calls]) {
        if (peerId !== uid) continue;
        peerUsers.add(other.userId);
        if (number === newNumber) continue;
        endTx(other, targetKey({ kind: 'private', number })); // rx_stop while the old entry still resolves
        other.calls.delete(number);
        if (other.calls.has(newNumber)) endTx(other, targetKey({ kind: 'private', number: newNumber })); // stale entry
        other.calls.set(newNumber, uid);
        send(other, { type: 'call_closed', number });
        remapped.add(other);
      }
    }
    for (const s of own) for (const p of s.calls.values()) peerUsers.add(p);

    // 3. call_ready with the new identity (and the pair key) to the peers' sessions
    const me = { number: newNumber, name: userRow.display_name };
    for (const peerId of peerUsers) {
      const { entry, created } = ensurePairKey(uid, peerId);
      for (const { session: s, peerId: shown } of pairAudience(uid, peerId)) {
        if (s.userId === uid) {
          // the peer's identity did not change; only a regenerated key (idle) is news
          if (created) send(s, callReadyFor(s, shown, entry, userInfo(peerId)));
          continue;
        }
        // knew the user by the old number from an unsolicited call_ready
        if (numberChanged && !remapped.has(s) && callNumberIn(s, uid) === null) {
          send(s, { type: 'call_closed', number: oldNumber });
        }
        send(s, callReadyFor(s, shown, entry, me));
      }
    }

    // 4. Open transmissions of the user under the new identity
    for (const [s, target] of reannounce) {
      if (!s.openTx.has(targetKey(target))) continue;
      const start = rxMessage('rx_start', s, target);
      for (const r of recipientsFor(s, target)) send(r, start);
    }
  }

  /** Admin: test rx_start/rx_stop to a group without audio. */
  function txTest(group, action) {
    const set = groupSubs.get(group) || new Set();
    const type = action === 'start' ? 'rx_start' : 'rx_stop';
    const msg = { type, kind: 'group', group, from: { number: 0, name: 'Test' } };
    let count = 0;
    for (const s of set) {
      if (s.muted.has(group)) continue;
      send(s, msg);
      count++;
    }
    try {
      txlog.add({ kind: 'group', group, senderUserId: null, senderNumber: null, action, meta: { test: true } });
    } catch (err) {
      log('radio', 'minimalLOG', 'Failed to store TX test event:', err.message);
    }
    if (action === 'stop') broadcastListeners(group);
    return { group, action, listeners: count };
  }

  function listSessions() {
    const out = [];
    for (const s of sessions.values()) {
      const u = stmts.userById.get(s.userId);
      out.push({
        session: s.dbId.slice(0, 12),
        userId: s.userId,
        displayName: u ? u.display_name : null,
        callNumber: u ? u.call_number : null,
        deviceId: s.deviceId,
        deviceName: s.deviceName,
        platform: s.platform,
        appVersion: s.appVersion,
        transport: s.transport,
        groups: [...s.groups].sort((a, b) => a - b),
        muted: [...s.muted].sort((a, b) => a - b),
        calls: [...s.calls.keys()].sort((a, b) => a - b),
        transmitting: [...s.openTx.values()],
        createdAt: s.createdAt,
        lastSeen: s.lastSeen,
      });
    }
    return out;
  }

  function activeDbIds() {
    const set = new Set();
    for (const s of sessions.values()) set.add(s.dbId);
    return set;
  }

  /** Close every session (shutdown). */
  function closeAll(code = 1001, reason = 'shutdown') {
    for (const s of [...sessions.values()]) {
      closeSession(s);
      try {
        s.conn.close(code, reason);
      } catch {
        /* ignore */
      }
    }
  }

  return {
    openSession,
    activate,
    handleControl,
    handleFrame,
    disconnect,
    closeSession,
    kickUser,
    kickDevice,
    forgetUser,
    touch,
    sweep,
    sendError,
    isOnline,
    onUserUpdated,
    txTest,
    listSessions,
    activeDbIds,
    groupCount,
    closeAll,
    getStats: () => ({ ...stats, sessions: sessions.size, groups: groupSubs.size, groupKeys: groupKeys.size, pairKeys: pairKeys.size }),
    _internals: { sessions, groupKeys, pairKeys, lastGroupKeyId, lastPairKeyId },
  };
}

module.exports = {
  createRadio,
  isValidFrame,
  rewriteFrame,
  FRAME_VERSION,
  KIND_GROUP,
  KIND_PRIVATE,
  MIN_FRAME_LEN,
  MAX_FRAME_LEN,
  CLOSE_TIMEOUT,
  CLOSE_AUTH,
  CLOSE_KICKED,
  CLOSE_REPLACED,
  CLOSE_PROTOCOL,
};
