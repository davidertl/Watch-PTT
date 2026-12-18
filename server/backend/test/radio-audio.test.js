'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startServer, createUser, addDevice, WsClient, vector, sleep } = require('./helpers');

const hex = (h) => Buffer.from(h, 'hex');

/** Frame of the given kind/channel with a distinguishing seq (valid length). */
function frame(kind, channel, seq = 0, payloadLen = 30) {
  const b = Buffer.alloc(24 + payloadLen + 16, 0xaa);
  b[0] = 1;
  b[1] = kind;
  b.writeUInt16BE(channel, 2);
  b.writeUInt16BE(0, 4);
  b[6] = 0;
  b[7] = 0;
  b.writeUInt32BE(seq, 8);
  return b;
}

async function joinAll(clients, group) {
  for (const c of clients) {
    c.send({ type: 'join', group });
    await c.next('joined');
  }
  await sleep(30);
  for (const c of clients) c.json.drain();
}

test('group audio forwarding', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  // Numbers match the test vectors: sender 456, group 123.
  const anna = await createUser(srv, { name: 'Anna', number: 456 });
  const ben = await createUser(srv, { name: 'Ben', number: 789 });
  const cara = await createUser(srv, { name: 'Cara', number: 500 });
  const annaWatch = await addDevice(srv, anna.token, 'watchos');

  const a = await WsClient.open(srv, anna.token);
  const a2 = await WsClient.open(srv, annaWatch.token);
  const b = await WsClient.open(srv, ben.token);
  const c = await WsClient.open(srv, cara.token);
  await joinAll([a, a2, b, c], 123);

  await t.test('server output equals the group_server_to_client vector byte-for-byte', async () => {
    a.sendBinary(hex(vector('group_client_to_server').frameHex));
    const gotB = await b.nextBinary();
    const gotC = await c.nextBinary();
    assert.equal(gotB.toString('hex'), vector('group_server_to_client').frameHex);
    assert.equal(gotC.toString('hex'), vector('group_server_to_client').frameHex);
    // no echo to the sender and to other sessions of the same user
    await a.expectNoBinary();
    await a2.expectNoBinary();
  });

  await t.test('a client-supplied sender number is overwritten', async () => {
    const f = hex(vector('group_client_to_server').frameHex);
    f.writeUInt16BE(999, 4);
    a.sendBinary(f);
    assert.equal((await b.nextBinary()).toString('hex'), vector('group_server_to_client').frameHex);
    await c.nextBinary();
  });

  await t.test('rx_start / tx_ack / rx_stop / listeners', async () => {
    a.send({ type: 'tx_start', target: { kind: 'group', group: 123 } });
    assert.deepEqual(await a.next('tx_ack'), { type: 'tx_ack', target: { kind: 'group', group: 123 }, listeners: 2 });
    const rx = { type: 'rx_start', kind: 'group', group: 123, from: { number: 456, name: 'Anna' } };
    assert.deepEqual(await b.next('rx_start'), rx);
    assert.deepEqual(await c.next('rx_start'), rx);
    await a2.expectNo('rx_start');
    await a.expectNo('rx_start', 10);

    // duplicate tx_start: ack again without a second rx_start
    a.send({ type: 'tx_start', target: { kind: 'group', group: 123 } });
    await a.next('tx_ack');
    await b.expectNo('rx_start');

    a.send({ type: 'tx_stop', target: { kind: 'group', group: 123 } });
    assert.deepEqual(await b.next('rx_stop'), { ...rx, type: 'rx_stop' });
    assert.deepEqual(await c.next('rx_stop'), { ...rx, type: 'rx_stop' });
    assert.deepEqual(await b.next('listeners'), { type: 'listeners', group: 123, count: 4 });
    await a2.expectNo('rx_stop');

    // tx_stop without open tx: no event
    a.send({ type: 'tx_stop', target: { kind: 'group', group: 123 } });
    await b.expectNo('rx_stop');

    const rows = srv.backend.db.prepare("SELECT * FROM tx_events WHERE kind = 'group' ORDER BY id").all();
    assert.equal(rows.length, 2);
    assert.deepEqual(
      rows.map((r) => [r.group_id, r.sender_user_id, r.sender_number, r.action]),
      [
        [123, anna.user.id, 456, 'start'],
        [123, anna.user.id, 456, 'stop'],
      ]
    );
    for (const x of [a, a2, b, c]) x.json.drain();
  });

  await t.test('tx_start errors', async () => {
    a.send({ type: 'tx_start', target: { kind: 'group', group: 124 } });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'tx_start', reason: 'not_joined', group: 124 });
    a.send({ type: 'tx_start', target: { kind: 'group', group: 5 } });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'tx_start', reason: 'bad_group', group: 5 });
    a.send({ type: 'tx_start', target: { kind: 'radio' } });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'tx_start', reason: 'bad_message' });
    a.send({ type: 'tx_start' });
    assert.deepEqual(await a.next('error'), { type: 'error', op: 'tx_start', reason: 'bad_message' });
  });

  await t.test('muted sessions receive neither audio nor rx events', async () => {
    c.send({ type: 'mute', group: 123 });
    await c.next('muted');
    a.send({ type: 'tx_start', target: { kind: 'group', group: 123 } });
    assert.equal((await a.next('tx_ack')).listeners, 1);
    a.sendBinary(frame(1, 123, 1));
    await b.nextBinary();
    await b.next('rx_start');
    await c.expectNoBinary();
    await c.expectNo('rx_start', 10);
    a.send({ type: 'tx_stop', target: { kind: 'group', group: 123 } });
    await b.next('rx_stop');
    await c.expectNo('rx_stop');
    c.send({ type: 'unmute', group: 123 });
    await c.next('muted');
    a.sendBinary(frame(1, 123, 2));
    await c.nextBinary();
    await b.nextBinary();
    for (const x of [a, a2, b, c]) x.json.drain();
  });

  await t.test('frames for groups the sender has not joined are dropped', async () => {
    a.sendBinary(frame(1, 200, 3));
    await b.expectNoBinary();
    await c.expectNoBinary(10);
  });

  await t.test('invalid frames are dropped without closing the session', async () => {
    const bad = [
      Buffer.alloc(40, 1), // too short
      Buffer.alloc(1501, 1), // too long
      (() => {
        const f = frame(1, 123);
        f[0] = 2; // wrong version
        return f;
      })(),
      (() => {
        const f = frame(1, 123);
        f[1] = 3; // unknown kind
        return f;
      })(),
    ];
    for (const f of bad) {
      f[1] = f[1] || 1;
      a.sendBinary(f);
    }
    await b.expectNoBinary();
    // minimum and maximum lengths are accepted
    a.sendBinary(frame(1, 123, 10, 1)); // 41 bytes
    assert.equal((await b.nextBinary()).length, 41);
    await c.nextBinary();
    a.sendBinary(frame(1, 123, 11, 1500 - 40)); // 1500 bytes
    assert.equal((await b.nextBinary()).length, 1500);
    await c.nextBinary();
    a.send({ type: 'ping' });
    await a.next('pong');
  });

  await t.test('a leaving sender with an open tx produces rx_stop', async () => {
    a.send({ type: 'tx_start', target: { kind: 'group', group: 123 } });
    await a.next('tx_ack');
    await b.next('rx_start');
    a.send({ type: 'leave', group: 123 });
    await a.next('left');
    assert.equal((await b.next('rx_stop')).from.number, 456);
    await c.next('rx_stop');
    a.send({ type: 'join', group: 123 });
    await a.next('joined');
    for (const x of [a, a2, b, c]) x.json.drain();
  });

  await t.test('rx_stop for every open tx when the sender disconnects', async () => {
    const before = srv.backend.db.prepare("SELECT COUNT(*) c FROM tx_events WHERE action = 'stop'").get().c;
    a.send({ type: 'tx_start', target: { kind: 'group', group: 123 } });
    await a.next('tx_ack');
    await b.next('rx_start');
    a.terminate();
    assert.deepEqual(await b.next('rx_stop'), { type: 'rx_stop', kind: 'group', group: 123, from: { number: 456, name: 'Anna' } });
    await c.next('rx_stop');
    const after = srv.backend.db.prepare("SELECT COUNT(*) c FROM tx_events WHERE action = 'stop'").get().c;
    assert.equal(after, before + 1);
  });

  await t.test('several speakers at the same time are forwarded (no floor control)', async () => {
    b.send({ type: 'tx_start', target: { kind: 'group', group: 123 } });
    c.send({ type: 'tx_start', target: { kind: 'group', group: 123 } });
    await b.next('tx_ack');
    await c.next('tx_ack');
    b.sendBinary(frame(1, 123, 21));
    c.sendBinary(frame(1, 123, 22));
    const atWatch = [await a2.nextBinary(), await a2.nextBinary()];
    const senders = atWatch.map((f) => f.readUInt16BE(4)).sort();
    assert.deepEqual(senders, [500, 789]);
    assert.equal((await b.nextBinary()).readUInt16BE(4), 500);
    assert.equal((await c.nextBinary()).readUInt16BE(4), 789);
  });
});

test('frame rate limit: max 100 frames per second per session', async (t) => {
  const srv = await startServer({ manualClock: true });
  t.after(() => srv.close());
  const anna = await createUser(srv, { number: 601 });
  const ben = await createUser(srv, { number: 602 });
  const a = await WsClient.open(srv, anna.token);
  const b = await WsClient.open(srv, ben.token);
  await joinAll([a, b], 300);
  for (let i = 0; i < 130; i++) a.sendBinary(frame(1, 300, i));
  a.send({ type: 'ping' });
  await a.next('pong');
  await sleep(100);
  const got = b.bin.drain();
  assert.equal(got.length, 100);
  assert.deepEqual(
    got.map((f) => f.readUInt32BE(8)),
    Array.from({ length: 100 }, (_, i) => i)
  );
  assert.ok(srv.backend.radio.getStats().framesRateLimited >= 30);
  srv.clock.advance(1000);
  a.sendBinary(frame(1, 300, 500));
  assert.equal((await b.nextBinary()).readUInt32BE(8), 500);
});
