'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { startServer, createUser, addDevice, adminInvite, WsClient, HttpRadioClient, sleep } = require('./helpers');
const { createApp } = require('../src/app');

const DAY = 24 * 3600 * 1000;

async function waitUntil(pred, timeoutMs = 2000, label = 'condition') {
  const end = Date.now() + timeoutMs;
  while (Date.now() < end) {
    if (pred()) return;
    await sleep(10);
  }
  throw new Error('timeout waiting for ' + label);
}

function enroll(srv, enrollCode, platform = 'watchos') {
  return srv.api('POST', '/v1/devices/enroll', { body: { enrollCode, device: { platform } } });
}

async function startPairing(srv, headers = {}) {
  const r = await srv.api('POST', '/v1/pairing/start', { body: { device: { platform: 'wearos', name: 'Watch' } }, headers });
  assert.equal(r.status, 200, r.text);
  return r.body.data;
}

function poll(srv, pairingId, headers = {}) {
  return srv.api('POST', '/v1/pairing/poll', { body: { pairingId }, headers });
}

test('revoking devices withdraws their enroll codes and pairing approvals', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());

  await t.test('revoke-devices (admin): enroll code and approved pairing of the old phone are void', async () => {
    const u = await createUser(srv, { number: 840 });
    const code = (await srv.api('POST', '/v1/devices/enroll-code', { token: u.token })).body.data.enrollCode;
    const p = await startPairing(srv);
    assert.equal((await srv.api('POST', '/v1/pairing/confirm', { token: u.token, body: { code: p.code } })).status, 200);
    const rv = await srv.admin('POST', `/admin/users/${u.user.id}/revoke-devices`);
    assert.equal(rv.status, 200);
    const e = await enroll(srv, code);
    assert.equal(e.status, 404);
    assert.equal(e.body.error, 'invalid_code');
    const r = await poll(srv, p.pairingId);
    assert.deepEqual(r.body.data, { status: 'expired' });
  });

  await t.test('DELETE /v1/me/devices/:id voids the codes of that device only', async () => {
    const u = await createUser(srv, { number: 841 });
    const watch = await addDevice(srv, u.token, 'watchos', 'Watch');
    const phoneCode = (await srv.api('POST', '/v1/devices/enroll-code', { token: u.token })).body.data.enrollCode;
    const watchCode = (await srv.api('POST', '/v1/devices/enroll-code', { token: watch.token })).body.data.enrollCode;
    const p = await startPairing(srv);
    await srv.api('POST', '/v1/pairing/confirm', { token: u.token, body: { code: p.code } });
    // the watch revokes the (lost) phone
    assert.equal((await srv.api('DELETE', `/v1/me/devices/${u.device.id}`, { token: watch.token })).status, 200);
    assert.equal((await enroll(srv, phoneCode)).status, 404);
    assert.deepEqual((await poll(srv, p.pairingId)).body.data, { status: 'expired' });
    // a code issued by a device that is still valid keeps working
    const ok = await enroll(srv, watchCode, 'wearos');
    assert.equal(ok.status, 200);
    assert.equal(ok.body.data.user.id, u.user.id);
  });

  await t.test('defense in depth: the issuing device must still exist at enroll/poll time', async () => {
    const u = await createUser(srv, { number: 842 });
    const code = (await srv.api('POST', '/v1/devices/enroll-code', { token: u.token })).body.data.enrollCode;
    const p = await startPairing(srv);
    await srv.api('POST', '/v1/pairing/confirm', { token: u.token, body: { code: p.code } });
    // e.g. removed by the 30-day inactivity cleanup, bypassing the revoke paths
    srv.backend.db.prepare('DELETE FROM devices WHERE id = ?').run(u.device.id);
    assert.equal((await enroll(srv, code)).status, 404);
    assert.deepEqual((await poll(srv, p.pairingId)).body.data, { status: 'expired' });
  });
});

