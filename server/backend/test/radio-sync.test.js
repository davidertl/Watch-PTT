'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startServer, createUser, addDevice, WsClient, sleep } = require('./helpers');

/** Valid frame of the given kind/channel (content irrelevant for the relay). */
function frame(kind, channel, seq = 0) {
  const b = Buffer.alloc(24 + 20 + 16, 0x5a);
  b[0] = 1;
  b[1] = kind;
  b.writeUInt16BE(channel, 2);
  b.writeUInt16BE(0, 4);
  b.writeUInt32BE(seq, 8);
  return b;
}

async function join(c, group) {
  c.send({ type: 'join', group });
  return c.next('joined', 2000, (m) => m.group === group);
}

test('receive state is reconciled (radio without VOX: playback is driven by rx_start/rx_stop)', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 470 });
  const ben = await createUser(srv, { name: 'Ben', number: 471 });
  const a = await WsClient.open(srv, anna.token);
  const b = await WsClient.open(srv, ben.token);
  const from = { number: 470, name: 'Anna' };

  await t.test('joining during a transmission -> rx_start, then audio', async () => {
    await join(a, 190);
    a.send({ type: 'tx_start', target: { kind: 'group', group: 190 } });
    await a.next('tx_ack');
    await join(b, 190);
    assert.deepEqual(await b.next('rx_start'), { type: 'rx_start', kind: 'group', group: 190, from });
    a.sendBinary(frame(1, 190, 1));
    await b.nextBinary();
  });

  await t.test('mute -> rx_stop for the open transmission; unmute -> rx_start', async () => {
    b.send({ type: 'mute', group: 190 });
    assert.deepEqual(await b.next('rx_stop'), { type: 'rx_stop', kind: 'group', group: 190, from });
    await b.next('muted');
    b.send({ type: 'mute', group: 190 }); // already muted: nothing new
    await b.next('muted');
    await b.expectNo('rx_stop');
    b.send({ type: 'unmute', group: 190 });
    await b.next('muted');
    assert.deepEqual(await b.next('rx_start'), { type: 'rx_start', kind: 'group', group: 190, from });
  });

  await t.test('leave -> rx_stop before left', async () => {
    b.send({ type: 'leave', group: 190 });
    const stop = await b.next('rx_stop');
    assert.equal(stop.group, 190);
    await b.next('left');
    a.send({ type: 'tx_stop', target: { kind: 'group', group: 190 } });
    await b.expectNo('rx_stop');
  });

  await t.test('own transmissions are not announced to other devices of the sender', async () => {
    const annaWatch = await addDevice(srv, anna.token, 'watchos');
    a.send({ type: 'tx_start', target: { kind: 'group', group: 190 } });
    await a.next('tx_ack');
    const aw = await WsClient.open(srv, annaWatch.token);
    await join(aw, 190);
    await aw.expectNo('rx_start');
    a.send({ type: 'tx_stop', target: { kind: 'group', group: 190 } });
    await aw.close();
  });

  await t.test('a callee coming online during a private transmission gets rx_start', async () => {
    await b.close();
    a.send({ type: 'call_open', number: 471 });
    assert.equal((await a.next('call_ready')).online, false);
    a.send({ type: 'tx_start', target: { kind: 'private', number: 471 } });
    await a.next('tx_ack');
    const b2 = await WsClient.open(srv, ben.token);
    await b2.next('call_ready');
    assert.deepEqual(await b2.next('rx_start'), { type: 'rx_start', kind: 'private', from });
    a.send({ type: 'tx_stop', target: { kind: 'private', number: 471 } });
    await b2.next('rx_stop');
    await b2.close();
  });
});

