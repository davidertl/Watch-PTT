'use strict';

const crypto = require('crypto');
const { ROLES, ROLE_RANK } = require('./validate');
const { generateInviteCode, formatInviteCode, sha256Hex } = require('./tokens');
const { isUniqueViolation } = require('./db');

const HOUR = 60 * 60 * 1000;
const DEFAULT_EXPIRES_HOURS = 72;
const MIN_EXPIRES_HOURS = 1;
const MAX_EXPIRES_HOURS = 168;

/**
 * Rank rule: a moderator may only create 'user' codes, an admin may create
 * every role. Plain users may not create codes at all.
 * creatorRole null means the admin CLI (x-admin-token) which may create every role.
 */
function canCreateRole(creatorRole, targetRole) {
  if (creatorRole === null) return true;
  if (creatorRole === 'admin') return true;
  if (creatorRole === 'moderator') return targetRole === 'user';
  return false;
}

function canManageInvites(role) {
  return ROLE_RANK[role] >= ROLE_RANK.moderator;
}

/**
 * Invitation codes: 12 characters Crockford base32, stored as SHA-256 hex
 * of the canonical (normalized) form. The plain code is returned only once.
 */
function createInvitesStore(db, { now = Date.now } = {}) {
  const insertStmt = db.prepare(`
    INSERT INTO invites (id, code_hash, role, note, created_by, created_at_ms, expires_at_ms)
    VALUES (@id, @code_hash, @role, @note, @created_by, @created_at_ms, @expires_at_ms)
  `);
  const byHashStmt = db.prepare('SELECT * FROM invites WHERE code_hash = ?');
  const byIdStmt = db.prepare('SELECT * FROM invites WHERE id = ?');
  const listSql = `
    SELECT i.*, uu.display_name AS used_by_name, cu.display_name AS created_by_name
    FROM invites i
    LEFT JOIN users uu ON uu.id = i.used_by
    LEFT JOIN users cu ON cu.id = i.created_by
  `;
  const listAllStmt = db.prepare(`${listSql} ORDER BY i.created_at_ms DESC`);
  const listByCreatorStmt = db.prepare(`${listSql} WHERE i.created_by = ? ORDER BY i.created_at_ms DESC`);
  const revokeStmt = db.prepare('UPDATE invites SET revoked_at_ms = ? WHERE id = ? AND revoked_at_ms IS NULL');
  const markUsedStmt = db.prepare(
    'UPDATE invites SET used_at_ms = ?, used_by = ? WHERE id = ? AND used_at_ms IS NULL AND revoked_at_ms IS NULL'
  );
  const revokePendingOfCreatorStmt = db.prepare(`
    UPDATE invites SET revoked_at_ms = @t
    WHERE created_by = @createdBy AND role = @role AND used_at_ms IS NULL AND revoked_at_ms IS NULL
  `);

  /**
   * Create an invite. Returns { row, code } where code is the plain display code.
   */
  function create({ role, expiresInHours = DEFAULT_EXPIRES_HOURS, note = null, createdBy = null }) {
    const t = now();
    for (let attempt = 0; attempt < 5; attempt++) {
      const code = generateInviteCode();
      const row = {
        id: crypto.randomUUID(),
        code_hash: sha256Hex(code),
        role,
        note,
        created_by: createdBy,
        created_at_ms: t,
        expires_at_ms: t + expiresInHours * HOUR,
      };
      try {
        insertStmt.run(row);
        return { row: byIdStmt.get(row.id), code: formatInviteCode(code) };
      } catch (err) {
        if (!isUniqueViolation(err)) throw err; // astronomically unlikely collision: retry
      }
    }
    throw new Error('could not generate a unique invite code');
  }

  /** Look up an invite by its canonical (normalized) code. */
  function findByCode(canonicalCode) {
    if (!canonicalCode) return null;
    return byHashStmt.get(sha256Hex(canonicalCode)) || null;
  }

  /** 'valid' | 'used' | 'expired' | 'revoked' */
  function status(row) {
    if (row.revoked_at_ms !== null && row.revoked_at_ms !== undefined) return 'revoked';
    if (row.used_at_ms !== null && row.used_at_ms !== undefined) return 'used';
    if (now() >= row.expires_at_ms) return 'expired';
    return 'valid';
  }

  function get(id) {
    if (typeof id !== 'string') return null;
    return byIdStmt.get(id) || null;
  }

  function list({ createdBy } = {}) {
    return createdBy === undefined ? listAllStmt.all() : listByCreatorStmt.all(createdBy);
  }

  function revoke(id) {
    revokeStmt.run(now(), id);
    return get(id);
  }

  /** Mark as used (must run inside the redeem transaction). Returns true on success. */
  function markUsed(id, userId) {
    return markUsedStmt.run(now(), userId, id).changes === 1;
  }

  /**
   * Revoke the unused invites of a creator that the creator's (new) role may
   * no longer create (rank rule), e.g. after a demotion. Returns the count.
   */
  const revokeNotCreatableBy = db.transaction((createdBy, creatorRole) => {
    const t = now();
    let changes = 0;
    for (const role of ROLES) {
      if (!canCreateRole(creatorRole, role)) changes += revokePendingOfCreatorStmt.run({ t, createdBy, role }).changes;
    }
    return changes;
  });

  return { create, findByCode, status, get, list, revoke, markUsed, revokeNotCreatableBy };
}

/** Invite as returned once on creation (contains the plain code). */
function toCreatedInvite(row, code) {
  return {
    id: row.id,
    code,
    role: row.role,
    createdAt: row.created_at_ms,
    expiresAt: row.expires_at_ms,
    note: row.note,
  };
}

/** Invite list entry (never contains the code). */
function toListedInvite(row) {
  return {
    id: row.id,
    role: row.role,
    note: row.note,
    createdAt: row.created_at_ms,
    expiresAt: row.expires_at_ms,
    usedAt: row.used_at_ms,
    usedByName: row.used_by_name || null,
    revokedAt: row.revoked_at_ms,
    createdByName: row.created_by_name || null,
  };
}

/** Parse expiresInHours: undefined -> default; integer 1..168; otherwise null (invalid). */
function parseExpiresInHours(value) {
  if (value === undefined || value === null) return DEFAULT_EXPIRES_HOURS;
  if (!Number.isInteger(value) || value < MIN_EXPIRES_HOURS || value > MAX_EXPIRES_HOURS) return null;
  return value;
}

module.exports = {
  createInvitesStore,
  canCreateRole,
  canManageInvites,
  toCreatedInvite,
  toListedInvite,
  parseExpiresInHours,
  DEFAULT_EXPIRES_HOURS,
};