test('bans and demotions cannot be evaded with invites', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const redeem = (code, callNumber) =>
    srv.api('POST', '/v1/auth/redeem', {
      body: { code, displayName: 'Neu', callNumber, policyVersion: '1.0', device: { platform: 'android' } },
    });

  await t.test('a ban revokes the unused invites of the banned user', async () => {
    const mod = await createUser(srv, { role: 'moderator', number: 850 });
    const inv = (await srv.api('POST', '/v1/invites', { token: mod.token, body: { role: 'user', expiresInHours: 168 } })).body.data.invite;
    const used = (await srv.api('POST', '/v1/invites', { token: mod.token, body: { role: 'user' } })).body.data.invite;
    assert.equal((await redeem(used.code, 851)).status, 200);
    const ban = await srv.admin('POST', '/admin/ban', { userId: mod.user.id });
    assert.equal(ban.body.data.invitesRevoked, 1, 'only the unused invite');
    const list = (await srv.admin('GET', '/admin/invites')).body.data.invites;
    assert.equal(list.find((i) => i.id === inv.id).status, 'revoked');
    assert.equal(list.find((i) => i.id === used.id).status, 'used');
    const r = await redeem(inv.code, 852);
    assert.equal(r.status, 404);
    assert.equal(r.body.error, 'invalid_code');
    const check = await srv.api('POST', '/v1/auth/check-number', { body: { code: inv.code, callNumber: 852 } });
    assert.equal(check.status, 404);
  });

  await t.test('redeem rejects invites of a banned creator (also without the revoke path)', async () => {
    const mod = await createUser(srv, { role: 'moderator', number: 853 });
    const inv = (await srv.api('POST', '/v1/invites', { token: mod.token, body: { role: 'user' } })).body.data.invite;
    srv.backend.db.prepare('INSERT INTO banned_users (user_id, banned_at_ms) VALUES (?, ?)').run(mod.user.id, Date.now());
    assert.equal((await redeem(inv.code, 854)).status, 404);
    srv.backend.db.prepare('DELETE FROM banned_users WHERE user_id = ?').run(mod.user.id);
    assert.equal((await redeem(inv.code, 854)).status, 200, 'valid again after the ban is lifted');
  });

  await t.test('demotion revokes the invites the new role may not create (rank rule)', async () => {
    const adm = await createUser(srv, { role: 'admin', number: 855 });
    const modInv = (await srv.api('POST', '/v1/invites', { token: adm.token, body: { role: 'moderator' } })).body.data.invite;
    const userInv = (await srv.api('POST', '/v1/invites', { token: adm.token, body: { role: 'user' } })).body.data.invite;
    let r = await srv.admin('POST', `/admin/users/${adm.user.id}/role`, { role: 'moderator' });
    assert.equal(r.body.data.invitesRevoked, 1);
    assert.equal((await redeem(modInv.code, 856)).status, 404, 'moderator code of a demoted admin');
    r = await srv.admin('POST', `/admin/users/${adm.user.id}/role`, { role: 'user' });
    assert.equal(r.body.data.invitesRevoked, 1);
    assert.equal((await redeem(userInv.code, 856)).status, 404, 'user code of a demoted moderator');
  });

  await t.test('rank rule is checked at redeem time against the current role of the creator', async () => {
    const mod = await createUser(srv, { role: 'moderator', number: 857 });
    const inv = (await srv.api('POST', '/v1/invites', { token: mod.token, body: { role: 'user' } })).body.data.invite;
    srv.backend.users.setRole(mod.user.id, 'user'); // role change without the admin endpoint
    assert.equal((await redeem(inv.code, 858)).status, 404);
  });

  await t.test('admin CLI invites (no creator) are unaffected', async () => {
    const inv = await adminInvite(srv, 'user');
    assert.equal((await redeem(inv.code, 859)).status, 200);
  });
});

