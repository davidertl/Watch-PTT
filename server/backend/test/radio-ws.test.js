'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startServer, createUser, addDevice, WsClient, sleep } = require('./helpers');

test('radio WebSocket: authentication and session rules', async (t) => {
  const srv = await startServer({ manualClock: true, config: { radio: { authTimeoutMs: 200 } } });
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 456 });

  await t.test('auth_ok carries sessionId, user, audio profile and heartbeat', async () => {
    const c = await WsClient.connect(srv);
    const ok = await c.auth(anna.token);
    assert.equal(ok.type, 'auth_ok');
    assert.equal(typeof ok.sessionId, 'string');
    assert.ok(ok.sessionId.length >= 32);
    assert.deepEqual(ok.user, anna.user);
    assert.deepEqual(ok.audio, { codec: 'opus', sampleRate: 48000, channels: 1, frameMs: 20, bitrate: 32000 });
    assert.equal(ok.heartbeatMs, 15000);
    const row = srv.backend.db.prepare('SELECT * FROM radio_sessions WHERE user_id = ?').get(anna.user.id);
    assert.equal(row.transport, 'ws');
    assert.notEqual(row.id, ok.sessionId, 'session id is stored hashed');
    await c.close();
    await sleep(20);
    assert.equal(srv.backend.db.prepare('SELECT COUNT(*) c FROM radio_sessions').get().c, 0);
  });

  await t.test('invalid token -> auth_error invalid_token + close 4001', async () => {
    const c = await WsClient.connect(srv);
    assert.deepEqual(await c.auth('wpt_' + 'B'.repeat(43)), { type: 'auth_error', reason: 'invalid_token' });
    assert.equal((await c.waitClose()).code, 4001);
  });

  await t.test('unsupported protocol -> protocol_unsupported', async () => {
    const c = await WsClient.connect(srv);
    assert.deepEqual(await c.auth(anna.token, { platform: 'watchos', app: '1.0.0', protocol: 2 }), { type: 'auth_error', reason: 'protocol_unsupported' });
    assert.equal((await c.waitClose()).code, 4001);
    const c2 = await WsClient.connect(srv);
    assert.equal((await c2.auth(anna.token, null)).reason, 'protocol_unsupported');
  });

  await t.test('first message other than auth -> close 4400', async () => {
    const c = await WsClient.connect(srv);
    c.send({ type: 'join', group: 123 });
    assert.equal((await c.waitClose()).code, 4400);
    const c2 = await WsClient.connect(srv);
    c2.sendBinary(Buffer.alloc(50));
    assert.equal((await c2.waitClose()).code, 4400);
  });

  await t.test('no auth within the auth timeout -> close 4001', async () => {
    const c = await WsClient.connect(srv);
    assert.equal((await c.waitClose(2000)).code, 4001);
  });

  await t.test('banned user -> auth_error banned', async () => {
    const b = await createUser(srv, { name: 'Bad', number: 666 });
    await srv.admin('POST', '/admin/ban', { callNumber: 666 });
    const c = await WsClient.connect(srv);
    assert.deepEqual(await c.auth(b.token), { type: 'auth_error', reason: 'banned' });
    assert.equal((await c.waitClose()).code, 4001);
  });

  await t.test('policy not accepted -> auth_error policy_required', async () => {
    srv.backend.policy.setVersion('9.9');
    const c = await WsClient.connect(srv);
    assert.deepEqual(await c.auth(anna.token), { type: 'auth_error', reason: 'policy_required' });
    srv.backend.policy.setVersion('1.0');
  });

  await t.test('same device logs in again -> old session kicked (replaced, 4009)', async () => {
    const c1 = await WsClient.open(srv, anna.token);
    c1.send({ type: 'join', group: 123 });
    await c1.next('joined');
    const c2 = await WsClient.open(srv, anna.token);
    assert.deepEqual(await c1.next('kicked'), { type: 'kicked', reason: 'replaced' });
    assert.equal((await c1.waitClose()).code, 4009);
    assert.notEqual(c1.authOk.sessionId, c2.authOk.sessionId);
    // the server holds no state across sessions: the new session is not joined
    c2.send({ type: 'leave', group: 123 });
    assert.deepEqual(await c2.next('error'), { type: 'error', op: 'leave', reason: 'not_joined', group: 123 });
    await c2.close();
  });

  await t.test('max 3 concurrent sessions per user', async () => {
    const devs = [anna, await addDevice(srv, anna.token, 'watchos'), await addDevice(srv, anna.token, 'ios'), await addDevice(srv, anna.token, 'wearos')];
    const open = [];
    for (let i = 0; i < 3; i++) open.push(await WsClient.open(srv, devs[i].token));
    const c4 = await WsClient.connect(srv);
    assert.deepEqual(await c4.auth(devs[3].token), { type: 'auth_error', reason: 'too_many_sessions' });
    assert.equal((await c4.waitClose()).code, 4001);
    // replacing the session of an already connected device is still possible
    const again = await WsClient.open(srv, devs[1].token);
    assert.equal((await open[1].next('kicked')).reason, 'replaced');
    await open[0].close();
    await sleep(20);
    const c5 = await WsClient.open(srv, devs[3].token);
    await Promise.all([again.close(), open[2].close(), c5.close()]);
  });

  await t.test('ping -> pong with server time; heartbeat timeout closes with 4000', async () => {
    const c = await WsClient.open(srv, anna.token);
    c.send({ type: 'ping' });
    assert.deepEqual(await c.next('pong'), { type: 'pong', t: srv.clock.t });
    srv.clock.advance(59 * 1000);
    srv.backend.radio.sweep();
    c.send({ type: 'ping' });
    await c.next('pong');
    srv.clock.advance(59 * 1000);
    srv.backend.radio.sweep();
    assert.equal(c.closed, null, 'activity resets the timeout');
    srv.clock.advance(2 * 1000);
    srv.backend.radio.sweep();
    assert.equal((await c.waitClose()).code, 4000);
  });

  await t.test('unknown and malformed control messages -> error bad_message', async () => {
    const c = await WsClient.open(srv, anna.token);
    c.sendRaw('{not json');
    assert.deepEqual(await c.next('error'), { type: 'error', op: null, reason: 'bad_message' });
    c.send({ type: 'fly' });
    assert.deepEqual(await c.next('error'), { type: 'error', op: 'fly', reason: 'bad_message' });
    c.send({ type: 'auth', token: anna.token, client: { protocol: 1 } });
    assert.deepEqual(await c.next('error'), { type: 'error', op: 'auth', reason: 'bad_message' });
    c.send([1, 2]);
    assert.equal((await c.next('error')).reason, 'bad_message');
    await c.close();
  });
});

