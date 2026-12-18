'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const { startServer, createUser, WsClient } = require('./helpers');

test('public endpoints, security middleware, error format', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());

  await t.test('GET /health', async () => {
    const r = await srv.api('GET', '/health');
    assert.equal(r.status, 200);
    assert.deepEqual(r.body, { ok: true });
  });

  await t.test('GET /server-status', async () => {
    const r = await srv.api('GET', '/server-status');
    assert.equal(r.status, 200);
    assert.equal(r.body.ok, true);
    assert.deepEqual(r.body.data, {
      version: '1.0.0',
      protocol: 1,
      dsgvoEnabled: false,
      debugMode: false,
      retentionDays: 2,
      policyVersion: '1.0',
      audio: { codec: 'opus', sampleRate: 48000, channels: 1, frameMs: 20, bitrate: 32000 },
    });
  });

  await t.test('GET /privacy-policy returns markdown text and version', async () => {
    const r = await srv.api('GET', '/privacy-policy');
    assert.equal(r.status, 200);
    assert.equal(r.body.data.version, '1.0');
    assert.match(r.body.data.text, /^# Testrichtlinie/);
  });

  await t.test('helmet security headers are present', async () => {
    const r = await srv.api('GET', '/health');
    assert.equal(r.headers.get('x-content-type-options'), 'nosniff');
    assert.ok(r.headers.get('content-security-policy'));
    assert.equal(r.headers.get('x-powered-by'), null);
  });

  await t.test('browser requests (Origin header) are rejected', async () => {
    const r = await srv.api('GET', '/server-status', { headers: { origin: 'https://evil.example' } });
    assert.equal(r.status, 403);
    assert.equal(r.body.ok, false);
    assert.equal(r.body.error, 'forbidden');
    assert.equal(r.headers.get('access-control-allow-origin'), null);
    const pre = await srv.api('OPTIONS', '/v1/me', {
      headers: { origin: 'https://evil.example', 'access-control-request-method': 'GET' },
    });
    assert.equal(pre.status, 403);
  });

  await t.test('WebSocket upgrades with a browser Origin are rejected', async () => {
    await assert.rejects(WsClient.connect(srv, { headers: { origin: 'https://evil.example' } }), (err) => err.statusCode === 403);
  });

  await t.test('WebSocket upgrade on unknown path returns 404', async () => {
    const { WebSocket } = require('ws');
    await new Promise((resolve) => {
      const ws = new WebSocket(srv.url.replace('http', 'ws') + '/nope');
      ws.on('unexpected-response', (req, res) => {
        assert.equal(res.statusCode, 404);
        resolve();
      });
      ws.on('error', () => {});
    });
  });

  await t.test('unknown route -> 404 not_found JSON', async () => {
    const r = await srv.api('GET', '/does-not-exist');
    assert.equal(r.status, 404);
    assert.deepEqual(r.body, { ok: false, error: 'not_found' });
  });

  await t.test('malformed JSON -> 400 bad_request', async () => {
    const r = await srv.api('POST', '/v1/auth/redeem', { body: '{"code":' });
    assert.equal(r.status, 400);
    assert.equal(r.body.error, 'bad_request');
  });

  await t.test('body larger than 16 KiB -> 400 bad_request', async () => {
    const r = await srv.api('POST', '/v1/auth/redeem', { body: { code: 'x'.repeat(17 * 1024) } });
    assert.equal(r.status, 400);
    assert.equal(r.body.error, 'bad_request');
  });

  await t.test('authenticated endpoints require a bearer token', async () => {
    for (const [m, p] of [
      ['GET', '/v1/me'],
      ['PATCH', '/v1/me'],
      ['DELETE', '/v1/me'],
      ['GET', '/v1/me/devices'],
      ['DELETE', '/v1/me/devices/x'],
      ['POST', '/v1/devices/enroll-code'],
      ['GET', '/v1/directory/123'],
      ['POST', '/v1/invites'],
      ['GET', '/v1/invites'],
      ['DELETE', '/v1/invites/x'],
      ['POST', '/v1/auth/policy'],
      ['POST', '/v1/pairing/confirm'],
    ]) {
      const r = await srv.api(m, p);
      assert.equal(r.status, 401, `${m} ${p}`);
      assert.equal(r.body.error, 'unauthorized', `${m} ${p}`);
      const r2 = await srv.api(m, p, { token: 'wpt_' + 'A'.repeat(43) });
      assert.equal(r2.status, 401, `${m} ${p} (unknown token)`);
    }
  });
});

