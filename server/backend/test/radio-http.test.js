'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startServer, createUser, addDevice, WsClient, HttpRadioClient, vector, sleep } = require('./helpers');
const { encodeRecord } = require('../src/http-transport');

const hex = (h) => Buffer.from(h, 'hex');

function groupFrame(group, seq, payloadLen = 30) {
  const b = Buffer.alloc(24 + payloadLen + 16, 0x11);
  b[0] = 1;
  b[1] = 1;
  b.writeUInt16BE(group, 2);
  b.writeUInt32BE(seq, 8);
  return b;
}

test('HTTPS fallback transport', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 456 });
  const ben = await createUser(srv, { name: 'Ben', number: 789 });

  await t.test('session creation returns the auth_ok fields + pollTimeoutMs', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    const r = await h.open();
    assert.equal(r.status, 200);
    const d = r.body.data;
    assert.equal(typeof d.sessionId, 'string');
    assert.deepEqual(d.user, anna.user);
    assert.equal(d.audio.codec, 'opus');
    assert.equal(d.heartbeatMs, 15000);
    assert.equal(d.pollTimeoutMs, 300); // test override of the 25 s default
    assert.equal(d.type, undefined);
    assert.equal(srv.backend.db.prepare("SELECT transport FROM radio_sessions WHERE user_id = ?").get(anna.user.id).transport, 'http');
    const del = await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
    assert.equal(del.status, 200);
    assert.deepEqual(del.body, { ok: true, data: { closed: true } });
    assert.equal(srv.backend.radio.isOnline(anna.user.id), false);
    assert.equal((await h.down()).status, 404);
  });

  await t.test('session creation errors map to REST errors', async () => {
    let r = await srv.api('POST', '/v1/radio/http/session', { body: { client: { protocol: 1 } } });
    assert.equal(r.status, 401);
    assert.equal(r.body.error, 'unauthorized');
    r = await srv.api('POST', '/v1/radio/http/session', { token: 'wpt_' + 'A'.repeat(43), body: { client: { protocol: 1 } } });
    assert.equal(r.status, 401);
    r = await srv.api('POST', '/v1/radio/http/session', { token: anna.token, body: { client: { protocol: 9 } } });
    assert.equal(r.status, 400);
    assert.equal(r.body.error, 'protocol_unsupported');
    r = await srv.api('POST', '/v1/radio/http/session', { token: anna.token, body: {} });
    assert.equal(r.body.error, 'protocol_unsupported');
  });

  await t.test('down/up roundtrip mixed with a WebSocket client (test vectors)', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    assert.equal((await h.open()).status, 200);
    h.startPolling();
    const w = await WsClient.open(srv, ben.token);
    assert.equal((await h.send({ type: 'join', group: 123 })).status, 200);
    const joined = await h.next('joined');
    w.send({ type: 'join', group: 123 });
    assert.equal((await w.next('joined')).key, joined.key);
    assert.deepEqual(await h.next('listeners'), { type: 'listeners', group: 123, count: 2 });

    // HTTPS -> WS: sender 456, group 123
    const up = await h.up([{ json: { type: 'tx_start', target: { kind: 'group', group: 123 } } }, { frame: hex(vector('group_client_to_server').frameHex) }]);
    assert.deepEqual(up.body, { ok: true, data: { records: 2 } });
    assert.equal((await w.next('rx_start')).from.number, 456);
    assert.equal((await w.nextBinary()).toString('hex'), vector('group_server_to_client').frameHex);
    assert.equal((await h.next('tx_ack')).listeners, 1);

    // WS -> HTTPS
    w.sendBinary(groupFrame(123, 77));
    const got = await h.nextBinary();
    assert.equal(got.readUInt16BE(4), 789);
    assert.equal(got.readUInt32BE(8), 77);

    // private call over HTTPS (vector: sender 456 -> 789)
    await h.send({ type: 'call_open', number: 789 });
    const cr = await h.next('call_ready');
    assert.equal(cr.online, true);
    assert.equal((await w.next('call_ready')).key, cr.key);
    await h.up([{ frame: hex(vector('private_client_to_server').frameHex) }]);
    assert.equal((await w.nextBinary()).toString('hex'), vector('private_server_to_client').frameHex);

    // ping works but is optional
    await h.send({ type: 'ping' });
    assert.equal(typeof (await h.next('pong')).t, 'number');

    // auth record after the session start -> bad_message
    await h.send({ type: 'auth', token: anna.token, client: { protocol: 1 } });
    assert.deepEqual(await h.next('error'), { type: 'error', op: 'auth', reason: 'bad_message' });
    // invalid JSON record -> bad_message
    const rawBad = encodeRecord(1, Buffer.from('{oops', 'utf8'));
    await srv.api('POST', `/v1/radio/http/${h.sessionId}/up`, { token: anna.token, raw: rawBad, headers: { 'content-type': 'application/octet-stream' } });
    assert.deepEqual(await h.next('error', 3000, (m) => m.op === null), { type: 'error', op: null, reason: 'bad_message' });

    // disconnect of the HTTPS sender with an open tx -> rx_stop
    await h.stop();
    assert.equal((await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token })).status, 200);
    assert.equal((await w.next('rx_stop')).from.number, 456);
    await w.close();
  });

  await t.test('cursor semantics and X-Cursor-Start', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    await h.send({ type: 'ping' });
    await h.send({ type: 'ping' });
    await h.send({ type: 'ping' });
    let r = await h.down(0);
    assert.equal(r.contentType, 'application/octet-stream');
    assert.equal(r.cursorStart, 0);
    assert.equal(r.records.length, 3);
    assert.ok(r.records.every((x) => x.json.type === 'pong'));
    // re-requesting from cursor 1 redelivers records 1..2 (not yet acknowledged)
    r = await h.down(1);
    assert.equal(r.cursorStart, 1);
    assert.equal(r.records.length, 2);
    // cursor 3 acknowledges everything; the next record has seq 3
    const pending = h.down(3);
    await sleep(50);
    await h.send({ type: 'ping' });
    r = await pending;
    assert.equal(r.cursorStart, 3);
    assert.equal(r.records.length, 1);
    // an empty response still ends after pollTimeoutMs
    const t0 = Date.now();
    r = await h.down(4);
    assert.equal(r.records.length, 0);
    assert.ok(Date.now() - t0 >= 250);
    // bad cursor
    const bad = await srv.api('GET', `/v1/radio/http/${h.sessionId}/down?cursor=-1`, { token: anna.token });
    assert.equal(bad.status, 400);
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
  });

  await t.test('a second downstream request ends the first one', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    const first = h.down(0);
    await sleep(30);
    const second = h.down(0);
    const t0 = Date.now();
    const r1 = await first;
    assert.equal(r1.status, 200);
    assert.ok(Date.now() - t0 < 250, 'first response ended early');
    await second;
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
  });

  await t.test('token must belong to the session; unknown sessions are 404', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    let r = await h.down(0, ben.token);
    assert.equal(r.status, 401);
    r = await h.up([{ json: { type: 'ping' } }], ben.token);
    assert.equal(r.status, 401);
    r = await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: ben.token });
    assert.equal(r.status, 401);
    r = await srv.api('GET', `/v1/radio/http/${h.sessionId}/down`);
    assert.equal(r.status, 401);
    r = await srv.api('GET', '/v1/radio/http/doesnotexist/down', { token: anna.token });
    assert.equal(r.status, 404);
    // malformed records
    r = await srv.api('POST', `/v1/radio/http/${h.sessionId}/up`, { token: anna.token, raw: Buffer.from([1, 0, 0, 0, 9, 1]), headers: { 'content-type': 'application/octet-stream' } });
    assert.equal(r.status, 400);
    r = await srv.api('POST', `/v1/radio/http/${h.sessionId}/up`, { token: anna.token, raw: encodeRecord(7, Buffer.from('x')), headers: { 'content-type': 'application/octet-stream' } });
    assert.equal(r.status, 400);
    // > 64 KiB upstream
    r = await srv.api('POST', `/v1/radio/http/${h.sessionId}/up`, { token: anna.token, raw: Buffer.alloc(65 * 1024), headers: { 'content-type': 'application/octet-stream' } });
    assert.equal(r.status, 400);
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
  });

  await t.test('own rate limiter: max 50 requests/s per session -> 429', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    const results = await Promise.all(Array.from({ length: 150 }, () => h.up([])));
    const statuses = results.map((r) => r.status);
    assert.ok(statuses.includes(429), 'some requests are rate limited');
    assert.ok(statuses.filter((s) => s === 200).length <= 100);
    const limited = results.find((r) => r.status === 429);
    assert.equal(limited.body.error, 'rate_limited');
    await sleep(1100);
    assert.equal((await h.up([])).status, 200);
    // a different session has its own budget
    const h2 = new HttpRadioClient(srv, ben.token);
    await h2.open();
    assert.equal((await h2.up([])).status, 200);
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
    await srv.api('DELETE', `/v1/radio/http/${h2.sessionId}`, { token: ben.token });
  });

  await t.test('kicked record is delivered before the session ends', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    // same device opens a WebSocket session -> the HTTPS session is replaced
    const w = await WsClient.open(srv, anna.token);
    const r = await h.down(0);
    assert.deepEqual(r.records.map((x) => x.json), [{ type: 'kicked', reason: 'replaced' }]);
    const after = await h.down();
    assert.equal(after.status, 404);
    assert.equal(after.body.error, 'not_found');
    await w.close();
  });
});

