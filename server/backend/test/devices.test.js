'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startServer, createUser, addDevice, WsClient } = require('./helpers');

const MIN = 60 * 1000;
const DAY = 24 * 60 * MIN;

test('profile, devices, directory', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 456 });
  const ben = await createUser(srv, { name: 'Ben', number: 789 });

  await t.test('PATCH /v1/me updates name and number', async () => {
    let r = await srv.api('PATCH', '/v1/me', { token: anna.token, body: { displayName: ' Anna B. ' } });
    assert.equal(r.status, 200);
    assert.equal(r.body.data.user.displayName, 'Anna B.');
    assert.equal(r.body.data.user.callNumber, 456);
    r = await srv.api('PATCH', '/v1/me', { token: anna.token, body: { callNumber: 457 } });
    assert.equal(r.body.data.user.callNumber, 457);
    r = await srv.api('PATCH', '/v1/me', { token: anna.token, body: { callNumber: 456, displayName: 'Anna' } });
    assert.equal(r.body.data.user.callNumber, 456);
    assert.equal(r.body.data.user.displayName, 'Anna');
  });

  await t.test('PATCH /v1/me errors', async () => {
    let r = await srv.api('PATCH', '/v1/me', { token: anna.token, body: { callNumber: 789 } });
    assert.equal(r.status, 409);
    assert.equal(r.body.error, 'number_taken');
    for (const body of [{}, { callNumber: 50 }, { displayName: '' }, { displayName: 'a\u0000b' }]) {
      r = await srv.api('PATCH', '/v1/me', { token: anna.token, body });
      assert.equal(r.status, 400, JSON.stringify(body));
      assert.equal(r.body.error, 'bad_request');
    }
    r = await srv.api('PATCH', '/v1/me', { token: anna.token, body: { callNumber: 456 } });
    assert.equal(r.status, 200, 'own number is not "taken"');
  });

  await t.test('GET /v1/directory/:number with online flag', async () => {
    let r = await srv.api('GET', '/v1/directory/789', { token: anna.token });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.data, { callNumber: 789, displayName: 'Ben', online: false });
    const ws = await WsClient.open(srv, ben.token);
    r = await srv.api('GET', '/v1/directory/789', { token: anna.token });
    assert.equal(r.body.data.online, true);
    await ws.close();
    r = await srv.api('GET', '/v1/directory/789', { token: anna.token });
    assert.equal(r.body.data.online, false);
    r = await srv.api('GET', '/v1/directory/555', { token: anna.token });
    assert.equal(r.status, 404);
    assert.equal(r.body.error, 'not_found');
    for (const n of ['99', '1000', 'abc', '12a']) {
      r = await srv.api('GET', `/v1/directory/${n}`, { token: anna.token });
      assert.equal(r.status, 400, n);
    }
  });

  await t.test('devices list with current flag; revoke another device kicks its session', async () => {
    const watch = await addDevice(srv, anna.token, 'watchos', 'Apple Watch');
    let r = await srv.api('GET', '/v1/me/devices', { token: anna.token });
    assert.equal(r.status, 200);
    assert.equal(r.body.data.devices.length, 2);
    const cur = r.body.data.devices.find((d) => d.current);
    assert.equal(cur.id, anna.device.id);
    const w = r.body.data.devices.find((d) => !d.current);
    assert.equal(w.platform, 'watchos');
    assert.equal(w.name, 'Apple Watch');

    const ws = await WsClient.open(srv, watch.token);
    r = await srv.api('DELETE', `/v1/me/devices/${watch.device.id}`, { token: anna.token });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.data, { revoked: true });
    const kicked = await ws.next('kicked');
    assert.equal(kicked.reason, 'revoked');
    const closed = await ws.waitClose();
    assert.equal(closed.code, 4003);

    r = await srv.api('GET', '/v1/me', { token: watch.token });
    assert.equal(r.status, 401, 'revoked token rejected');
    r = await srv.api('DELETE', `/v1/me/devices/${watch.device.id}`, { token: anna.token });
    assert.equal(r.status, 404);
    r = await srv.api('DELETE', `/v1/me/devices/${ben.device.id}`, { token: anna.token });
    assert.equal(r.status, 404, 'foreign device is not_found');
  });

  await t.test('DELETE /v1/me deletes all data, frees the number and kicks sessions', async () => {
    const carl = await createUser(srv, { name: 'Carl', number: 321 });
    const ws = await WsClient.open(srv, carl.token);
    ws.send({ type: 'join', group: 123 });
    await ws.next('joined');
    const r = await srv.api('DELETE', '/v1/me', { token: carl.token });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.data, { deleted: true });
    assert.equal((await ws.next('kicked')).reason, 'deleted');
    assert.equal((await ws.waitClose()).code, 4003);
    assert.equal((await srv.api('GET', '/v1/me', { token: carl.token })).status, 401);
    const db = srv.backend.db;
    for (const [table, col] of [['users', 'id'], ['devices', 'user_id'], ['policy_acceptance', 'user_id'], ['radio_sessions', 'user_id'], ['group_listeners', 'user_id']]) {
      assert.equal(db.prepare(`SELECT COUNT(*) c FROM ${table} WHERE ${col} = ?`).get(carl.user.id).c, 0, table);
    }
    const dir = await srv.api('GET', '/v1/directory/321', { token: anna.token });
    assert.equal(dir.status, 404, 'number is free again');
  });
});

