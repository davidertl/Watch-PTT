'use strict';

const {
  sha256Hex,
  generatePairingCode,
  generatePairingId,
  generateEnrollCode,
  ENROLL_CODE_RE,
  PAIRING_CODE_RE,
} = require('./tokens');
const { log, shortId } = require('./logger');

/**
 * Watch enrollment (PROTOCOL 5). Both flows are short-lived and in memory only
 * (like KRT pendingOAuth); all secrets are kept as SHA-256 hashes.
 *
 * 5.1 Enroll code: phone requests a single-use code (10 min) and transfers it
 *     to the watch (WatchConnectivity / Data Layer); the watch redeems it.
 * 5.2 Pairing code: the watch starts a pairing (6-digit code, 5 min, unique
 *     among active pairings), the phone confirms the code, the watch polls.
 */
function createPairing({
  now = Date.now,
  ttlMs,
  enrollTtlMs,
  pollIntervalMs,
  maxFailures,
  failureWindowMs,
  maxActive,
}) {
  // pairingIdHash -> { codeHash, device, expiresAt, approvedBy: userId|null, approvedByDevice: deviceId|null }
  const pairings = new Map();
  // codeHash -> pairingIdHash (only active, unexpired pairings)
  const codes = new Map();
  // enrollCodeHash -> { userId, deviceId (issuing phone), expiresAt, usedAt }
  const enrollCodes = new Map();
  // userId -> [failure timestamps]
  const failures = new Map();

  function removePairing(idHash) {
    const p = pairings.get(idHash);
    if (!p) return;
    pairings.delete(idHash);
    if (codes.get(p.codeHash) === idHash) codes.delete(p.codeHash);
  }

  /** Start a pairing on the watch. Returns null when too many pairings are active. */
  function startPairing(device) {
    sweep();
    if (pairings.size >= maxActive) return null;
    let code;
    let codeHash;
    for (let i = 0; i < 1000; i++) {
      code = generatePairingCode();
      codeHash = sha256Hex(code);
      if (!codes.has(codeHash)) break;
      code = null;
    }
    if (!code) return null;
    const pairingId = generatePairingId();
    const idHash = sha256Hex(pairingId);
    const expiresAt = now() + ttlMs;
    pairings.set(idHash, { codeHash, device, expiresAt, approvedBy: null, approvedByDevice: null });
    codes.set(codeHash, idHash);
    log('auth', 'debugLOG', `Pairing started (${device.platform})`);
    return { pairingId, code, expiresAt, pollIntervalMs };
  }

  function recentFailures(userId) {
    const t = now();
    const list = (failures.get(userId) || []).filter((ts) => t - ts < failureWindowMs);
    if (list.length) failures.set(userId, list);
    else failures.delete(userId);
    return list;
  }

  /**
   * Phone (device `deviceId` of user `userId`) confirms a pairing code shown
   * on the watch. The approving device is recorded: revoking it withdraws the
   * approval (removeDevice).
   * Returns { device } | { error: 'rate_limited' | 'invalid_code' }
   */
  function confirm(userId, code, deviceId = null) {
    const list = recentFailures(userId);
    if (list.length >= maxFailures) {
      log('auth', 'attackLOG', `Pairing confirm rate limited for user ${shortId(userId)}`);
      return { error: 'rate_limited' };
    }
    const t = now();
    const idHash = PAIRING_CODE_RE.test(code) ? codes.get(sha256Hex(code)) : undefined;
    const p = idHash ? pairings.get(idHash) : null;
    if (!p || p.expiresAt <= t || p.approvedBy) {
      list.push(t);
      failures.set(userId, list);
      log('auth', 'attackLOG', `Pairing confirm failed for user ${shortId(userId)} (${list.length}/${maxFailures})`);
      return { error: 'invalid_code' };
    }
    p.approvedBy = userId;
    p.approvedByDevice = deviceId;
    // The code is consumed: it may be reused by a new pairing from now on.
    codes.delete(p.codeHash);
    log('auth', 'debugLOG', `Pairing confirmed by user ${shortId(userId)}`);
    return { device: { ...p.device } };
  }

  /**
   * Watch polls. Returns { status: 'pending' } | { status: 'expired' } |
   * { status: 'approved', userId, deviceId (approving phone), device }
   * (exactly once; pairing deleted).
   */
  function poll(pairingId) {
    const idHash = sha256Hex(pairingId);
    const p = pairings.get(idHash);
    if (!p) return { status: 'expired' };
    if (p.approvedBy) {
      removePairing(idHash);
      return { status: 'approved', userId: p.approvedBy, deviceId: p.approvedByDevice, device: { ...p.device } };
    }
    if (p.expiresAt <= now()) {
      removePairing(idHash);
      return { status: 'expired' };
    }
    return { status: 'pending' };
  }

  /**
   * Phone (device `deviceId`) requests a single-use enroll code for automatic
   * transfer to the watch. Revoking the issuing device invalidates the code.
   */
  function createEnrollCode(userId, deviceId = null) {
    sweep();
    const enrollCode = generateEnrollCode();
    const expiresAt = now() + enrollTtlMs;
    enrollCodes.set(sha256Hex(enrollCode), { userId, deviceId, expiresAt, usedAt: null });
    return { enrollCode, expiresAt };
  }

  /**
   * Watch redeems an enroll code.
   * Returns { userId, deviceId } | { error: 'invalid_code' | 'code_expired' | 'code_used' }
   */
  function consumeEnrollCode(enrollCode) {
    if (typeof enrollCode !== 'string' || !ENROLL_CODE_RE.test(enrollCode)) return { error: 'invalid_code' };
    const entry = enrollCodes.get(sha256Hex(enrollCode));
    if (!entry) return { error: 'invalid_code' };
    if (entry.usedAt) return { error: 'code_used' };
    if (entry.expiresAt <= now()) return { error: 'code_expired' };
    entry.usedAt = now();
    return { userId: entry.userId, deviceId: entry.deviceId };
  }

  /**
   * Forget everything belonging to a user (account deletion, ban, revocation
   * of all devices): enroll codes and approvals given by the user.
   */
  function removeUser(userId) {
    for (const [h, e] of enrollCodes) if (e.userId === userId) enrollCodes.delete(h);
    for (const [h, p] of pairings) if (p.approvedBy === userId) removePairing(h);
    failures.delete(userId);
  }

  /**
   * A device was revoked: its unused enroll codes become invalid and pairings
   * it approved but the watch has not picked up yet are withdrawn (the watch
   * then sees 'expired').
   */
  function removeDevice(deviceId) {
    if (!deviceId) return;
    for (const [h, e] of enrollCodes) if (e.deviceId === deviceId) enrollCodes.delete(h);
    for (const [h, p] of pairings) if (p.approvedByDevice === deviceId) removePairing(h);
  }

  /** True if pairingId belongs to a pairing the server still knows (used by the poll limiter). */
  function isKnownPairing(pairingId) {
    return typeof pairingId === 'string' && pairings.has(sha256Hex(pairingId));
  }

  /** Remove expired entries. Used enroll codes are kept until expiry (code_used). */
  function sweep() {
    const t = now();
    // keep expired pairings for one extra TTL so that late polls can report 'expired'
    for (const [h, p] of pairings) {
      if (p.expiresAt <= t && codes.get(p.codeHash) === h) codes.delete(p.codeHash);
      if (p.expiresAt + ttlMs <= t) removePairing(h);
    }
    // keep expired/used enroll codes for one extra TTL to answer code_expired/code_used
    for (const [h, e] of enrollCodes) if (e.expiresAt + enrollTtlMs <= t) enrollCodes.delete(h);
    for (const userId of failures.keys()) recentFailures(userId);
  }

  function stats() {
    return { pairings: pairings.size, activeCodes: codes.size, enrollCodes: enrollCodes.size };
  }

  return {
    startPairing,
    confirm,
    poll,
    createEnrollCode,
    consumeEnrollCode,
    removeUser,
    removeDevice,
    isKnownPairing,
    sweep,
    stats,
  };
}

module.exports = { createPairing };