test('HTTPS fallback transport: buffer limits and idle expiry', async (t) => {
  // These tests fill the downstream buffer with thousands of ping/pong records,
  // so the control rate limit (tested in radio-ws.test.js) is lifted here.
  const srv = await startServer({
    manualClock: true,
    config: { radio: { maxControlPerSecond: 1e6, controlBurst: 1e6 } },
  });
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 456 });
  const ben = await createUser(srv, { name: 'Ben', number: 789 });

  await t.test('buffer keeps at most 2000 records', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    const pings = [];
    for (let i = 0; i < 2100; i++) pings.push({ json: { type: 'ping' } });
    assert.equal((await h.up(pings)).status, 200);
    const r = await h.down(0);
    assert.equal(r.cursorStart, 100, 'the oldest 100 records were dropped');
    assert.equal(r.records.length, 2000);
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
  });

  await t.test('buffer keeps records for at most 10 s', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    await h.send({ type: 'ping' }); // seq 0
    srv.clock.advance(11 * 1000);
    await h.send({ type: 'ping' }); // seq 1
    const r = await h.down(0);
    assert.equal(r.cursorStart, 1);
    assert.equal(r.records.length, 1);
    assert.equal(r.records[0].json.t, srv.clock.t);
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
  });

  await t.test('a response ends after 256 KiB', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    await h.send({ type: 'join', group: 222 });
    const w = await WsClient.open(srv, ben.token);
    w.send({ type: 'join', group: 222 });
    await w.next('joined');
    for (let batch = 0; batch < 2; batch++) {
      srv.clock.advance(1000); // stay within the 100 frames/s limit
      for (let i = batch * 100; i < (batch + 1) * 100; i++) w.sendBinary(groupFrame(222, i, 1500 - 40));
      w.send({ type: 'ping' });
      await w.next('pong'); // frames processed before the clock moves on
    }
    await sleep(50);
    const t0 = Date.now();
    const r1 = await h.down();
    assert.ok(Date.now() - t0 < 250, 'ended by size, not by poll timeout');
    const audio1 = r1.records.filter((x) => x.type === 2);
    const bytes = r1.records.reduce((n, x) => n + 5 + (x.buf ? x.buf.length : Buffer.byteLength(JSON.stringify(x.json))), 0);
    assert.ok(bytes >= 256 * 1024 && bytes < 256 * 1024 + 1505, `size ${bytes}`);
    const r2 = await h.down();
    const audio2 = r2.records.filter((x) => x.type === 2);
    assert.equal(audio1.length + audio2.length, 200);
    assert.equal(audio2[audio2.length - 1].buf.readUInt32BE(8), 199);
    await w.close();
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
  });

  await t.test('no downstream call for 60 s ends the session', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    await h.send({ type: 'join', group: 333 });
    assert.equal(srv.backend.radio.isOnline(anna.user.id), true);
    srv.clock.advance(59 * 1000);
    srv.backend.httpTransport.sweep();
    assert.equal(srv.backend.radio.isOnline(anna.user.id), true);
    srv.clock.advance(2 * 1000);
    srv.backend.httpTransport.sweep();
    assert.equal(srv.backend.radio.isOnline(anna.user.id), false);
    assert.equal(srv.backend.radio.groupCount(333), 0);
    assert.equal((await h.down(0)).status, 404);
  });

  await t.test('down calls count as heartbeat for the radio session', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    for (let i = 0; i < 3; i++) {
      srv.clock.advance(50 * 1000);
      await h.down();
      srv.backend.radio.sweep();
      srv.backend.httpTransport.sweep();
    }
    assert.equal(srv.backend.radio.isOnline(anna.user.id), true);
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
  });

  await t.test('revoking the device kicks the HTTPS session', async () => {
    const watch = await addDevice(srv, anna.token, 'watchos');
    const h = new HttpRadioClient(srv, watch.token);
    await h.open();
    const r = await srv.api('DELETE', `/v1/me/devices/${watch.device.id}`, { token: anna.token });
    assert.equal(r.status, 200);
    const d = await h.down(0);
    assert.deepEqual(d.records.map((x) => x.json), [{ type: 'kicked', reason: 'revoked' }]);
    assert.equal((await h.down()).status, 404);
  });
});