test('radio WebSocket: groups, listeners and keys', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 456 });
  const ben = await createUser(srv, { name: 'Ben', number: 789 });
  const cara = await createUser(srv, { name: 'Cara', number: 123 });

  await t.test('join returns key/keyId/listeners; others get listeners updates', async () => {
    const a = await WsClient.open(srv, anna.token);
    const b = await WsClient.open(srv, ben.token);
    a.send({ type: 'join', group: 123 });
    const ja = await a.next('joined');
    assert.equal(ja.group, 123);
    assert.equal(Buffer.from(ja.key, 'base64').length, 32);
    assert.equal(ja.keyId, 0);
    assert.equal(ja.listeners, 1);
    b.send({ type: 'join', group: 123 });
    const jb = await b.next('joined');
    assert.equal(jb.key, ja.key, 'same key for all subscribers');
    assert.equal(jb.keyId, 0);
    assert.equal(jb.listeners, 2);
    assert.deepEqual(await a.next('listeners'), { type: 'listeners', group: 123, count: 2 });
    await b.expectNo('listeners');
    // joining again is idempotent
    b.send({ type: 'join', group: 123 });
    assert.equal((await b.next('joined')).listeners, 2);
    await a.expectNo('listeners');
    // DB mirror
    assert.equal(srv.backend.db.prepare('SELECT COUNT(*) c FROM group_listeners WHERE group_id = 123').get().c, 2);
    b.send({ type: 'leave', group: 123 });
    assert.deepEqual(await b.next('left'), { type: 'left', group: 123 });
    assert.deepEqual(await a.next('listeners'), { type: 'listeners', group: 123, count: 1 });
    await Promise.all([a.close(), b.close()]);
  });

  await t.test('keyId increments mod 256 when a group is re-created; key deleted with the last subscriber', async () => {
    const a = await WsClient.open(srv, anna.token);
    const internals = srv.backend.radio._internals;
    let prevKey = null;
    a.send({ type: 'join', group: 321 });
    let j = await a.next('joined');
    assert.equal(j.keyId, 0);
    prevKey = j.key;
    a.send({ type: 'leave', group: 321 });
    await a.next('left');
    assert.equal(internals.groupKeys.has(321), false, 'key deleted');
    a.send({ type: 'join', group: 321 });
    j = await a.next('joined');
    assert.equal(j.keyId, 1);
    assert.notEqual(j.key, prevKey, 'new key');
    // jump close to the wrap-around
    a.send({ type: 'leave', group: 321 });
    await a.next('left');
    internals.lastGroupKeyId.set(321, 254);
    a.send({ type: 'join', group: 321 });
    assert.equal((await a.next('joined')).keyId, 255);
    a.send({ type: 'leave', group: 321 });
    await a.next('left');
    a.send({ type: 'join', group: 321 });
    assert.equal((await a.next('joined')).keyId, 0, 'wraps to 0');
    // disconnect of the last subscriber also deletes the key
    await a.close();
    await sleep(20);
    assert.equal(internals.groupKeys.has(321), false);
  });

  await t.test('max 4 groups per session; bad_group; not_joined', async () => {
    const a = await WsClient.open(srv, anna.token);
    for (const g of [101, 102, 103, 104]) {
      a.send({ type: 'join', group: g });
      await a.next('joined');
    }
    a.send({ type: 'join', group: 105 });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'join', reason: 'too_many_groups', group: 105 });
    for (const g of [99, 1000, 12.5]) {
      a.send({ type: 'join', group: g });
      assert.deepEqual(await a.next('error'), { type: 'error', op: 'join', reason: 'bad_group', group: g });
    }
    a.send({ type: 'join', group: '123' });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'join', reason: 'bad_group' });
    a.send({ type: 'leave', group: 200 });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'leave', reason: 'not_joined', group: 200 });
    a.send({ type: 'mute', group: 5 });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'mute', reason: 'bad_group', group: 5 });
    a.send({ type: 'leave', group: 101 });
    await a.next('left');
    a.send({ type: 'join', group: 105 });
    assert.equal((await a.next('joined')).group, 105);
    await a.close();
  });

  await t.test('mute / unmute -> muted', async () => {
    const a = await WsClient.open(srv, anna.token);
    a.send({ type: 'mute', group: 123 });
    assert.deepEqual(await a.next('muted'), { type: 'muted', group: 123, muted: true });
    a.send({ type: 'unmute', group: 123 });
    assert.deepEqual(await a.next('muted'), { type: 'muted', group: 123, muted: false });
    await a.close();
  });

  await t.test('ban kicks all sessions and rotates the group key for the remaining members', async () => {
    const a = await WsClient.open(srv, anna.token);
    const c = await WsClient.open(srv, cara.token);
    a.send({ type: 'join', group: 500 });
    const ja = await a.next('joined');
    c.send({ type: 'join', group: 500 });
    await c.next('joined');
    await a.next('listeners');
    const r = await srv.admin('POST', '/admin/ban', { callNumber: 123, reason: 'test' });
    assert.equal(r.status, 200);
    assert.equal(r.body.data.kicked, 1);
    assert.deepEqual(await c.next('kicked'), { type: 'kicked', reason: 'banned' });
    assert.equal((await c.waitClose()).code, 4003);
    assert.deepEqual(await a.next('listeners'), { type: 'listeners', group: 500, count: 1 });
    const gk = await a.next('group_key');
    assert.equal(gk.group, 500);
    assert.equal(gk.keyId, ja.keyId + 1);
    assert.notEqual(gk.key, ja.key);
    await srv.admin('POST', '/admin/unban', { userId: cara.user.id });
    await a.close();
  });
});