test('call number / name changes reach call peers', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 480 });
  const ben = await createUser(srv, { name: 'Ben', number: 481 });
  const cara = await createUser(srv, { name: 'Cara', number: 482 });
  const a = await WsClient.open(srv, anna.token);
  const b = await WsClient.open(srv, ben.token);
  const c = await WsClient.open(srv, cara.token);

  await t.test('peer that opened the call: call_closed(old) + call_ready(new, same key); routing follows', async () => {
    a.send({ type: 'call_open', number: 481 });
    const ready = await a.next('call_ready');
    await b.next('call_ready');
    const r = await srv.api('PATCH', '/v1/me', { token: ben.token, body: { callNumber: 491 } });
    assert.equal(r.status, 200);
    assert.deepEqual(await a.next('call_closed'), { type: 'call_closed', number: 481 });
    assert.deepEqual(await a.next('call_ready'), { type: 'call_ready', number: 491, name: 'Ben', online: true, key: ready.key, keyId: ready.keyId });
    // Anna's call now addresses 491; the old number is no longer routed
    a.sendBinary(frame(2, 491, 1));
    const got = await b.nextBinary();
    assert.equal(got.readUInt16BE(2), 480);
    a.sendBinary(frame(2, 481, 2));
    await b.expectNoBinary();
    // Ben's frames to Anna carry the new number
    b.send({ type: 'call_open', number: 480 });
    await b.next('call_ready');
    await a.next('call_ready');
    b.sendBinary(frame(2, 480, 3));
    const fromBen = await a.nextBinary();
    assert.equal(fromBen.readUInt16BE(2), 491);
    assert.equal(fromBen.readUInt16BE(4), 491);
    // the freed number can be taken without cross-talk
    const dora = await createUser(srv, { name: 'Dora', number: 481 });
    const d = await WsClient.open(srv, dora.token);
    a.sendBinary(frame(2, 481, 4));
    await d.expectNoBinary();
    await d.close();
  });

  await t.test('peer the user had called (unsolicited call_ready) learns the new number too', async () => {
    c.send({ type: 'call_open', number: 491 }); // Cara -> Ben
    const ready = await c.next('call_ready');
    await b.next('call_ready');
    b.send({ type: 'call_open', number: 482 }); // Ben -> Cara
    await b.next('call_ready');
    await c.next('call_ready');
    c.send({ type: 'call_close', number: 491 }); // Cara closes her side; she still knows Ben from Ben's call
    await c.next('call_closed');
    a.json.drain();
    await srv.api('PATCH', '/v1/me', { token: ben.token, body: { callNumber: 492 } });
    assert.deepEqual(await c.next('call_closed'), { type: 'call_closed', number: 491 });
    const cr = await c.next('call_ready');
    assert.equal(cr.number, 492);
    assert.equal(cr.key, ready.key);
    b.sendBinary(frame(2, 482, 5));
    assert.equal((await c.nextBinary()).readUInt16BE(2), 492);
  });

  await t.test('name-only change: call_ready with the new name, no call_closed', async () => {
    for (const x of [a, b, c]) x.json.drain();
    await srv.api('PATCH', '/v1/me', { token: ben.token, body: { displayName: 'Benjamin' } });
    const cr = await a.next('call_ready');
    assert.equal(cr.number, 492);
    assert.equal(cr.name, 'Benjamin');
    await a.expectNo('call_closed');
  });

  await t.test('a transmission in progress is re-announced under the new identity', async () => {
    await join(b, 195);
    await join(c, 195);
    b.send({ type: 'tx_start', target: { kind: 'group', group: 195 } });
    await b.next('tx_ack');
    await c.next('rx_start');
    await srv.admin('POST', `/admin/users/${ben.user.id}/number`, { callNumber: 493 });
    assert.deepEqual(await c.next('rx_stop'), { type: 'rx_stop', kind: 'group', group: 195, from: { number: 492, name: 'Benjamin' } });
    assert.deepEqual(await c.next('rx_start'), { type: 'rx_start', kind: 'group', group: 195, from: { number: 493, name: 'Benjamin' } });
    b.sendBinary(frame(1, 195, 6));
    assert.equal((await c.nextBinary()).readUInt16BE(4), 493);
    b.send({ type: 'tx_stop', target: { kind: 'group', group: 195 } });
    assert.equal((await c.next('rx_stop')).from.number, 493);
  });
});

test('pair keys: regenerated keys reach every session; keyId memory is pruned', async (t) => {
  const srv = await startServer({ manualClock: true });
  t.after(() => srv.close());
  const anna = await createUser(srv, { name: 'Anna', number: 485 });
  const annaWatch = await addDevice(srv, anna.token, 'watchos');
  const ben = await createUser(srv, { name: 'Ben', number: 486 });
  const a1 = await WsClient.open(srv, anna.token);
  const a2 = await WsClient.open(srv, annaWatch.token);
  const b = await WsClient.open(srv, ben.token);
  const radio = srv.backend.radio;

  async function keepAliveMinutes(n) {
    for (let i = 0; i < n; i++) {
      srv.clock.advance(60 * 1000);
      for (const c of [a1, a2, b]) c.send({ type: 'ping' });
      for (const c of [a1, a2, b]) await c.next('pong');
      radio.sweep();
    }
  }

  await t.test('after idle deletion, the new key goes to all sessions that know the call', async () => {
    a1.send({ type: 'call_open', number: 486 });
    const k0 = await a1.next('call_ready');
    a2.send({ type: 'call_open', number: 486 });
    assert.equal((await a2.next('call_ready')).keyId, k0.keyId);
    await sleep(20);
    for (const c of [a1, a2, b]) c.json.drain();
    await keepAliveMinutes(61);
    assert.equal(radio.getStats().pairKeys, 0);
    a1.send({ type: 'call_open', number: 486 });
    const k1 = await a1.next('call_ready');
    assert.equal(k1.keyId, k0.keyId + 1);
    const at2 = await a2.next('call_ready');
    assert.equal(at2.keyId, k1.keyId, 'the other session of the opener gets the new key');
    assert.equal(at2.key, k1.key);
    assert.equal(at2.number, 486);
    const atB = await b.next('call_ready');
    assert.equal(atB.key, k1.key);
    assert.equal(atB.number, 485);
  });

  await t.test('the keyId of a deleted pair key is forgotten after 24 h', async () => {
    await keepAliveMinutes(61); // idle again -> key deleted, keyId remembered
    const last = radio._internals.lastPairKeyId;
    assert.equal(last.size, 1);
    srv.clock.advance(24 * 3600 * 1000 + 1);
    for (const c of [a1, a2, b]) c.send({ type: 'ping' });
    for (const c of [a1, a2, b]) await c.next('pong');
    radio.sweep();
    assert.equal(last.size, 0);
  });

  await t.test('deleting a user drops every pair key entry of that user', async () => {
    const cara = await createUser(srv, { name: 'Cara', number: 487 });
    const c = await WsClient.open(srv, cara.token);
    c.send({ type: 'call_open', number: 486 });
    await c.next('call_ready');
    assert.ok(radio.getStats().pairKeys >= 1);
    await c.close();
    // Ben is online, so the Cara-Ben key would stay until idle; deletion removes it
    const r = await srv.api('DELETE', '/v1/me', { token: cara.token });
    assert.equal(r.status, 200);
    const involves = (pk) => pk.includes(cara.user.id);
    assert.equal([...radio._internals.pairKeys.keys()].some(involves), false);
    assert.equal([...radio._internals.lastPairKeyId.keys()].some(involves), false);
  });
});