test('control message rate limit (WebSocket and HTTPS fallback)', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const ben = await createUser(srv, { name: 'Ben', number: 861 });
  const db = srv.backend.db;
  // the limiter state belongs to the device (kept across reconnects): one fresh user per subtest
  let n = 862;
  let anna;
  t.beforeEach(async () => {
    anna = await createUser(srv, { name: 'Anna', number: n++ });
  });
  const txRows = () => db.prepare('SELECT COUNT(*) c FROM tx_events WHERE sender_user_id = ?').get(anna.user.id).c;

  await t.test('a tx_start/tx_stop flood is capped: few TX events, few rx events at the peer', async () => {
    const a = await WsClient.open(srv, anna.token);
    const b = await WsClient.open(srv, ben.token);
    for (const c of [a, b]) {
      c.send({ type: 'join', group: 160 });
      await c.next('joined');
    }
    await sleep(30);
    b.json.drain();
    const before = txRows();
    // 160 messages: far above the limit, but below the close threshold (200 drops / 10 s)
    for (let i = 0; i < 80; i++) {
      a.send({ type: 'tx_start', target: { kind: 'group', group: 160 } });
      a.send({ type: 'tx_stop', target: { kind: 'group', group: 160 } });
    }
    await sleep(300);
    const rows = txRows() - before;
    const rxStarts = b.json.drain().filter((m) => m.type === 'rx_start').length;
    assert.ok(rows <= 2 * 20, `tx_events limited (got ${rows})`);
    assert.ok(rxStarts <= 20, `rx_start fan-out limited (got ${rxStarts})`);
    assert.ok(rxStarts >= 5, 'legitimate transmissions still pass');
    assert.equal(srv.backend.radio._internals.sessions.size, 2, 'below the close threshold');
    await Promise.all([a.close(), b.close()]);
  });

  await t.test('a tx_stop that ends an open transmission is never dropped', async () => {
    const a = await WsClient.open(srv, anna.token);
    const b = await WsClient.open(srv, ben.token);
    for (const c of [a, b]) {
      c.send({ type: 'join', group: 161 });
      await c.next('joined');
    }
    a.send({ type: 'tx_start', target: { kind: 'group', group: 161 } });
    await a.next('tx_ack');
    await b.next('rx_start');
    for (let i = 0; i < 80; i++) a.send({ type: 'ping' }); // empties the bucket
    a.send({ type: 'tx_stop', target: { kind: 'group', group: 161 } });
    const stop = await b.next('rx_stop');
    assert.equal(stop.group, 161);
    await Promise.all([a.close(), b.close()]);
  });

  await t.test('unparsable control text counts as well', async () => {
    const a = await WsClient.open(srv, anna.token);
    for (let i = 0; i < 100; i++) a.sendRaw('{not json');
    await sleep(200);
    const errors = a.json.drain().filter((m) => m.type === 'error' && m.reason === 'bad_message').length;
    assert.ok(errors < 60, `bad_message answers limited (got ${errors})`);
    assert.ok(errors >= 40, 'the burst is answered');
    await a.close();
  });

  await t.test('persistent overrun closes the session with 4400', async () => {
    const a = await WsClient.open(srv, anna.token);
    for (let i = 0; i < 400; i++) a.send({ type: 'ping' });
    const closed = await a.waitClose();
    assert.equal(closed.code, 4400);
    assert.equal(closed.reason, 'rate_limited');
    assert.equal(srv.backend.radio.isOnline(anna.user.id), false);
  });

  await t.test('a quick reconnect of the same device does not get fresh buckets', async () => {
    const a = await WsClient.open(srv, anna.token);
    for (let i = 0; i < 60; i++) a.send({ type: 'ping' });
    await sleep(100);
    assert.ok(a.json.drain().filter((m) => m.type === 'pong').length < 50);
    await a.close();
    const a2 = await WsClient.open(srv, anna.token);
    for (let i = 0; i < 30; i++) a2.send({ type: 'ping' });
    await sleep(100);
    const pongs = a2.json.drain().filter((m) => m.type === 'pong').length;
    assert.ok(pongs < 15, `bucket carried over (got ${pongs} pongs)`);
    await a2.close();
  });

  await t.test('the HTTPS fallback uses the same per-session limit', async () => {
    const h = new HttpRadioClient(srv, anna.token);
    await h.open();
    const pings = Array.from({ length: 100 }, () => ({ json: { type: 'ping' } }));
    assert.equal((await h.up(pings)).status, 200);
    const r = await h.down(0);
    const pongs = r.records.filter((x) => x.json && x.json.type === 'pong').length;
    assert.ok(pongs >= 40 && pongs < 60, `pongs limited to about the burst (got ${pongs})`);
    await srv.api('DELETE', `/v1/radio/http/${h.sessionId}`, { token: anna.token });
  });
});