test('watch enrollment: enroll code (5.1)', async (t) => {
  const srv = await startServer({ manualClock: true });
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 456 });

  await t.test('enroll code is single-use and issues a separate device token', async () => {
    const c = await srv.api('POST', '/v1/devices/enroll-code', { token: anna.token });
    assert.equal(c.status, 200);
    assert.match(c.body.data.enrollCode, /^[A-Za-z0-9_-]{43}$/);
    assert.equal(c.body.data.expiresAt, srv.clock.t + 10 * MIN);
    const r = await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: c.body.data.enrollCode, device: { platform: 'watchos', name: 'Apple Watch' } } });
    assert.equal(r.status, 200);
    assert.match(r.body.data.deviceToken, /^wpt_/);
    assert.notEqual(r.body.data.deviceToken, anna.token);
    assert.equal(r.body.data.user.id, anna.user.id);
    assert.equal(r.body.data.device.platform, 'watchos');
    assert.equal(r.body.data.device.current, true);
    const again = await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: c.body.data.enrollCode, device: { platform: 'watchos' } } });
    assert.equal(again.status, 410);
    assert.equal(again.body.error, 'code_used');
  });

  await t.test('expired enroll code -> code_expired', async () => {
    const c = await srv.api('POST', '/v1/devices/enroll-code', { token: anna.token });
    srv.clock.advance(10 * MIN + 1);
    const r = await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: c.body.data.enrollCode, device: { platform: 'wearos' } } });
    assert.equal(r.status, 410);
    assert.equal(r.body.error, 'code_expired');
  });

  await t.test('unknown / malformed enroll code -> invalid_code; bad device -> bad_request', async () => {
    let r = await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: 'A'.repeat(43), device: { platform: 'wearos' } } });
    assert.equal(r.status, 404);
    assert.equal(r.body.error, 'invalid_code');
    r = await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: 'short', device: { platform: 'wearos' } } });
    assert.equal(r.status, 404);
    r = await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: 'A'.repeat(43), device: { platform: 'nokia' } } });
    assert.equal(r.status, 400);
    r = await srv.api('POST', '/v1/devices/enroll', { body: { device: { platform: 'wearos' } } });
    assert.equal(r.status, 400);
  });

  await t.test('enroll for a banned user -> banned', async () => {
    const c = await srv.api('POST', '/v1/devices/enroll-code', { token: anna.token });
    await srv.admin('POST', '/admin/ban', { userId: anna.user.id });
    const r = await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: c.body.data.enrollCode, device: { platform: 'wearos' } } });
    assert.equal(r.status, 403);
    assert.equal(r.body.error, 'banned');
    await srv.admin('POST', '/admin/unban', { userId: anna.user.id });
  });
});

