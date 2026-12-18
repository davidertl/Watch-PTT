'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const { startServer, createUser, addDevice, adminInvite, WsClient, ADMIN_TOKEN, sleep } = require('./helpers');

test('admin API', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());

  await t.test('authentication: token required, constant-time compare, loopback or HTTPS', async () => {
    let r = await srv.api('GET', '/admin/dsgvo/status');
    assert.equal(r.status, 403);
    assert.equal(r.body.error, 'forbidden');
    r = await srv.api('GET', '/admin/dsgvo/status', { headers: { 'x-admin-token': ADMIN_TOKEN + 'x' } });
    assert.equal(r.status, 403);
    r = await srv.api('GET', '/admin/dsgvo/status', { headers: { 'x-admin-token': '' } });
    assert.equal(r.status, 403);
    // remote client over plain HTTP (behind the proxy)
    r = await srv.api('GET', '/admin/dsgvo/status', { headers: { 'x-admin-token': ADMIN_TOKEN, 'x-forwarded-for': '203.0.113.7', 'x-forwarded-proto': 'http' } });
    assert.equal(r.status, 403);
    assert.equal(r.body.error, 'https_required');
    // remote client over HTTPS with the right token
    r = await srv.api('GET', '/admin/dsgvo/status', { headers: { 'x-admin-token': ADMIN_TOKEN, 'x-forwarded-for': '203.0.113.7', 'x-forwarded-proto': 'https' } });
    assert.equal(r.status, 200);
    r = await srv.admin('GET', '/admin/dsgvo/status');
    assert.equal(r.status, 200);
    assert.equal(r.body.ok, true);
  });

  await t.test('admin token missing in the configuration disables the admin API', async () => {
    const s2 = await startServer({ env: { ADMIN_TOKEN: '' } });
    try {
      const r = await s2.api('GET', '/admin/dsgvo/status', { headers: { 'x-admin-token': '' } });
      assert.equal(r.status, 403);
    } finally {
      await s2.close();
    }
  });

  await t.test('POST /admin/reload re-reads the policy file', async () => {
    fs.writeFileSync(srv.policyFile, '# Neue Richtlinie\n\nGeändert.\n');
    const r = await srv.admin('POST', '/admin/reload');
    assert.equal(r.status, 200);
    assert.equal(r.body.data.loaded, true);
    assert.equal(r.body.data.policyVersion, '1.0');
    const p = await srv.api('GET', '/privacy-policy');
    assert.match(p.body.data.text, /Geändert/);
  });

  await t.test('DSGVO status / toggle / debug mode', async () => {
    let r = await srv.admin('GET', '/admin/dsgvo/status');
    assert.equal(r.body.data.dsgvoEnabled, false);
    assert.equal(r.body.data.retentionDays, 2);
    assert.ok(Array.isArray(r.body.data.warnings));
    r = await srv.admin('POST', '/admin/dsgvo/toggle', { enabled: true });
    assert.equal(r.body.data.dsgvoEnabled, true);
    assert.deepEqual(r.body.data.warnings, []);
    r = await srv.admin('POST', '/admin/dsgvo/debug', { enabled: true });
    assert.equal(r.body.data.debugMode, true);
    assert.equal(r.body.data.dsgvoEnabled, false, 'debug mode disables compliance mode');
    assert.equal(r.body.data.retentionDays, 7);
    r = await srv.admin('POST', '/admin/dsgvo/toggle', { enabled: true });
    assert.equal(r.body.data.dsgvoEnabled, true);
    assert.equal(r.body.data.debugMode, false, 'compliance mode disables debug mode');
    r = await srv.admin('POST', '/admin/dsgvo/toggle', { enabled: 'yes' });
    assert.equal(r.status, 400);
    r = await srv.admin('POST', '/admin/dsgvo/debug', {});
    assert.equal(r.status, 400);
    r = await srv.admin('POST', '/admin/dsgvo/toggle', { enabled: false });
    assert.equal(r.body.data.dsgvoEnabled, false);
  });

  await t.test('POST /admin/dsgvo/cleanup returns the deleted counts', async () => {
    const r = await srv.admin('POST', '/admin/dsgvo/cleanup');
    assert.equal(r.status, 200);
    for (const k of ['tx_events', 'radio_sessions', 'group_listeners', 'invites', 'devices']) assert.equal(typeof r.body.data.deleted[k], 'number');
    assert.equal(r.body.data.retentionDays, 2);
    const s = await srv.admin('GET', '/admin/dsgvo/status');
    assert.equal(typeof s.body.data.lastCleanup, 'number');
  });

  await t.test('POST /admin/dsgvo/delete-user deletes everything and kicks sessions', async () => {
    const u = await createUser(srv, { number: 701 });
    const watch = await addDevice(srv, u.token, 'watchos');
    const w1 = await WsClient.open(srv, u.token);
    const w2 = await WsClient.open(srv, watch.token);
    w1.send({ type: 'join', group: 150 });
    await w1.next('joined');
    w1.send({ type: 'tx_start', target: { kind: 'group', group: 150 } });
    await w1.next('tx_ack');
    let r = await srv.admin('POST', '/admin/dsgvo/delete-user', { callNumber: 701 });
    assert.equal(r.status, 200);
    assert.equal(r.body.data.kicked, 2);
    assert.equal(r.body.data.deleted.users, 1);
    assert.equal(r.body.data.deleted.devices, 2);
    assert.ok(r.body.data.deleted.tx_events >= 1);
    for (const w of [w1, w2]) {
      assert.deepEqual(await w.next('kicked'), { type: 'kicked', reason: 'deleted' });
      assert.equal((await w.waitClose()).code, 4003);
    }
    const db = srv.backend.db;
    assert.equal(db.prepare('SELECT COUNT(*) c FROM users WHERE id = ?').get(u.user.id).c, 0);
    assert.equal(db.prepare('SELECT COUNT(*) c FROM tx_events WHERE sender_user_id = ?').get(u.user.id).c, 0);
    assert.equal(db.prepare('SELECT COUNT(*) c FROM radio_sessions WHERE user_id = ?').get(u.user.id).c, 0);
    assert.equal(db.prepare('SELECT COUNT(*) c FROM policy_acceptance WHERE user_id = ?').get(u.user.id).c, 0);
    assert.equal((await srv.api('GET', '/v1/me', { token: u.token })).status, 401);
    // the number is free again
    assert.equal((await srv.api('POST', '/v1/auth/check-number', { body: { code: (await adminInvite(srv)).code, callNumber: 701 } })).body.data.available, true);
    r = await srv.admin('POST', '/admin/dsgvo/delete-user', { callNumber: 701 });
    assert.equal(r.status, 404);
    r = await srv.admin('POST', '/admin/dsgvo/delete-user', {});
    assert.equal(r.status, 400);
    r = await srv.admin('POST', '/admin/dsgvo/delete-user', { callNumber: 5 });
    assert.equal(r.status, 400);
  });

  await t.test('ban / bans / unban', async () => {
    const u = await createUser(srv, { name: 'Gesperrt', number: 702 });
    const w = await WsClient.open(srv, u.token);
    let r = await srv.admin('POST', '/admin/ban', { userId: u.user.id, reason: 'Spam' });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.data, { userId: u.user.id, callNumber: 702, banned: true, kicked: 1, invitesRevoked: 0 });
    assert.deepEqual(await w.next('kicked'), { type: 'kicked', reason: 'banned' });
    assert.equal((await w.waitClose()).code, 4003);
    r = await srv.api('GET', '/v1/me', { token: u.token });
    assert.equal(r.status, 403);
    assert.equal(r.body.error, 'banned');
    const w2 = await WsClient.connect(srv);
    assert.deepEqual(await w2.auth(u.token), { type: 'auth_error', reason: 'banned' });
    r = await srv.admin('GET', '/admin/bans');
    const entry = r.body.data.bans.find((b) => b.userId === u.user.id);
    assert.equal(entry.callNumber, 702);
    assert.equal(entry.reason, 'Spam');
    assert.equal(typeof entry.bannedAt, 'number');
    r = await srv.admin('GET', '/admin/users');
    assert.equal(r.body.data.users.find((x) => x.id === u.user.id).banned, true);
    r = await srv.admin('POST', '/admin/unban', { userId: u.user.id });
    assert.deepEqual(r.body.data, { removed: true });
    assert.equal((await srv.api('GET', '/v1/me', { token: u.token })).status, 200);
    r = await srv.admin('POST', '/admin/unban', { userId: u.user.id });
    assert.deepEqual(r.body.data, { removed: false });
    r = await srv.admin('POST', '/admin/unban', {});
    assert.equal(r.status, 400);
    r = await srv.admin('POST', '/admin/ban', { callNumber: 998 });
    assert.equal(r.status, 404);
    r = await srv.admin('POST', '/admin/ban', { reason: 'x' });
    assert.equal(r.status, 400);
  });

  await t.test('POST /admin/dsgvo/delete-and-ban', async () => {
    const u = await createUser(srv, { number: 703 });
    const w = await WsClient.open(srv, u.token);
    const r = await srv.admin('POST', '/admin/dsgvo/delete-and-ban', { callNumber: 703, reason: 'Missbrauch' });
    assert.equal(r.status, 200);
    assert.equal(r.body.data.banned, true);
    assert.equal(r.body.data.kicked, 1);
    assert.equal(r.body.data.deleted.users, 1);
    assert.deepEqual(await w.next('kicked'), { type: 'kicked', reason: 'banned' });
    const bans = (await srv.admin('GET', '/admin/bans')).body.data.bans;
    const b = bans.find((x) => x.userId === u.user.id);
    assert.equal(b.callNumber, 703);
    assert.equal(b.reason, 'Missbrauch');
    assert.equal(srv.backend.db.prepare('SELECT COUNT(*) c FROM users WHERE id = ?').get(u.user.id).c, 0);
  });

  await t.test('log levels', async () => {
    let r = await srv.admin('GET', '/admin/log-level');
    assert.equal(r.body.data.global, 'minimalLOG');
    for (const s of ['radio', 'http', 'auth', 'dsgvo', 'admin']) assert.ok(s in r.body.data);
    r = await srv.admin('POST', '/admin/log-level', { service: 'radio', level: 'debugLOG' });
    assert.equal(r.status, 200);
    assert.equal(r.body.data.radio, 'debugLOG (override)');
    assert.equal(r.body.data.http, 'minimalLOG');
    r = await srv.admin('POST', '/admin/log-level', { level: 'attackLOG' });
    assert.equal(r.body.data.global, 'attackLOG');
    assert.equal(r.body.data.radio, 'attackLOG', 'setting all clears overrides');
    r = await srv.admin('POST', '/admin/log-level', { level: 'verbose' });
    assert.equal(r.status, 400);
    r = await srv.admin('POST', '/admin/log-level', { service: 'nope', level: 'debugLOG' });
    assert.equal(r.status, 400);
    await srv.admin('POST', '/admin/log-level', { level: 'minimalLOG' });
  });

  await t.test('invites: create / list / revoke', async () => {
    let r = await srv.admin('POST', '/admin/invites', { role: 'admin', note: 'Erster Admin', expiresInHours: 24 });
    assert.equal(r.status, 200);
    const inv = r.body.data.invite;
    assert.match(inv.code, /^[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$/);
    assert.equal(inv.role, 'admin');
    assert.equal(inv.note, 'Erster Admin');
    assert.equal(inv.expiresAt - inv.createdAt, 24 * 3600 * 1000);
    r = await srv.admin('GET', '/admin/invites');
    let listed = r.body.data.invites.find((x) => x.id === inv.id);
    assert.equal(listed.status, 'valid');
    assert.equal(listed.code, undefined, 'codes are never listed');
    assert.equal(listed.createdByName, null);
    r = await srv.admin('DELETE', `/admin/invites/${inv.id}`);
    assert.deepEqual(r.body.data, { revoked: true });
    listed = (await srv.admin('GET', '/admin/invites')).body.data.invites.find((x) => x.id === inv.id);
    assert.equal(listed.status, 'revoked');
    assert.equal((await srv.admin('DELETE', '/admin/invites/unknown')).status, 404);
    assert.equal((await srv.admin('POST', '/admin/invites', { role: 'root' })).status, 400);
    assert.equal((await srv.admin('POST', '/admin/invites', { role: 'user', expiresInHours: 169 })).status, 400);
    assert.equal((await srv.admin('POST', '/admin/invites', { role: 'user', note: 'x'.repeat(65) })).status, 400);
    r = await srv.admin('POST', '/admin/invites', { role: 'user' });
    assert.equal(r.body.data.invite.expiresAt - r.body.data.invite.createdAt, 72 * 3600 * 1000);
  });

  await t.test('users: list, role, number, revoke devices', async () => {
    const u = await createUser(srv, { name: 'Lena', number: 704 });
    const other = await createUser(srv, { number: 705 });
    const watch = await addDevice(srv, u.token, 'wearos');
    const w = await WsClient.open(srv, watch.token);
    let r = await srv.admin('GET', '/admin/users');
    const row = r.body.data.users.find((x) => x.id === u.user.id);
    assert.deepEqual(row, { ...u.user, devices: 2, online: true, banned: false });

    r = await srv.admin('POST', `/admin/users/${u.user.id}/role`, { role: 'moderator' });
    assert.equal(r.body.data.user.role, 'moderator');
    assert.equal((await srv.admin('POST', `/admin/users/${u.user.id}/role`, { role: 'boss' })).status, 400);
    assert.equal((await srv.admin('POST', '/admin/users/unknown/role', { role: 'user' })).status, 404);

    // number change: taken -> 409; success updates the live session's sender number
    r = await srv.admin('POST', `/admin/users/${u.user.id}/number`, { callNumber: 705 });
    assert.equal(r.status, 409);
    assert.equal(r.body.error, 'number_taken');
    assert.equal((await srv.admin('POST', `/admin/users/${u.user.id}/number`, { callNumber: 1000 })).status, 400);
    assert.equal((await srv.admin('POST', '/admin/users/unknown/number', { callNumber: 706 })).status, 404);
    r = await srv.admin('POST', `/admin/users/${u.user.id}/number`, { callNumber: 706 });
    assert.equal(r.body.data.user.callNumber, 706);
    const o = await WsClient.open(srv, other.token);
    for (const c of [w, o]) {
      c.send({ type: 'join', group: 160 });
      await c.next('joined');
    }
    const f = Buffer.alloc(60);
    f[0] = 1;
    f[1] = 1;
    f.writeUInt16BE(160, 2);
    w.sendBinary(f);
    assert.equal((await o.nextBinary()).readUInt16BE(4), 706);

    r = await srv.admin('POST', `/admin/users/${u.user.id}/revoke-devices`);
    assert.deepEqual(r.body.data, { revoked: 2, kicked: 1 });
    assert.deepEqual(await w.next('kicked'), { type: 'kicked', reason: 'revoked' });
    assert.equal((await w.waitClose()).code, 4003);
    assert.equal((await srv.api('GET', '/v1/me', { token: u.token })).status, 401);
    assert.equal((await srv.api('GET', '/v1/me', { token: watch.token })).status, 401);
    assert.equal((await srv.admin('POST', '/admin/users/unknown/revoke-devices')).status, 404);
    await o.close();
  });

  await t.test('sessions, tx/recent, tx/test, stats', async () => {
    const a = await createUser(srv, { name: 'Sender', number: 710 });
    const b = await createUser(srv, { name: 'Hörer', number: 711 });
    const c = await createUser(srv, { name: 'Stumm', number: 712 });
    const wa = await WsClient.open(srv, a.token);
    const wb = await WsClient.open(srv, b.token);
    const wc = await WsClient.open(srv, c.token);
    for (const w of [wa, wb, wc]) {
      w.send({ type: 'join', group: 170 });
      await w.next('joined');
    }
    wc.send({ type: 'mute', group: 170 });
    await wc.next('muted');
    await sleep(30);
    for (const w of [wa, wb, wc]) w.json.drain();

    let r = await srv.admin('GET', '/admin/sessions');
    const s = r.body.data.sessions.find((x) => x.userId === a.user.id);
    assert.equal(s.transport, 'ws');
    assert.equal(s.callNumber, 710);
    assert.deepEqual(s.groups, [170]);
    assert.equal(s.platform, 'watchos');
    assert.equal(typeof s.session, 'string');
    assert.equal(r.body.data.sessions.find((x) => x.userId === c.user.id).muted[0], 170);

    wa.send({ type: 'tx_start', target: { kind: 'group', group: 170 } });
    await wa.next('tx_ack');
    await wb.next('rx_start');
    wa.send({ type: 'tx_stop', target: { kind: 'group', group: 170 } });
    await wb.next('rx_stop');
    await wb.next('listeners');
    await wa.next('listeners');
    r = await srv.admin('GET', '/admin/tx/recent?limit=2&group=170');
    assert.equal(r.body.data.events.length, 2);
    assert.equal(r.body.data.events[0].action, 'stop');
    assert.equal(r.body.data.events[0].senderName, 'Sender');
    assert.equal(r.body.data.events[0].senderNumber, 710);
    assert.equal(r.body.data.events[0].group, 170);
    r = await srv.admin('GET', '/admin/tx/recent?limit=1');
    assert.equal(r.body.data.events.length, 1);
    assert.equal((await srv.admin('GET', '/admin/tx/recent?group=5')).status, 400);

    r = await srv.admin('POST', '/admin/tx/test', { group: 170, action: 'start' });
    assert.deepEqual(r.body.data, { group: 170, action: 'start', listeners: 2 });
    const rx = { type: 'rx_start', kind: 'group', group: 170, from: { number: 0, name: 'Test' } };
    assert.deepEqual(await wa.next('rx_start'), rx);
    assert.deepEqual(await wb.next('rx_start'), rx);
    await wc.expectNo('rx_start');
    r = await srv.admin('POST', '/admin/tx/test', { group: 170, action: 'stop' });
    assert.equal(r.body.data.listeners, 2);
    assert.deepEqual(await wb.next('rx_stop'), { ...rx, type: 'rx_stop' });
    assert.deepEqual(await wb.next('listeners'), { type: 'listeners', group: 170, count: 3 });
    const ev = (await srv.admin('GET', '/admin/tx/recent?limit=1')).body.data.events[0];
    assert.equal(ev.action, 'stop');
    assert.deepEqual(ev.meta, { test: true });
    assert.equal((await srv.admin('POST', '/admin/tx/test', { group: 170, action: 'go' })).status, 400);
    assert.equal((await srv.admin('POST', '/admin/tx/test', { group: 1, action: 'start' })).status, 400);

    r = await srv.admin('GET', '/admin/stats');
    assert.equal(r.body.data.sessions, 3);
    assert.ok(r.body.data.groups >= 1);
    await Promise.all([wa.close(), wb.close(), wc.close()]);
  });
});