test('global rate limiter cannot be bypassed via exempt paths', async (t) => {
  const srv = await startServer({ config: { rateLimit: { globalMax: 6, pairingPollMax: 4 } } });
  t.after(() => srv.close());
  const anna = await createUser(srv, { number: 870 });
  const ip = { 'x-forwarded-for': '198.51.100.70' };

  // prepared before the IP's budget is used up
  const h = new HttpRadioClient(srv, anna.token);
  const opened = await srv.api('POST', '/v1/radio/http/session', { token: anna.token, body: { client: { platform: 'watchos', app: '1', protocol: 1 } }, headers: ip });
  assert.equal(opened.status, 200);
  h.sessionId = opened.body.data.sessionId;
  const p = await startPairing(srv, ip);
  let used = 2;
  while (used < 6) {
    assert.equal((await srv.api('GET', '/health', { headers: ip })).status, 200);
    used++;
  }
  assert.equal((await srv.api('GET', '/health', { headers: ip })).status, 429, 'budget used up');

  await t.test('unknown HTTPS fallback session ids are counted globally', async () => {
    for (let i = 0; i < 3; i++) {
      const r = await srv.api('GET', `/v1/radio/http/random${i}/down`, { token: anna.token, headers: ip });
      assert.equal(r.status, 429);
    }
  });

  await t.test('case variants of the session-create path are counted globally', async () => {
    const r = await srv.api('POST', '/v1/radio/http/SESSION', { token: 'wpt_' + 'A'.repeat(43), body: { client: {} }, headers: ip });
    assert.equal(r.status, 429);
  });

  await t.test('a known session with the wrong token is counted globally', async () => {
    const r = await srv.api('POST', `/v1/radio/http/${h.sessionId}/up`, { token: 'wpt_' + 'B'.repeat(43), raw: Buffer.alloc(0), headers: { ...ip, 'content-type': 'application/octet-stream' } });
    assert.equal(r.status, 429);
  });

  await t.test('the authenticated session keeps working (own limiter)', async () => {
    const r = await srv.api('POST', `/v1/radio/http/${h.sessionId}/up`, { token: anna.token, raw: Buffer.alloc(0), headers: { ...ip, 'content-type': 'application/octet-stream' } });
    assert.equal(r.status, 200);
  });

  await t.test('pairing poll: known pairing has its own limiter, unknown ids are counted globally', async () => {
    const statuses = [];
    for (let i = 0; i < 5; i++) statuses.push((await poll(srv, p.pairingId, ip)).status);
    assert.deepEqual(statuses, [200, 200, 200, 200, 429], 'per pairing: pairingPollMax per window');
    assert.equal((await poll(srv, 'A'.repeat(43), ip)).status, 429, 'unknown pairing id');
    const bad = await srv.api('POST', '/v1/pairing/poll', { body: '{bad json', headers: ip });
    assert.equal(bad.status, 429, 'malformed body is counted globally');
  });

  await t.test('pairing polls do not use up the global budget of an IP', async () => {
    const other = { 'x-forwarded-for': '198.51.100.71' };
    const p2 = await startPairing(srv, other); // 1 of 6
    for (let i = 0; i < 4; i++) assert.equal((await poll(srv, p2.pairingId, other)).status, 200);
    for (let i = 0; i < 5; i++) assert.equal((await srv.api('GET', '/health', { headers: other })).status, 200);
  });
});

