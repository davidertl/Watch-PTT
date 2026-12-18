'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startServer, createUser, adminInvite, WsClient } = require('./helpers');

const DAY = 24 * 3600 * 1000;

test('DSGVO cleanup', async (t) => {
  const srv = await startServer({ manualClock: true });
  t.after(() => srv.close());
  const db = srv.backend.db;
  const dsgvo = srv.backend.dsgvo;
  const count = (sql, ...args) => db.prepare(sql).get(...args).c;

  await t.test('deletes tx events, sessions, invites and devices past their retention', async () => {
    const active = await createUser(srv, { number: 801 });
    const idle = await createUser(srv, { number: 802 });
    const w = await WsClient.open(srv, active.token);
    w.send({ type: 'join', group: 180 });
    await w.next('joined');
    w.send({ type: 'tx_start', target: { kind: 'group', group: 180 } });
    await w.next('tx_ack');

    // invites: one used (by the users above), one revoked, one expired, one still valid
    const revoked = await adminInvite(srv);
    await srv.admin('DELETE', `/admin/invites/${revoked.id}`);
    const shortLived = await adminInvite(srv, 'user', { expiresInHours: 1 });
    const valid = await adminInvite(srv, 'user', { expiresInHours: 168 });

    // orphaned DB rows of a session that no longer exists in this process
    db.prepare("INSERT INTO radio_sessions (id, user_id, device_id, transport, created_at_ms, last_seen_ms) VALUES ('orphan', ?, 'dev', 'ws', ?, ?)").run(idle.user.id, srv.clock.t, srv.clock.t);
    db.prepare("INSERT INTO group_listeners (session_id, group_id, user_id, joined_at_ms) VALUES ('orphan', 181, ?, ?)").run(idle.user.id, srv.clock.t);

    let r = dsgvo.runCleanup();
    assert.equal(r.deleted.tx_events, 0, 'fresh tx events are kept');
    assert.equal(r.deleted.radio_sessions, 1, 'only the orphan session row');
    assert.equal(r.deleted.group_listeners, 1);
    assert.equal(r.deleted.invites, 0);
    assert.equal(r.deleted.devices, 0);
    assert.equal(count('SELECT COUNT(*) c FROM radio_sessions WHERE user_id = ?', active.user.id), 1, 'live session kept');

    // 3 days later (retention 2 days)
    srv.clock.advance(3 * DAY);
    w.send({ type: 'ping' }); // keep the live session active
    await w.next('pong');
    srv.backend.radio.sweep(); // touches the live session row and its device
    r = dsgvo.runCleanup();
    assert.equal(r.retentionDays, 2);
    assert.equal(r.deleted.tx_events, 1);
    assert.equal(r.deleted.invites, 4, 'two used, one revoked, one expired');
    assert.equal(count('SELECT COUNT(*) c FROM invites WHERE id = ?', valid.id), 1);
    assert.equal(count('SELECT COUNT(*) c FROM invites WHERE id = ?', shortLived.id), 0);
    assert.equal(count('SELECT COUNT(*) c FROM radio_sessions WHERE user_id = ?', active.user.id), 1);
    assert.equal(count('SELECT COUNT(*) c FROM group_listeners WHERE user_id = ?', active.user.id), 1);
    assert.equal(r.deleted.devices, 0);

    // 31 days after the last use, the idle device is removed; the active one stays
    srv.clock.advance(28 * DAY);
    w.send({ type: 'ping' });
    await w.next('pong');
    srv.backend.radio.sweep();
    r = dsgvo.runCleanup();
    assert.equal(r.deleted.devices, 1);
    assert.equal(count('SELECT COUNT(*) c FROM devices WHERE user_id = ?', idle.user.id), 0);
    assert.equal(count('SELECT COUNT(*) c FROM devices WHERE user_id = ?', active.user.id), 1);
    assert.equal((await srv.api('GET', '/v1/me', { token: idle.token })).status, 401);
    assert.equal((await srv.api('GET', '/v1/me', { token: active.token })).status, 200);
    // the stop event of the open tx is written on disconnect
    w.terminate();
    await w.waitClose();
  });

  await t.test('debug mode extends retention to 7 days', async () => {
    const u = await createUser(srv, { number: 803 });
    const w = await WsClient.open(srv, u.token);
    w.send({ type: 'join', group: 182 });
    await w.next('joined');
    w.send({ type: 'tx_start', target: { kind: 'group', group: 182 } });
    await w.next('tx_ack');
    await w.close();
    dsgvo.setDebugMode(true);
    srv.clock.advance(3 * DAY);
    let r = dsgvo.runCleanup();
    assert.equal(r.retentionDays, 7);
    assert.equal(r.deleted.tx_events, 0);
    srv.clock.advance(5 * DAY);
    const expired = count('SELECT COUNT(*) c FROM tx_events WHERE ts_ms < ?', srv.clock.t - 7 * DAY);
    assert.ok(expired >= 2);
    r = dsgvo.runCleanup();
    assert.equal(r.deleted.tx_events, expired);
    assert.equal(count('SELECT COUNT(*) c FROM tx_events WHERE group_id = 182'), 0);
    dsgvo.setDebugMode(false);
  });

  await t.test('scheduled cleanup runs in compliance or debug mode, not while a debug tool is active', async () => {
    dsgvo.setEnabled(false);
    assert.equal(dsgvo.scheduledCleanup(), null, 'both modes off: no automatic deletion');
    dsgvo.setDebugMode(true);
    assert.equal(dsgvo.scheduledCleanup().retentionDays, 7, 'debug mode: 7 days');
    dsgvo.setDebugMode(false);
    dsgvo.setEnabled(true);
    dsgvo.setDebugToolActive(true);
    assert.equal(dsgvo.scheduledCleanup(), null);
    assert.ok(dsgvo.getStatus().warnings.some((w) => /debug tool/i.test(w)));
    dsgvo.setDebugToolActive(false);
    const r = dsgvo.scheduledCleanup();
    assert.equal(typeof r.totalRows, 'number');
    assert.equal(dsgvo.getStatus().lastCleanup, srv.clock.t);
    dsgvo.setEnabled(false);
  });

  await t.test('account deletion keeps the ban entry', async () => {
    const u = await createUser(srv, { number: 804 });
    await srv.admin('POST', '/admin/ban', { callNumber: 804 });
    const r = dsgvo.deleteUser(u.user.id);
    assert.equal(r.deleted.users, 1);
    assert.equal(dsgvo.isBanned(u.user.id), true);
    assert.equal(dsgvo.listBanned().find((b) => b.userId === u.user.id).callNumber, 804);
  });

  await t.test('DELETE /v1/me removes all data of the user', async () => {
    const u = await createUser(srv, { number: 805 });
    const peer = await createUser(srv, { number: 806 });
    const w = await WsClient.open(srv, u.token);
    const wp = await WsClient.open(srv, peer.token);
    w.send({ type: 'call_open', number: 806 });
    await w.next('call_ready');
    w.send({ type: 'tx_start', target: { kind: 'private', number: 806 } });
    await w.next('tx_ack');
    wp.send({ type: 'call_open', number: 805 });
    await wp.next('call_ready');
    wp.send({ type: 'tx_start', target: { kind: 'private', number: 805 } });
    await wp.next('tx_ack');
    const r = await srv.api('DELETE', '/v1/me', { token: u.token });
    assert.equal(r.status, 200);
    assert.deepEqual(await w.next('kicked'), { type: 'kicked', reason: 'deleted' });
    // events where the user was sender or target are gone
    assert.equal(count('SELECT COUNT(*) c FROM tx_events WHERE sender_user_id = ? OR target_user_id = ?', u.user.id, u.user.id), 0);
    assert.equal(count('SELECT COUNT(*) c FROM users WHERE id = ?', u.user.id), 0);
    assert.equal(count('SELECT COUNT(*) c FROM devices WHERE user_id = ?', u.user.id), 0);
    // the peer is told that the callee is offline now
    const off = await wp.next('call_ready', 2000, (m) => m.online === false);
    assert.equal(off.number, 805);
    await wp.close();
  });
});
