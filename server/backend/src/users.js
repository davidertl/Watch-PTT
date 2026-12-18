'use strict';

const crypto = require('crypto');
const { isUniqueViolation } = require('./db');

class NumberTakenError extends Error {
  constructor() {
    super('number_taken');
    this.code = 'number_taken';
  }
}

/**
 * User accounts. Users have an internal UUID, a display name, a unique
 * personal call number (100-999) and a role (user < moderator < admin).
 */
function createUsersStore(db, { now = Date.now } = {}) {
  const insertStmt = db.prepare(`
    INSERT INTO users (id, display_name, call_number, role, created_at_ms, updated_at_ms)
    VALUES (@id, @display_name, @call_number, @role, @created_at_ms, @updated_at_ms)
  `);
  const getByIdStmt = db.prepare('SELECT * FROM users WHERE id = ?');
  const getByNumberStmt = db.prepare('SELECT * FROM users WHERE call_number = ?');
  const updateNameStmt = db.prepare('UPDATE users SET display_name = ?, updated_at_ms = ? WHERE id = ?');
  const updateNumberStmt = db.prepare('UPDATE users SET call_number = ?, updated_at_ms = ? WHERE id = ?');
  const updateRoleStmt = db.prepare('UPDATE users SET role = ?, updated_at_ms = ? WHERE id = ?');
  const listStmt = db.prepare(`
    SELECT u.*,
      (SELECT COUNT(*) FROM devices d WHERE d.user_id = u.id) AS device_count,
      EXISTS (SELECT 1 FROM banned_users b WHERE b.user_id = u.id) AS banned
    FROM users u
    ORDER BY u.call_number ASC
  `);

  function create({ displayName, callNumber, role }) {
    const t = now();
    const row = {
      id: crypto.randomUUID(),
      display_name: displayName,
      call_number: callNumber,
      role,
      created_at_ms: t,
      updated_at_ms: t,
    };
    try {
      insertStmt.run(row);
    } catch (err) {
      if (isUniqueViolation(err)) throw new NumberTakenError();
      throw err;
    }
    return row;
  }

  function getById(id) {
    if (typeof id !== 'string') return null;
    return getByIdStmt.get(id) || null;
  }

  function getByNumber(number) {
    if (!Number.isInteger(number)) return null;
    return getByNumberStmt.get(number) || null;
  }

  /** Update display name and/or call number atomically. Throws NumberTakenError. */
  const update = db.transaction((id, { displayName, callNumber }) => {
    const t = now();
    if (displayName !== undefined) updateNameStmt.run(displayName, t, id);
    if (callNumber !== undefined) {
      const holder = getByNumberStmt.get(callNumber);
      if (holder && holder.id !== id) throw new NumberTakenError();
      try {
        updateNumberStmt.run(callNumber, t, id);
      } catch (err) {
        if (isUniqueViolation(err)) throw new NumberTakenError();
        throw err;
      }
    }
    return getByIdStmt.get(id) || null;
  });

  function setRole(id, role) {
    updateRoleStmt.run(role, now(), id);
    return getById(id);
  }

  function list() {
    return listStmt.all();
  }

  return { create, getById, getByNumber, update, setRole, list };
}

/** Public User object (PROTOCOL 2.1). */
function toPublicUser(row) {
  if (!row) return null;
  return {
    id: row.id,
    displayName: row.display_name,
    callNumber: row.call_number,
    role: row.role,
    createdAt: row.created_at_ms,
  };
}

module.exports = { createUsersStore, toPublicUser, NumberTakenError };