test('forwarded headers are trusted only from loopback', async (t) => {
  const ext = Object.values(os.networkInterfaces())
    .flat()
    .find((i) => i && i.family === 'IPv4' && !i.internal);
  const srv = await startServer({ host: '0.0.0.0', env: { DSGVO_ENABLED: 'true' }, config: { rateLimit: { globalMax: 3 } } });
  t.after(() => srv.close());

  await t.test('trust function: loopback only', () => {
    const trust = srv.backend.app.get('trust proxy fn');
    assert.equal(trust('127.0.0.1', 0), true);
    assert.equal(trust('::1', 0), true);
    assert.equal(trust('::ffff:127.0.0.1', 0), true);
    assert.equal(trust('192.0.2.2', 0), false);
    assert.equal(trust('10.0.0.1', 0), false);
  });

  await t.test('a directly connected remote client cannot spoof loopback, HTTPS or its IP', { skip: !ext && 'no external IPv4 interface' }, async () => {
    const port = srv.backend.server.address().port;
    const base = `http://${ext.address}:${port}`;
    const { token } = await createUser(srv, { number: 875 });
    const get = (p, headers) => fetch(base + p, { headers });
    // admin API over plain HTTP with a spoofed loopback address
    let r = await get('/admin/dsgvo/status', { 'x-admin-token': 'test-admin-token-0123456789abcdef', 'x-forwarded-for': '127.0.0.1', 'x-forwarded-proto': 'https' });
    assert.equal(r.status, 403);
    assert.equal((await r.json()).error, 'https_required');
    // DSGVO HTTPS enforcement with a spoofed X-Forwarded-Proto
    r = await get('/v1/me', { authorization: `Bearer ${token}`, 'x-forwarded-proto': 'https' });
    assert.equal(r.status, 403);
    assert.equal((await r.json()).error, 'https_required');
    // rotating X-Forwarded-For does not reset the per-IP budget (3)
    const statuses = [];
    for (let i = 0; i < 4; i++) statuses.push((await get('/health', { 'x-forwarded-for': `203.0.113.${i}` })).status);
    assert.equal(statuses[3], 429, `statuses ${statuses}`);
  });
});

test('DSGVO scheduler and debug mode', async (t) => {
  await t.test('first cleanup shortly after the start; last cleanup survives a restart', async () => {
    const srv = await startServer({ env: { DSGVO_ENABLED: 'true' }, config: { dsgvo: { initialDelayMs: 50 } } });
    try {
      const st0 = srv.backend.dsgvo.getStatus();
      assert.equal(st0.lastCleanup, null);
      assert.equal(st0.schedulerRunning, true);
      assert.ok(st0.nextCleanup - Date.now() <= 1000, 'first run is not a day away');
      await waitUntil(() => srv.backend.dsgvo.getStatus().lastCleanup !== null, 3000, 'first cleanup');
      const last = srv.backend.dsgvo.getStatus().lastCleanup;
      assert.ok(Math.abs(srv.backend.dsgvo.getStatus().nextCleanup - (last + DAY)) < 2000, 'then daily');

      // restart on the same database: not postponed, not repeated
      await srv.backend.close();
      const b2 = createApp(srv.config);
      await b2.listen(0, '127.0.0.1');
      const st = b2.dsgvo.getStatus();
      assert.equal(st.lastCleanup, last);
      assert.ok(Math.abs(st.nextCleanup - (last + DAY)) < 2000);
      await b2.close();

      // overdue (server was down for two days): runs right after the start
      const b3 = createApp(srv.config);
      b3.db.prepare("UPDATE server_state SET value = ? WHERE key = 'dsgvo.lastCleanup'").run(String(Date.now() - 2 * DAY));
      await b3.close();
      const b4 = createApp(srv.config);
      await b4.listen(0, '127.0.0.1');
      assert.ok(b4.dsgvo.getStatus().nextCleanup - Date.now() <= 1000);
      await waitUntil(() => b4.dsgvo.getStatus().lastCleanup > Date.now() - 60000, 3000, 'overdue cleanup');
      await b4.close();
    } finally {
      await srv.close();
    }
  });

  await t.test('turning debug mode off restores the operator setting', async () => {
    const srv = await startServer({ env: { DSGVO_ENABLED: 'true' } });
    try {
      let r = await srv.admin('POST', '/admin/dsgvo/debug', { enabled: true });
      assert.equal(r.body.data.dsgvoEnabled, false);
      assert.equal(r.body.data.dsgvoSetting, true);
      assert.equal(r.body.data.retentionDays, 7);
      r = await srv.admin('POST', '/admin/dsgvo/debug', { enabled: false });
      assert.equal(r.body.data.dsgvoEnabled, true, 'compliance mode is back');
      assert.equal(r.body.data.retentionDays, 2);
      const me = await srv.api('GET', '/v1/me', { headers: { 'x-forwarded-for': '203.0.113.9' } });
      assert.equal(me.body.error, 'https_required', 'HTTPS enforcement is back');

      // operator turned compliance off: stays off after debug mode
      srv.backend.dsgvo.setEnabled(false);
      srv.backend.dsgvo.setDebugMode(true);
      srv.backend.dsgvo.setDebugMode(false);
      assert.equal(srv.backend.dsgvo.isEnabled(), false);
      // enabling compliance ends debug mode (KRT)
      srv.backend.dsgvo.setDebugMode(true);
      srv.backend.dsgvo.setEnabled(true);
      assert.equal(srv.backend.dsgvo.getStatus().debugMode, false);
      assert.equal(srv.backend.dsgvo.isEnabled(), true);
    } finally {
      await srv.close();
    }
  });

  await t.test('DEBUG_MODE at startup suspends DSGVO_ENABLED until debug mode is turned off', async () => {
    const srv = await startServer({ env: { DSGVO_ENABLED: 'true', DEBUG_MODE: 'true' } });
    try {
      assert.equal(srv.backend.dsgvo.isEnabled(), false);
      srv.backend.dsgvo.setDebugMode(false);
      assert.equal(srv.backend.dsgvo.isEnabled(), true);
    } finally {
      await srv.close();
    }
  });
});

