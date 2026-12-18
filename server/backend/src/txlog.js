'use strict';

/**
 * TX history (KRT tx_events): every tx_start / tx_stop of a group or private
 * call is stored with time, target and sender. Removed by the DSGVO cleanup.
 */
function createTxLog(db, { now = Date.now } = {}) {
  const insertStmt = db.prepare(`
    INSERT INTO tx_events (kind, group_id, target_number, target_user_id, sender_user_id, sender_number, action, ts_ms, meta_json)
    VALUES (@kind, @group_id, @target_number, @target_user_id, @sender_user_id, @sender_number, @action, @ts_ms, @meta_json)
  `);
  const listRecentStmt = db.prepare(`
    SELECT t.*, u.display_name AS sender_name
    FROM tx_events t LEFT JOIN users u ON u.id = t.sender_user_id
    ORDER BY t.ts_ms DESC, t.id DESC
    LIMIT ?
  `);
  const listRecentByGroupStmt = db.prepare(`
    SELECT t.*, u.display_name AS sender_name
    FROM tx_events t LEFT JOIN users u ON u.id = t.sender_user_id
    WHERE t.group_id = ?
    ORDER BY t.ts_ms DESC, t.id DESC
    LIMIT ?
  `);

  /**
   * @param {{ kind: 'group'|'private', group?: number, targetNumber?: number,
   *   targetUserId?: string, senderUserId?: string|null, senderNumber?: number|null,
   *   action: 'start'|'stop', meta?: object }} ev
   */
  function add(ev) {
    insertStmt.run({
      kind: ev.kind,
      group_id: ev.kind === 'group' ? ev.group : null,
      target_number: ev.kind === 'private' ? ev.targetNumber : null,
      target_user_id: ev.kind === 'private' ? ev.targetUserId || null : null,
      sender_user_id: ev.senderUserId || null,
      sender_number: ev.senderNumber ?? null,
      action: ev.action,
      ts_ms: now(),
      meta_json: ev.meta ? JSON.stringify(ev.meta) : null,
    });
  }

  function listRecent(limit = 50, group = null) {
    const rows = group === null ? listRecentStmt.all(limit) : listRecentByGroupStmt.all(group, limit);
    return rows.map(toPublicTxEvent);
  }

  return { add, listRecent };
}

function toPublicTxEvent(row) {
  let meta = null;
  if (row.meta_json) {
    try { meta = JSON.parse(row.meta_json); } catch { meta = null; }
  }
  return {
    id: row.id,
    kind: row.kind,
    group: row.group_id,
    targetNumber: row.target_number,
    senderNumber: row.sender_number,
    senderName: row.sender_name || null,
    action: row.action,
    ts: row.ts_ms,
    meta,
  };
}

module.exports = { createTxLog };
