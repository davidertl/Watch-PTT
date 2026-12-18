'use strict';

const { log, shortId } = require('./logger');

const DAY = 24 * 60 * 60 * 1000;
const RETENTION_NORMAL_DAYS = 2;
const RETENTION_DEBUG_DAYS = 7;

/**
 * DSGVO (GDPR) compliance module (same model as KRT-Com).
 *
 * - Delete all data of a user (account, devices, invites, TX history, sessions,
 *   policy acceptance)
 * - Automatic cleanup of old data: 2 days in compliance mode, 7 days in debug
 *   mode. Cleans tx_events, orphaned radio_sessions/group_listeners and used,
 *   expired or revoked invites; devices unused for 30 days are deleted.
 * - Debug mode suspends the compliance mode (HTTPS enforcement) while it is
 *   active and extends the retention to 7 days (still deleted automatically,
 *   see docs/privacy-policy.md). Turning debug mode off restores the
 *   operator's compliance setting.
 * - Scheduler: the first run follows shortly after the start when the last
 *   cleanup (persisted in server_state) is overdue or unknown, then every
 *   24 hours. Restarts therefore never postpone the cleanup.
 * - Ban list (a ban also revokes the unused invites the user created) and
 *   privacy policy acceptance.
 */
function createDsgvo({
  db,
  now = Date.now,
  dsgvoEnabled = false,
  debugMode = false,
  deviceInactivityMs = 30 * DAY,
  schedulerIntervalMs = DAY,
  initialDelayMs = 60 * 1000,
  activeSessionIds = () => new Set(),
}) {
  // The operator's compliance setting (DSGVO_ENABLED / toggle). The effective
  // compliance mode is off while debug mode is active (KRT) and comes back
  // with the operator's setting when debug mode is turned off.
  let _setting = !!dsgvoEnabled;
  let _debugMode = !!debugMode;
  let _debugToolActive = false; // set by external tools to pause auto-cleanup
  let _schedulerHandle = null;
  let _schedulerStarted = false;
  let _nextCleanupAt = null;

  const isEnabled = () => _setting && !_debugMode;

  const stmts = {
    delTx: db.prepare('DELETE FROM tx_events WHERE sender_user_id = ? OR target_user_id = ?'),
    delListeners: db.prepare('DELETE FROM group_listeners WHERE user_id = ?'),
    delSessions: db.prepare('DELETE FROM radio_sessions WHERE user_id = ?'),
    delDevices: db.prepare('DELETE FROM devices WHERE user_id = ?'),
    delInvites: db.prepare('DELETE FROM invites WHERE created_by = ? OR used_by = ?'),
    delPolicy: db.prepare('DELETE FROM policy_acceptance WHERE user_id = ?'),
    delUser: db.prepare('DELETE FROM users WHERE id = ?'),

    cleanTx: db.prepare('DELETE FROM tx_events WHERE ts_ms < ?'),
    cleanSessionsOld: db.prepare('DELETE FROM radio_sessions WHERE last_seen_ms < ?'),
    allSessionIds: db.prepare('SELECT id FROM radio_sessions'),
    delSessionById: db.prepare('DELETE FROM radio_sessions WHERE id = ?'),
    cleanListeners: db.prepare('DELETE FROM group_listeners WHERE session_id NOT IN (SELECT id FROM radio_sessions)'),
    cleanInvites: db.prepare(`
      DELETE FROM invites
      WHERE (used_at_ms IS NOT NULL AND used_at_ms < @cutoff)
         OR (revoked_at_ms IS NOT NULL AND revoked_at_ms < @cutoff)
         OR (expires_at_ms < @cutoff)
    `),
    cleanDevices: db.prepare('DELETE FROM devices WHERE last_used_at_ms < ?'),

    ban: db.prepare(
      'INSERT OR REPLACE INTO banned_users (user_id, call_number, banned_at_ms, reason) VALUES (?, ?, ?, ?)'
    ),
    unban: db.prepare('DELETE FROM banned_users WHERE user_id = ?'),
    isBanned: db.prepare('SELECT 1 FROM banned_users WHERE user_id = ?'),
    listBanned: db.prepare('SELECT * FROM banned_users ORDER BY banned_at_ms DESC'),
    banCount: db.prepare('SELECT COUNT(*) AS cnt FROM banned_users'),

    revokeInvitesOfCreator: db.prepare(
      'UPDATE invites SET revoked_at_ms = ? WHERE created_by = ? AND used_at_ms IS NULL AND revoked_at_ms IS NULL'
    ),

    hasPolicy: db.prepare('SELECT 1 FROM policy_acceptance WHERE user_id = ? AND policy_version = ?'),
    acceptPolicy: db.prepare(
      'INSERT OR REPLACE INTO policy_acceptance (user_id, policy_version, accepted_at_ms) VALUES (?, ?, ?)'
    ),

    getState: db.prepare('SELECT value FROM server_state WHERE key = ?'),
    setState: db.prepare('INSERT OR REPLACE INTO server_state (key, value) VALUES (?, ?)'),
  };

  const LAST_CLEANUP_KEY = 'dsgvo.lastCleanup';

  function loadLastCleanup() {
    const row = stmts.getState.get(LAST_CLEANUP_KEY);
    const v = row ? Number(row.value) : NaN;
    return Number.isFinite(v) && v > 0 ? v : null;
  }

  let _lastCleanup = loadLastCleanup();

  /**
   * Delete all data for a user across all tables (hard delete).
   * The ban list entry (if any) is kept.
   */
  const deleteUser = db.transaction((userId) => {
    const uid = String(userId);
    const deleted = {
      tx_events: stmts.delTx.run(uid, uid).changes,
      group_listeners: stmts.delListeners.run(uid).changes,
      radio_sessions: stmts.delSessions.run(uid).changes,
      devices: stmts.delDevices.run(uid).changes,
      invites: stmts.delInvites.run(uid, uid).changes,
      policy_acceptance: stmts.delPolicy.run(uid).changes,
      users: stmts.delUser.run(uid).changes,
    };
    const total = Object.values(deleted).reduce((a, b) => a + b, 0);
    log('dsgvo', 'minimalLOG', `Deleted ${total} rows for user ${shortId(uid)}`, JSON.stringify(deleted));
    return { userId: uid, deleted, totalRows: total };
  });

  function retentionDays() {
    return _debugMode ? RETENTION_DEBUG_DAYS : RETENTION_NORMAL_DAYS;
  }

  /** Delete all data older than the retention period. */
  const runCleanup = db.transaction(() => {
    const t = now();
    const days = retentionDays();
    const cutoff = t - days * DAY;

    const deleted = {
      tx_events: stmts.cleanTx.run(cutoff).changes,
      radio_sessions: stmts.cleanSessionsOld.run(cutoff).changes,
      group_listeners: 0,
      invites: 0,
      devices: 0,
    };
    // Orphaned sessions: rows without a live session in this process
    const active = activeSessionIds();
    for (const row of stmts.allSessionIds.all()) {
      if (!active.has(row.id)) deleted.radio_sessions += stmts.delSessionById.run(row.id).changes;
    }
    deleted.group_listeners = stmts.cleanListeners.run().changes;
    deleted.invites = stmts.cleanInvites.run({ cutoff }).changes;
    deleted.devices = stmts.cleanDevices.run(t - deviceInactivityMs).changes;

    const total = Object.values(deleted).reduce((a, b) => a + b, 0);
    _lastCleanup = t;
    stmts.setState.run(LAST_CLEANUP_KEY, String(t));
    log('dsgvo', 'minimalLOG', `Cleanup: deleted ${total} rows older than ${days} days`, JSON.stringify(deleted));
    return { deleted, totalRows: total, retentionDays: days, cutoffTs: cutoff, lastCleanup: _lastCleanup };
  });

  /**
   * Scheduled auto-cleanup: runs in compliance mode (2 days) and in debug mode
   * (7 days). Only when the operator disabled both, nothing is deleted
   * automatically.
   */
  function scheduledCleanup() {
    if (!_setting && !_debugMode) {
      log('dsgvo', 'debugLOG', 'Scheduled cleanup skipped: DSGVO compliance mode disabled');
      return null;
    }
    if (_debugToolActive) {
      log('dsgvo', 'debugLOG', 'Scheduled cleanup skipped: debug tool is active');
      return null;
    }
    log('dsgvo', 'debugLOG', 'Running scheduled cleanup...');
    try {
      return runCleanup();
    } catch (err) {
      log('dsgvo', 'minimalLOG', 'Scheduled cleanup failed:', err.message);
      return null;
    }
  }

  /**
   * Delay until the next scheduled cleanup: due 24 h after the last cleanup
   * (persisted, so a restart does not reset it); overdue or unknown -> after
   * initialDelayMs (lets the server finish starting first).
   */
  function nextDelay() {
    const t = now();
    const due = _lastCleanup === null ? t : _lastCleanup + schedulerIntervalMs;
    return Math.min(Math.max(due - t, initialDelayMs), schedulerIntervalMs);
  }

  function scheduleNext(delayMs) {
    _nextCleanupAt = now() + delayMs;
    _schedulerHandle = setTimeout(() => {
      _schedulerHandle = null;
      scheduledCleanup();
      // daily rhythm from here on (also when this run was skipped or failed)
      if (_schedulerStarted) scheduleNext(schedulerIntervalMs);
    }, delayMs);
    _schedulerHandle.unref();
  }

  function startScheduler() {
    if (_schedulerStarted) return;
    _schedulerStarted = true;
    const delay = nextDelay();
    scheduleNext(delay);
    log(
      'dsgvo',
      'minimalLOG',
      `Scheduler started (every ${Math.round(schedulerIntervalMs / 3600000)}h, next run in ${Math.round(delay / 60000)} min). ` +
        `Enabled=${isEnabled()}, DebugMode=${_debugMode}`
    );
  }

  function stopScheduler() {
    _schedulerStarted = false;
    _nextCleanupAt = null;
    if (_schedulerHandle) {
      clearTimeout(_schedulerHandle);
      _schedulerHandle = null;
    }
  }

  /** Operator toggle of the compliance mode. */
  function setEnabled(enabled) {
    _setting = !!enabled;
    if (_setting && _debugMode) {
      // Compliance mode and debug mode are mutually exclusive (KRT behaviour)
      _debugMode = false;
      log('dsgvo', 'minimalLOG', 'Debug mode DISABLED because compliance mode was enabled');
    }
    log('dsgvo', 'minimalLOG', `Compliance mode ${_setting ? 'ENABLED' : 'DISABLED'}`);
  }

  function setDebugMode(enabled) {
    _debugMode = !!enabled;
    if (_debugMode) {
      log('dsgvo', 'minimalLOG', 'Debug mode ENABLED | DSGVO compliance mode suspended, retention extended to 7 days');
    } else {
      log('dsgvo', 'minimalLOG', `Debug mode DISABLED | compliance mode back to the operator setting (${_setting ? 'ENABLED' : 'DISABLED'})`);
    }
  }

  function setDebugToolActive(active) {
    _debugToolActive = !!active;
    if (_debugToolActive) log('dsgvo', 'minimalLOG', 'Debug tool active | automatic cleanup paused');
  }

  function getStatus() {
    const warnings = [];
    if (!isEnabled()) {
      if (_debugMode) warnings.push('DSGVO compliance mode is DISABLED because debug mode is active');
      else warnings.push('DSGVO compliance mode is DISABLED | user data will NOT be auto-deleted');
    }
    if (_debugToolActive) warnings.push('A debug tool is currently active | automatic cleanup is paused');
    return {
      dsgvoEnabled: isEnabled(),
      // operator setting that applies again when debug mode is turned off
      dsgvoSetting: _setting,
      debugMode: _debugMode,
      debugToolActive: _debugToolActive,
      retentionDays: retentionDays(),
      schedulerRunning: _schedulerStarted,
      lastCleanup: _lastCleanup,
      nextCleanup: _schedulerStarted ? _nextCleanupAt : null,
      bannedCount: stmts.banCount.get().cnt,
      warnings,
    };
  }

  // --- Ban management ---

  /**
   * Ban a user. Unused invites created by the user are revoked as well, so a
   * ban cannot be evaded with codes handed out earlier.
   */
  const banUser = db.transaction((userId, callNumber, reason) => {
    const t = now();
    stmts.ban.run(String(userId), Number.isInteger(callNumber) ? callNumber : null, t, reason || null);
    const invitesRevoked = stmts.revokeInvitesOfCreator.run(t, String(userId)).changes;
    log('dsgvo', 'minimalLOG', 'Banned user', shortId(userId), `(${invitesRevoked} pending invite(s) revoked)`);
    return { invitesRevoked };
  });

  function unbanUser(userId) {
    const changes = stmts.unban.run(String(userId)).changes;
    log('dsgvo', 'minimalLOG', 'Unbanned user', shortId(userId), 'rows:', changes);
    return changes > 0;
  }

  function isBanned(userId) {
    return !!stmts.isBanned.get(String(userId));
  }

  function listBanned() {
    return stmts.listBanned.all().map((r) => ({
      userId: r.user_id,
      callNumber: r.call_number,
      bannedAt: r.banned_at_ms,
      reason: r.reason,
    }));
  }

  /** Ban first, then delete all data (ban entry is kept). */
  function deleteAndBanUser(userId, callNumber, reason) {
    banUser(userId, callNumber, reason || 'data deletion');
    const result = deleteUser(userId);
    return { ...result, banned: true };
  }

  // --- Policy acceptance ---

  function hasPolicyAcceptance(userId, policyVersion) {
    return !!stmts.hasPolicy.get(String(userId), String(policyVersion));
  }

  function acceptPolicy(userId, policyVersion) {
    stmts.acceptPolicy.run(String(userId), String(policyVersion), now());
    log('dsgvo', 'debugLOG', 'User', shortId(userId), 'accepted policy version', policyVersion);
  }

  return {
    isEnabled,
    deleteUser,
    runCleanup,
    scheduledCleanup,
    startScheduler,
    stopScheduler,
    setEnabled,
    setDebugMode,
    setDebugToolActive,
    getStatus,
    banUser,
    unbanUser,
    isBanned,
    listBanned,
    deleteAndBanUser,
    hasPolicyAcceptance,
    acceptPolicy,
  };
}

module.exports = { createDsgvo, RETENTION_NORMAL_DAYS, RETENTION_DEBUG_DAYS };