test('install.sh keeps backups out of drop-in directories (logrotate stays valid)', () => {
  const sh = fs.readFileSync(path.join(__dirname, '..', '..', 'install.sh'), 'utf8');
  const fns = sh.slice(sh.indexOf('backup_name() {'), sh.indexOf('valid_domain() {'));
  assert.ok(fns.includes('write_file_backup() {') && fns.includes('migrate_old_backups() {'));
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wptt-install-'));
  try {
    const dropin = path.join(dir, 'logrotate.d');
    fs.mkdirSync(dropin);
    const logDir = path.join(dir, 'logs');
    fs.mkdirSync(logDir);
    fs.writeFileSync(path.join(logDir, 'access.log'), 'x\n');
    const conf = (n) => `${logDir}/*.log {\n  rotate ${n}\n  missingok\n}\n`;
    const script = [
      'set -euo pipefail',
      'log_ok() { :; }',
      fns,
      'printf %s "$CONF1" | write_file_backup "$LOGROTATE_FILE"',
      'printf %s "$CONF1" | write_file_backup "$LOGROTATE_FILE"', // unchanged -> no backup
      'printf %s "$CONF2" | write_file_backup "$LOGROTATE_FILE"', // changed -> backup
      'cp "$LOGROTATE_FILE" "$LOGROTATE_FILE.bak.20260101-000000"', // leftover of an older install.sh
      'migrate_old_backups',
    ].join('\n');
    const env = {
      ...process.env,
      BACKUP_DIR: path.join(dir, 'backups'),
      LOGROTATE_FILE: path.join(dropin, 'watch-ptt'),
      FAIL2BAN_JAIL: path.join(dir, 'none1'),
      SERVICE_FILE: path.join(dir, 'none2'),
      TRAEFIK_SERVICE_FILE: path.join(dir, 'none3'),
      JOURNALD_DROPIN: path.join(dir, 'none4'),
      TRAEFIK_DIR: path.join(dir, 'traefik'),
      CONF1: conf(7),
      CONF2: conf(5),
    };
    execFileSync('bash', ['-c', script], { env, stdio: 'pipe' });
    assert.deepEqual(fs.readdirSync(dropin), ['watch-ptt'], 'only the active config in the drop-in directory');
    assert.equal(fs.readFileSync(path.join(dropin, 'watch-ptt'), 'utf8'), conf(5));
    const backups = fs.readdirSync(path.join(dir, 'backups')).sort();
    assert.equal(backups.length, 2);
    assert.ok(backups.every((b) => b.startsWith(path.join(dropin, 'watch-ptt').slice(1).replace(/\//g, '_') + '.')));
    assert.equal((fs.statSync(path.join(dir, 'backups')).mode & 0o777).toString(8), '700');

    const logrotate = ['/usr/sbin/logrotate', '/sbin/logrotate', '/usr/bin/logrotate'].find((p) => fs.existsSync(p));
    if (logrotate) {
      const main = path.join(dir, 'main.conf');
      fs.writeFileSync(main, `include ${dropin}\n`);
      // throws on a non-zero exit (e.g. "duplicate log entry")
      execFileSync(logrotate, ['-d', '-s', path.join(dir, 'state'), main], { stdio: 'pipe' });
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
