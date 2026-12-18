'use strict';

const fs = require('fs');
const path = require('path');
const Database = require('better-sqlite3');

const SCHEMA_VERSION = 2;

/**
 * Open (and create) the SQLite database in WAL mode.
 *
 * Tables: users, devices, invites, radio_sessions, group_listeners,
 *         tx_events, banned_users, policy_acceptance, server_state
 *
 * Secrets (device tokens, invite codes) are stored only as SHA-256 hex.
 * Pairings and enroll codes are short-lived and live only in memory.
 */
function initDb(dbPath) {
  if (dbPath !== ':memory:') {
    fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  }
  const db = new Database(dbPath);

  db.pragma('journal_mode = WAL');
  db.pragma('synchronous = NORMAL');
  db.pragma('foreign_keys = ON');
  db.pragma('busy_timeout = 5000');

  db.exec(`
    CREATE TABLE IF NOT EXISTS users (
      id              TEXT PRIMARY KEY,
      display_name    TEXT NOT NULL,
      call_number     INTEGER NOT NULL UNIQUE CHECK (call_number BETWEEN 100 AND 999),
      role            TEXT NOT NULL CHECK (role IN ('user','moderator','admin')),
      created_at_ms   INTEGER NOT NULL,
      updated_at_ms   INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS devices (
      id               TEXT PRIMARY KEY,
      user_id          TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      token_hash       TEXT NOT NULL UNIQUE,
      platform         TEXT NOT NULL CHECK (platform IN ('ios','android','watchos','wearos')),
      name             TEXT NOT NULL,
      created_at_ms    INTEGER NOT NULL,
      last_used_at_ms  INTEGER NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_devices_user ON devices(user_id);
    CREATE INDEX IF NOT EXISTS idx_devices_last_used ON devices(last_used_at_ms);

    CREATE TABLE IF NOT EXISTS invites (
      id              TEXT PRIMARY KEY,
      code_hash       TEXT NOT NULL UNIQUE,
      role            TEXT NOT NULL CHECK (role IN ('user','moderator','admin')),
      note            TEXT,
      created_by      TEXT REFERENCES users(id) ON DELETE SET NULL,
      created_at_ms   INTEGER NOT NULL,
      expires_at_ms   INTEGER NOT NULL,
      used_at_ms      INTEGER,
      used_by         TEXT REFERENCES users(id) ON DELETE SET NULL,
      revoked_at_ms   INTEGER
    );

    CREATE INDEX IF NOT EXISTS idx_invites_created_by ON invites(created_by);

    -- Active radio sessions (WebSocket or HTTPS fallback). id = HMAC(sessionId).
    CREATE TABLE IF NOT EXISTS radio_sessions (
      id              TEXT PRIMARY KEY,
      user_id         TEXT NOT NULL,
      device_id       TEXT NOT NULL,
      transport       TEXT NOT NULL CHECK (transport IN ('ws','http')),
      platform        TEXT,
      app_version     TEXT,
      created_at_ms   INTEGER NOT NULL,
      last_seen_ms    INTEGER NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_radio_sessions_user ON radio_sessions(user_id);

    -- Group subscriptions of active sessions (KRT: freq_listeners)
    CREATE TABLE IF NOT EXISTS group_listeners (
      session_id      TEXT NOT NULL,
      user_id         TEXT NOT NULL,
      group_id        INTEGER NOT NULL,
      joined_at_ms    INTEGER NOT NULL,
      PRIMARY KEY (session_id, group_id)
    );

    CREATE INDEX IF NOT EXISTS idx_group_listeners_group ON group_listeners(group_id);
    CREATE INDEX IF NOT EXISTS idx_group_listeners_user ON group_listeners(user_id);

    -- TX history (group and private calls), removed by the DSGVO cleanup
    CREATE TABLE IF NOT EXISTS tx_events (
      id              INTEGER PRIMARY KEY AUTOINCREMENT,
      kind            TEXT NOT NULL CHECK (kind IN ('group','private')),
      group_id        INTEGER,
      target_number   INTEGER,
      target_user_id  TEXT,
      sender_user_id  TEXT,
      sender_number   INTEGER,
      action          TEXT NOT NULL CHECK (action IN ('start','stop')),
      ts_ms           INTEGER NOT NULL,
      meta_json       TEXT
    );

    CREATE INDEX IF NOT EXISTS idx_tx_events_ts ON tx_events(ts_ms);
    CREATE INDEX IF NOT EXISTS idx_tx_events_group_ts ON tx_events(group_id, ts_ms);
    CREATE INDEX IF NOT EXISTS idx_tx_events_sender ON tx_events(sender_user_id);
    CREATE INDEX IF NOT EXISTS idx_tx_events_target ON tx_events(target_user_id);

    -- Ban list (minimal: user id, call number for admin identification, time, reason)
    CREATE TABLE IF NOT EXISTS banned_users (
      user_id         TEXT PRIMARY KEY,
      call_number     INTEGER,
      banned_at_ms    INTEGER NOT NULL,
      reason          TEXT
    );

    -- Privacy policy acceptance tracking
    CREATE TABLE IF NOT EXISTS policy_acceptance (
      user_id         TEXT NOT NULL,
      policy_version  TEXT NOT NULL,
      accepted_at_ms  INTEGER NOT NULL,
      PRIMARY KEY (user_id, policy_version)
    );

    -- Operational state that must survive restarts (no personal data),
    -- e.g. the time of the last DSGVO cleanup (schema version 2)
    CREATE TABLE IF NOT EXISTS server_state (
      key             TEXT PRIMARY KEY,
      value           TEXT NOT NULL
    );
  `);

  const current = db.pragma('user_version', { simple: true });
  if (current < SCHEMA_VERSION) db.pragma(`user_version = ${SCHEMA_VERSION}`);

  return db;
}

/** True if the error is a SQLite UNIQUE constraint violation. */
function isUniqueViolation(err) {
  return !!err && typeof err.code === 'string' && err.code.startsWith('SQLITE_CONSTRAINT') &&
    /UNIQUE/i.test(err.message || '');
}

module.exports = { initDb, isUniqueViolation, SCHEMA_VERSION };