test('DSGVO HTTPS enforcement (REST and WebSocket)', async (t) => {
  const srv = await startServer({ env: { DSGVO_ENABLED: 'true' } });
  t.after(() => srv.close());
  const remote = { 'x-forwarded-for': '203.0.113.7' }; // as forwarded by Traefik
  const { token } = await createUser(srv);

  await t.test('public info endpoints stay reachable over plain HTTP', async () => {
    for (const p of ['/health', '/server-status', '/privacy-policy']) {
      const r = await srv.api('GET', p, { headers: remote });
      assert.equal(r.status, 200, p);
    }
  });

  await t.test('remote plain HTTP request is rejected with https_required', async () => {
    const r = await srv.api('GET', '/v1/me', { token, headers: remote });
    assert.equal(r.status, 403);
    assert.equal(r.body.error, 'https_required');
  });

  await t.test('remote request via HTTPS (X-Forwarded-Proto from Traefik) is accepted', async () => {
    const r = await srv.api('GET', '/v1/me', { token, headers: { ...remote, 'x-forwarded-proto': 'https' } });
    assert.equal(r.status, 200);
  });

  await t.test('loopback (admin CLI) is exempt', async () => {
    const r = await srv.api('GET', '/v1/me', { token });
    assert.equal(r.status, 200);
  });

  await t.test('WebSocket upgrade without X-Forwarded-Proto https is rejected', async () => {
    await assert.rejects(WsClient.connect(srv), (err) => err.statusCode === 403 && /https_required/.test(err.body));
    await assert.rejects(WsClient.connect(srv, { headers: { 'x-forwarded-proto': 'http' } }), (err) => err.statusCode === 403);
  });

  await t.test('WebSocket upgrade with X-Forwarded-Proto https is accepted', async () => {
    const c = await WsClient.connect(srv, { headers: { 'x-forwarded-proto': 'https' } });
    const ok = await c.auth(token);
    assert.equal(ok.type, 'auth_ok');
    await c.close();
  });

  await t.test('disabling compliance mode lifts the enforcement', async () => {
    srv.backend.dsgvo.setEnabled(false);
    const r = await srv.api('GET', '/v1/me', { token, headers: remote });
    assert.equal(r.status, 200);
    const c = await WsClient.connect(srv);
    await c.close();
  });
});

test('rate limiters: global and auth limiter', async (t) => {
  const srv = await startServer({ config: { rateLimit: { globalMax: 8, authMax: 3 } } });
  t.after(() => srv.close());

  await t.test('auth limiter returns rate_limited after authMax requests', async () => {
    const h = { 'x-forwarded-for': '198.51.100.1' };
    const statuses = [];
    for (let i = 0; i < 4; i++) {
      const r = await srv.api('POST', '/v1/auth/check-number', { body: { code: 'AAAA-AAAA-AAAA', callNumber: 500 }, headers: h });
      statuses.push(r.status);
      if (r.status === 429) assert.equal(r.body.error, 'rate_limited');
    }
    assert.deepEqual(statuses, [404, 404, 404, 429]);
  });

  await t.test('pairing/start and enroll also use the auth limiter', async () => {
    const h = { 'x-forwarded-for': '198.51.100.2' };
    const statuses = [];
    for (let i = 0; i < 2; i++) statuses.push((await srv.api('POST', '/v1/pairing/start', { body: { device: { platform: 'wearos' } }, headers: h })).status);
    statuses.push((await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: 'x', device: { platform: 'wearos' } }, headers: h })).status);
    statuses.push((await srv.api('POST', '/v1/devices/enroll', { body: { enrollCode: 'x', device: { platform: 'wearos' } }, headers: h })).status);
    assert.deepEqual(statuses, [200, 200, 404, 429]);
  });

  await t.test('global limiter returns rate_limited after globalMax requests per IP', async () => {
    const h = { 'x-forwarded-for': '198.51.100.3' };
    let last;
    for (let i = 0; i < 9; i++) last = await srv.api('GET', '/v1/me', { headers: h });
    assert.equal(last.status, 429);
    assert.equal(last.body.error, 'rate_limited');
    // another client IP is not affected
    const other = await srv.api('GET', '/health', { headers: { 'x-forwarded-for': '198.51.100.4' } });
    assert.equal(other.status, 200);
  });
});

test('policy file reload picks up new text and version from .env', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const envFile = require('path').join(srv.dir, '.env');
  fs.writeFileSync(envFile, 'POLICY_VERSION=2.0\n');
  // simulate index.js wiring of the .env path
  const { createPolicy } = require('../src/policy');
  const p = createPolicy({ file: srv.policyFile, version: '1.0', envFile });
  fs.writeFileSync(srv.policyFile, '# Neue Fassung\n');
  const r = p.reload();
  assert.equal(r.version, '2.0');
  assert.equal(r.loaded, true);
  assert.match(p.getText(), /Neue Fassung/);
  const missing = createPolicy({ file: '/nonexistent/policy.md', version: '1.0' });
  assert.equal(missing.isLoaded(), false);
  assert.match(missing.getText(), /No privacy policy/);
});
