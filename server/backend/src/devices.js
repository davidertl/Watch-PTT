'use strict';

const crypto = require('crypto');
const { generateDeviceToken, isDeviceTokenFormat, sha256Hex } = require('./tokens');

/**
 * Devices and their opaque device tokens.
 *
 * Token format: wpt_ + base64url(32 random bytes). Stored as SHA-256 hex.
 * Valid until revoked; expires after `inactivityMs` without use (sliding).
 * last_used_at_ms is written at most once per `touchIntervalMs`.
 */
function createDevicesStore(db, { now = Date.now, inactivityMs, touchIntervalMs }) {
  const insertStmt = db.prepare(`
    INSERT INTO devices (id, user_id, token_hash, platform, name, created_at_ms, last_used_at_ms)
    VALUES (@id, @user_id, @token_hash, @platform, @name, @created_at_ms, @last_used_at_ms)
  `);
  const byHashStmt = db.prepare(`
    SELECT d.*, u.display_name AS u_display_name, u.call_number AS u_call_number,
           u.role AS u_role, u.created_at_ms AS u_created_at_ms
    FROM devices d JOIN users u ON u.id = d.user_id
    WHERE d.token_hash = ?
  `);
  const byIdStmt = db.prepare('SELECT * FROM devices WHERE id = ?');
  const listForUserStmt = db.prepare('SELECT * FROM devices WHERE user_id = ? ORDER BY created_at_ms ASC');
  const touchStmt = db.prepare('UPDATE devices SET last_used_at_ms = ? WHERE id = ? AND last_used_at_ms < ?');
  const deleteStmt = db.prepare('DELETE FROM devices WHERE id = ?');
  const deleteForUserStmt = db.prepare('DELETE FROM devices WHERE user_id = ?');
  const idsForUserStmt = db.prepare('SELECT id FROM devices WHERE user_id = ?');
  const deleteExpiredStmt = db.prepare('DELETE FROM devices WHERE last_used_at_ms < ?');

  /** Create a device for a user. Returns { token, device } (token only here). */
  function create({ userId, platform, name }) {
    const t = now();
    const token = generateDeviceToken();
    const row = {
      id: crypto.randomUUID(),
      user_id: userId,
      token_hash: sha256Hex(token),
      platform,
      name,
      created_at_ms: t,
      last_used_at_ms: t,
    };
    insertStmt.run(row);
    return { token, device: row };
  }

  /**
   * Resolve a device token. Returns { device, user } or null when the token is
   * unknown, revoked or expired (an expired device is deleted).
   */
  function authenticate(token) {
    if (!isDeviceTokenFormat(token)) return null;
    const row = byHashStmt.get(sha256Hex(token));
    if (!row) return null;
    const t = now();
    if (t - row.last_used_at_ms > inactivityMs) {
      deleteStmt.run(row.id);
      return null;
    }
    if (t - row.last_used_at_ms >= touchIntervalMs) {
      touchStmt.run(t, row.id, t);
      row.last_used_at_ms = t;
    }
    const user = {
      id: row.user_id,
      display_name: row.u_display_name,
      call_number: row.u_call_number,
      role: row.u_role,
      created_at_ms: row.u_created_at_ms,
    };
    const device = {
      id: row.id,
      user_id: row.user_id,
      platform: row.platform,
      name: row.name,
      created_at_ms: row.created_at_ms,
      last_used_at_ms: row.last_used_at_ms,
    };
    return { device, user };
  }

  /** Mark a device as used (throttled). Used for long-lived radio sessions. */
  function touch(deviceId) {
    const t = now();
    touchStmt.run(t, deviceId, t - touchIntervalMs + 1);
  }

  function get(id) {
    if (typeof id !== 'string') return null;
    return byIdStmt.get(id) || null;
  }

  function listForUser(userId) {
    return listForUserStmt.all(userId);
  }

  function revoke(id) {
    return deleteStmt.run(id).changes > 0;
  }

  /** Revoke all devices of a user. Returns the revoked device ids. */
  const revokeAllForUser = db.transaction((userId) => {
    const ids = idsForUserStmt.all(userId).map((r) => r.id);
    deleteForUserStmt.run(userId);
    return ids;
  });

  /** Delete devices unused for longer than the inactivity period. */
  function deleteExpired() {
    return deleteExpiredStmt.run(now() - inactivityMs).changes;
  }

  return { create, authenticate, touch, get, listForUser, revoke, revokeAllForUser, deleteExpired };
}

/** Public Device object (PROTOCOL 2.1). */
function toPublicDevice(row, currentDeviceId = null) {
  return {
    id: row.id,
    platform: row.platform,
    name: row.name,
    createdAt: row.created_at_ms,
    lastUsedAt: row.last_used_at_ms,
    current: row.id === currentDeviceId,
  };
}

module.exports = { createDevicesStore, toPublicDevice };