test('watch enrollment: pairing code (5.2)', async (t) => {
  const srv = await startServer({ manualClock: true });
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 456 });
  const ben = await createUser(srv, { name: 'Ben', number: 789 });

  async function start(platform = 'wearos', name = 'Galaxy Watch') {
    const r = await srv.api('POST', '/v1/pairing/start', { body: { device: { platform, name } } });
    assert.equal(r.status, 200, r.text);
    return r.body.data;
  }

  await t.test('start -> pending -> confirm -> approved exactly once', async () => {
    const p = await start();
    assert.match(p.pairingId, /^[A-Za-z0-9_-]{43}$/);
    assert.match(p.code, /^\d{6}$/);
    assert.equal(p.pollIntervalMs, 2000);
    assert.equal(p.expiresAt, srv.clock.t + 5 * MIN);
    let poll = await srv.api('POST', '/v1/pairing/poll', { body: { pairingId: p.pairingId } });
    assert.deepEqual(poll.body.data, { status: 'pending' });
    const c = await srv.api('POST', '/v1/pairing/confirm', { token: anna.token, body: { code: p.code } });
    assert.equal(c.status, 200);
    assert.deepEqual(c.body.data, { device: { platform: 'wearos', name: 'Galaxy Watch' } });
    poll = await srv.api('POST', '/v1/pairing/poll', { body: { pairingId: p.pairingId } });
    assert.equal(poll.body.data.status, 'approved');
    assert.match(poll.body.data.deviceToken, /^wpt_/);
    assert.equal(poll.body.data.user.id, anna.user.id);
    assert.equal(poll.body.data.device.platform, 'wearos');
    const me = await srv.api('GET', '/v1/me', { token: poll.body.data.deviceToken });
    assert.equal(me.body.data.user.callNumber, 456);
    poll = await srv.api('POST', '/v1/pairing/poll', { body: { pairingId: p.pairingId } });
    assert.deepEqual(poll.body.data, { status: 'expired' }, 'token is delivered only once');
    const second = await srv.api('POST', '/v1/pairing/confirm', { token: anna.token, body: { code: p.code } });
    assert.equal(second.status, 404, 'code consumed');
  });

  await t.test('expired pairing', async () => {
    const p = await start();
    srv.clock.advance(5 * MIN + 1);
    const c = await srv.api('POST', '/v1/pairing/confirm', { token: anna.token, body: { code: p.code } });
    assert.equal(c.status, 404);
    assert.equal(c.body.error, 'invalid_code');
    const poll = await srv.api('POST', '/v1/pairing/poll', { body: { pairingId: p.pairingId } });
    assert.deepEqual(poll.body.data, { status: 'expired' });
  });

  await t.test('pairing codes are unique among active pairings', async () => {
    const pairing = srv.backend.pairing;
    const seen = new Set();
    for (let i = 0; i < 3000; i++) {
      const p = pairing.startPairing({ platform: 'wearos', name: 'x' });
      assert.ok(!seen.has(p.code), 'duplicate active code ' + p.code);
      seen.add(p.code);
    }
    srv.clock.advance(11 * MIN); // let them expire and be swept
    pairing.sweep();
  });

  await t.test('max 5 failed confirms per user per 10 minutes', async () => {
    const p = await start();
    const wrong = p.code === '000000' ? '000001' : '000000';
    for (let i = 0; i < 5; i++) {
      const r = await srv.api('POST', '/v1/pairing/confirm', { token: ben.token, body: { code: wrong } });
      assert.equal(r.status, 404);
    }
    let r = await srv.api('POST', '/v1/pairing/confirm', { token: ben.token, body: { code: p.code } });
    assert.equal(r.status, 429, 'even the right code is blocked');
    assert.equal(r.body.error, 'rate_limited');
    r = await srv.api('POST', '/v1/pairing/confirm', { token: anna.token, body: { code: wrong } });
    assert.equal(r.status, 404, 'other users are not affected');
    srv.clock.advance(10 * MIN + 1);
    const p2 = await start();
    r = await srv.api('POST', '/v1/pairing/confirm', { token: ben.token, body: { code: p2.code } });
    assert.equal(r.status, 200, 'window passed');
  });

  await t.test('validation errors', async () => {
    let r = await srv.api('POST', '/v1/pairing/start', { body: { device: { platform: 'tizen' } } });
    assert.equal(r.status, 400);
    r = await srv.api('POST', '/v1/pairing/confirm', { token: anna.token, body: { code: '12345' } });
    assert.equal(r.status, 400);
    r = await srv.api('POST', '/v1/pairing/confirm', { token: anna.token, body: {} });
    assert.equal(r.status, 400);
    r = await srv.api('POST', '/v1/pairing/poll', { body: {} });
    assert.equal(r.status, 400);
    r = await srv.api('POST', '/v1/pairing/poll', { body: { pairingId: 'A'.repeat(43) } });
    assert.deepEqual(r.body.data, { status: 'expired' });
  });
});

test('device token sliding expiry (30 days) and last_used throttling', async (t) => {
  const srv = await startServer({ manualClock: true });
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 456 });
  const lastUsed = () => srv.backend.db.prepare('SELECT last_used_at_ms v FROM devices WHERE id = ?').get(anna.device.id).v;

  await t.test('last_used_at_ms is written at most once per minute', async () => {
    const t0 = lastUsed();
    srv.clock.advance(30 * 1000);
    await srv.api('GET', '/v1/me', { token: anna.token });
    assert.equal(lastUsed(), t0, 'no write within the minute');
    srv.clock.advance(31 * 1000);
    await srv.api('GET', '/v1/me', { token: anna.token });
    assert.equal(lastUsed(), srv.clock.t, 'written after a minute');
  });

  await t.test('sliding: used every 29 days stays valid', async () => {
    for (let i = 0; i < 3; i++) {
      srv.clock.advance(29 * DAY);
      const r = await srv.api('GET', '/v1/me', { token: anna.token });
      assert.equal(r.status, 200, `round ${i}`);
    }
  });

  await t.test('31 days without use -> unauthorized and device deleted', async () => {
    const watch = await addDevice(srv, anna.token, 'watchos', 'Watch');
    srv.clock.advance(31 * DAY);
    const r = await srv.api('GET', '/v1/me', { token: anna.token });
    assert.equal(r.status, 401);
    assert.equal(r.body.error, 'unauthorized');
    assert.equal(srv.backend.devices.get(anna.device.id), null);
    const ws = await WsClient.connect(srv);
    const a = await ws.auth(watch.token);
    assert.deepEqual(a, { type: 'auth_error', reason: 'invalid_token' });
  });
});
