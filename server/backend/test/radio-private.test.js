'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startServer, createUser, addDevice, WsClient, vector, sleep } = require('./helpers');

const hex = (h) => Buffer.from(h, 'hex');

function privateFrame(channel, seq = 0) {
  const b = Buffer.alloc(24 + 20 + 16, 0x55);
  b[0] = 1;
  b[1] = 2;
  b.writeUInt16BE(channel, 2);
  b.writeUInt16BE(0, 4);
  b.writeUInt32BE(seq, 8);
  return b;
}

test('private calls', async (t) => {
  const srv = await startServer({ manualClock: true });
  t.after(() => srv.close());
  // Numbers match the test vectors: sender 456, target 789.
  const anna = await createUser(srv, { name: 'Anna', number: 456 });
  const ben = await createUser(srv, { name: 'Ben', number: 789 });
  const cara = await createUser(srv, { name: 'Cara', number: 457 });
  const benWatch = await addDevice(srv, ben.token, 'wearos');

  const a = await WsClient.open(srv, anna.token);
  const b = await WsClient.open(srv, ben.token);
  const b2 = await WsClient.open(srv, benWatch.token);
  const c = await WsClient.open(srv, cara.token);

  let pairKey;
  await t.test('call_open -> call_ready for both sides with the same key', async () => {
    a.send({ type: 'call_open', number: 789 });
    const ra = await a.next('call_ready');
    assert.equal(ra.number, 789);
    assert.equal(ra.name, 'Ben');
    assert.equal(ra.online, true);
    assert.equal(Buffer.from(ra.key, 'base64').length, 32);
    assert.equal(ra.keyId, 0);
    const rb = await b.next('call_ready');
    assert.deepEqual(rb, { type: 'call_ready', number: 456, name: 'Anna', online: true, key: ra.key, keyId: 0 });
    assert.deepEqual(await b2.next('call_ready'), rb);
    await c.expectNo('call_ready');
    pairKey = ra.key;
  });

  await t.test('server output equals the private_server_to_client vector byte-for-byte', async () => {
    a.sendBinary(hex(vector('private_client_to_server').frameHex));
    assert.equal((await b.nextBinary()).toString('hex'), vector('private_server_to_client').frameHex);
    assert.equal((await b2.nextBinary()).toString('hex'), vector('private_server_to_client').frameHex);
    await a.expectNoBinary();
    await c.expectNoBinary(10);
  });

  await t.test('rx_start/rx_stop for private calls', async () => {
    a.send({ type: 'tx_start', target: { kind: 'private', number: 789 } });
    assert.deepEqual(await a.next('tx_ack'), { type: 'tx_ack', target: { kind: 'private', number: 789 }, listeners: 2 });
    const rx = { type: 'rx_start', kind: 'private', from: { number: 456, name: 'Anna' } };
    assert.deepEqual(await b.next('rx_start'), rx);
    assert.deepEqual(await b2.next('rx_start'), rx);
    a.send({ type: 'tx_stop', target: { kind: 'private', number: 789 } });
    assert.deepEqual(await b.next('rx_stop'), { ...rx, type: 'rx_stop' });
    await b2.next('rx_stop');
    const rows = srv.backend.db.prepare("SELECT * FROM tx_events WHERE kind = 'private' ORDER BY id").all();
    assert.equal(rows.length, 2);
    assert.equal(rows[0].target_number, 789);
    assert.equal(rows[0].target_user_id, ben.user.id);
    assert.equal(rows[0].sender_number, 456);
    assert.equal(rows[0].group_id, null);
  });

  await t.test('the callee may answer only after opening the channel itself', async () => {
    b.sendBinary(privateFrame(456, 1));
    await a.expectNoBinary();
    b.send({ type: 'tx_start', target: { kind: 'private', number: 456 } });
    assert.deepEqual(await b.next('error'), { type: 'error', op: 'tx_start', reason: 'no_call', number: 456 });
    b.send({ type: 'call_open', number: 456 });
    const r = await b.next('call_ready');
    assert.equal(r.key, pairKey, 'same pair key in both directions');
    assert.equal(r.online, true);
    await a.next('call_ready'); // the peer is informed again
    b.sendBinary(privateFrame(456, 2));
    const got = await a.nextBinary();
    assert.equal(got.readUInt16BE(2), 789, 'channel rewritten to the sender number');
    assert.equal(got.readUInt16BE(4), 789);
    await b2.expectNoBinary(); // no echo to own devices
  });

  await t.test('call_open errors', async () => {
    a.send({ type: 'call_open', number: 999 });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'call_open', reason: 'unknown_number', number: 999 });
    a.send({ type: 'call_open', number: 456 });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'call_open', reason: 'self', number: 456 });
    a.send({ type: 'call_open', number: 99 });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'call_open', reason: 'bad_number', number: 99 });
    a.send({ type: 'call_open', number: '789' });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'call_open', reason: 'bad_number' });
    a.send({ type: 'tx_start', target: { kind: 'private', number: 1000 } });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'tx_start', reason: 'bad_number', number: 1000 });
  });

  await t.test('max 8 open calls per session', async () => {
    const extra = [];
    for (let i = 0; i < 8; i++) extra.push(await createUser(srv, { number: 900 + i }));
    // anna already has 789 open: 7 more are allowed
    for (let i = 0; i < 7; i++) {
      a.send({ type: 'call_open', number: 900 + i });
      assert.equal((await a.next('call_ready')).online, false, 'offline callee');
    }
    a.send({ type: 'call_open', number: 907 });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'call_open', reason: 'too_many_calls', number: 907 });
    // re-opening an existing call is fine
    a.send({ type: 'call_open', number: 900 });
    await a.next('call_ready');
    for (let i = 0; i < 7; i++) {
      a.send({ type: 'call_close', number: 900 + i });
      assert.deepEqual(await a.next('call_closed'), { type: 'call_closed', number: 900 + i });
    }
    a.send({ type: 'call_close', number: 900 });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'call_close', reason: 'no_call', number: 900 });
  });

  await t.test('audio to an offline callee is dropped; the callee gets the key when coming online', async () => {
    const dora = await createUser(srv, { name: 'Dora', number: 908 });
    a.send({ type: 'call_open', number: 908 });
    const r = await a.next('call_ready');
    assert.equal(r.online, false);
    a.sendBinary(privateFrame(908, 1)); // dropped, no mailbox
    const d = await WsClient.open(srv, dora.token);
    const rd = await d.next('call_ready');
    assert.deepEqual(rd, { type: 'call_ready', number: 456, name: 'Anna', online: true, key: r.key, keyId: r.keyId });
    const ra = await a.next('call_ready');
    assert.equal(ra.number, 908);
    assert.equal(ra.online, true);
    assert.equal(ra.key, r.key);
    await d.expectNoBinary(50);
    a.sendBinary(privateFrame(908, 2));
    assert.equal((await d.nextBinary()).readUInt32BE(8), 2);
    // callee goes offline again -> caller learns online:false
    await d.close();
    const off = await a.next('call_ready');
    assert.equal(off.number, 908);
    assert.equal(off.online, false);
    a.send({ type: 'call_close', number: 908 });
    await a.next('call_closed');
  });

  await t.test('a new pair key (keyId+1) after both sides were offline', async () => {
    const before = await (async () => {
      a.send({ type: 'call_open', number: 789 });
      return a.next('call_ready');
    })();
    assert.equal(before.key, pairKey);
    for (const x of [b, b2]) await x.next('call_ready');
    await Promise.all([a.close(), b.close(), b2.close()]);
    await sleep(20);
    assert.equal(srv.backend.radio.getStats().pairKeys, 0, 'pair key deleted');
    const a2 = await WsClient.open(srv, anna.token);
    a2.send({ type: 'call_open', number: 789 });
    const r = await a2.next('call_ready');
    assert.equal(r.online, false);
    assert.equal(r.keyId, 1);
    assert.notEqual(r.key, pairKey);
    await a2.close();
  });

  await t.test('idle pair keys are deleted after 60 minutes', async () => {
    const a3 = await WsClient.open(srv, anna.token);
    const c3 = c;
    a3.send({ type: 'call_open', number: 457 });
    const r = await a3.next('call_ready');
    await c3.next('call_ready');
    assert.equal(srv.backend.radio.getStats().pairKeys, 1);
    // keep sessions alive across the sweep: activity within the heartbeat timeout
    for (let i = 0; i < 61; i++) {
      srv.clock.advance(60 * 1000);
      a3.send({ type: 'ping' });
      c3.send({ type: 'ping' });
      await a3.next('pong');
      await c3.next('pong');
      srv.backend.radio.sweep();
    }
    assert.equal(srv.backend.radio.getStats().pairKeys, 0);
    a3.send({ type: 'call_open', number: 457 });
    const r2 = await a3.next('call_ready');
    assert.equal(r2.keyId, r.keyId + 1);
    await Promise.all([a3.close(), c3.close()]);
  });
});
