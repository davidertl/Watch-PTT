'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startServer, adminInvite, createUser } = require('./helpers');

function redeemBody(code, overrides = {}) {
  return {
    code,
    displayName: 'Anna',
    callNumber: 501,
    policyVersion: '1.0',
    device: { platform: 'android', name: 'Pixel 9' },
    ...overrides,
  };
}

test('registration: check-number and redeem', async (t) => {
  const srv = await startServer({ manualClock: true });
  t.after(() => srv.close());

  await t.test('check-number requires a valid invite code', async () => {
    const inv = await adminInvite(srv, 'user');
    let r = await srv.api('POST', '/v1/auth/check-number', { body: { code: inv.code, callNumber: 501 } });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.data, { callNumber: 501, available: true });

    r = await srv.api('POST', '/v1/auth/check-number', { body: { code: inv.code.toLowerCase().replace(/-/g, ' '), callNumber: 501 } });
    assert.equal(r.status, 200, 'normalized code accepted');

    r = await srv.api('POST', '/v1/auth/check-number', { body: { code: 'ZZZZ-ZZZZ-ZZZZ', callNumber: 501 } });
    assert.equal(r.status, 404);
    assert.equal(r.body.error, 'invalid_code');

    r = await srv.api('POST', '/v1/auth/check-number', { body: { code: 'not a code', callNumber: 501 } });
    assert.equal(r.status, 404);
    assert.equal(r.body.error, 'invalid_code');

    r = await srv.api('POST', '/v1/auth/check-number', { body: { code: inv.code, callNumber: 99 } });
    assert.equal(r.status, 400);
    assert.equal(r.body.error, 'bad_request');

    r = await srv.api('POST', '/v1/auth/check-number', { body: { callNumber: 501 } });
    assert.equal(r.status, 400);

    r = await srv.api('POST', '/v1/auth/check-number', { body: { code: inv.code, callNumber: '501' } });
    assert.equal(r.status, 400, 'callNumber must be a number');
  });

  await t.test('redeem creates the user with the invite role and returns a device token', async () => {
    const inv = await adminInvite(srv, 'moderator');
    const r = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { displayName: '  Anna  ' }) });
    assert.equal(r.status, 200, r.text);
    const d = r.body.data;
    assert.match(d.deviceToken, /^wpt_[A-Za-z0-9_-]{43}$/);
    assert.equal(d.user.displayName, 'Anna');
    assert.equal(d.user.callNumber, 501);
    assert.equal(d.user.role, 'moderator');
    assert.equal(typeof d.user.id, 'string');
    assert.equal(d.user.createdAt, srv.clock.t);
    assert.deepEqual(Object.keys(d.user).sort(), ['callNumber', 'createdAt', 'displayName', 'id', 'role']);
    assert.equal(d.device.platform, 'android');
    assert.equal(d.device.name, 'Pixel 9');
    assert.equal(d.device.current, true);
    assert.deepEqual(Object.keys(d.device).sort(), ['createdAt', 'current', 'id', 'lastUsedAt', 'name', 'platform']);

    // token is stored only as SHA-256 hash
    const row = srv.backend.db.prepare('SELECT token_hash FROM devices WHERE id = ?').get(d.device.id);
    assert.equal(row.token_hash, require('crypto').createHash('sha256').update(d.deviceToken).digest('hex'));
    const raw = srv.backend.db.prepare("SELECT COUNT(*) c FROM devices WHERE token_hash LIKE 'wpt_%'").get();
    assert.equal(raw.c, 0);
    // invite code stored only as hash
    const inviteRow = srv.backend.db.prepare('SELECT code_hash, used_by FROM invites WHERE id = ?').get(inv.id);
    assert.match(inviteRow.code_hash, /^[0-9a-f]{64}$/);
    assert.equal(inviteRow.used_by, d.user.id);
    // policy acceptance stored
    assert.ok(srv.backend.dsgvo.hasPolicyAcceptance(d.user.id, '1.0'));

    const me = await srv.api('GET', '/v1/me', { token: d.deviceToken });
    assert.equal(me.status, 200);
    assert.equal(me.body.data.user.id, d.user.id);
  });

  await t.test('used code -> code_used (410); number now taken in check-number', async () => {
    const inv = await adminInvite(srv, 'user');
    const r1 = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 502 }) });
    assert.equal(r1.status, 200);
    const r2 = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 503 }) });
    assert.equal(r2.status, 410);
    assert.equal(r2.body.error, 'code_used');
    const inv2 = await adminInvite(srv, 'user');
    const c = await srv.api('POST', '/v1/auth/check-number', { body: { code: inv2.code, callNumber: 502 } });
    assert.deepEqual(c.body.data, { callNumber: 502, available: false });
    // check-number with a used code is rejected
    const c2 = await srv.api('POST', '/v1/auth/check-number', { body: { code: inv.code, callNumber: 600 } });
    assert.equal(c2.status, 404);
    assert.equal(c2.body.error, 'invalid_code');
  });

  await t.test('number_taken (409) is atomic: the code stays unused', async () => {
    const inv = await adminInvite(srv, 'user');
    const r = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 501 }) });
    assert.equal(r.status, 409);
    assert.equal(r.body.error, 'number_taken');
    const r2 = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 504 }) });
    assert.equal(r2.status, 200, 'code still usable after failed attempt');
  });

  await t.test('revoked code -> invalid_code (404)', async () => {
    const inv = await adminInvite(srv, 'user');
    const del = await srv.admin('DELETE', `/admin/invites/${inv.id}`);
    assert.equal(del.status, 200);
    const r = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 505 }) });
    assert.equal(r.status, 404);
    assert.equal(r.body.error, 'invalid_code');
  });

  await t.test('expired code -> code_expired (410), using the injected clock', async () => {
    const inv = await adminInvite(srv, 'user', { expiresInHours: 1 });
    srv.clock.advance(60 * 60 * 1000 + 1);
    const r = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 506 }) });
    assert.equal(r.status, 410);
    assert.equal(r.body.error, 'code_expired');
    const c = await srv.api('POST', '/v1/auth/check-number', { body: { code: inv.code, callNumber: 506 } });
    assert.equal(c.status, 404);
  });

  await t.test('unknown code -> invalid_code', async () => {
    const r = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody('ABCD-EFGH-JKMN') });
    assert.equal(r.status, 404);
    assert.equal(r.body.error, 'invalid_code');
  });

  await t.test('wrong policy version -> policy_required (403)', async () => {
    const inv = await adminInvite(srv, 'user');
    const r = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 507, policyVersion: '0.9' }) });
    assert.equal(r.status, 403);
    assert.equal(r.body.error, 'policy_required');
  });

  await t.test('bad_request for invalid fields', async () => {
    const inv = await adminInvite(srv, 'user');
    const cases = [
      { displayName: '' },
      { displayName: 'x'.repeat(33) },
      { displayName: 'a\nb' },
      { displayName: 42 },
      { callNumber: 1000 },
      { callNumber: 12.5 },
      { policyVersion: undefined },
      { device: { platform: 'symbian', name: 'x' } },
      { device: undefined },
      { code: undefined },
    ];
    for (const c of cases) {
      const r = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 508, ...c }) });
      assert.equal(r.status, 400, JSON.stringify(c));
      assert.equal(r.body.error, 'bad_request');
    }
    const ok = await srv.api('POST', '/v1/auth/redeem', { body: redeemBody(inv.code, { callNumber: 508 }) });
    assert.equal(ok.status, 200, 'code untouched by invalid requests');
  });
});

test('privacy policy acceptance and policy_required', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const { token, user } = await createUser(srv, { role: 'admin' });

  await t.test('GET /v1/me reports policy state', async () => {
    const r = await srv.api('GET', '/v1/me', { token });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.data.policy, { version: '1.0', accepted: true });
    assert.deepEqual(r.body.data.audio, { codec: 'opus', sampleRate: 48000, channels: 1, frameMs: 20, bitrate: 32000 });
    assert.equal(r.body.data.user.id, user.id);
  });

  await t.test('after a policy update, endpoints return policy_required except me/delete/policy', async () => {
    srv.backend.policy.setVersion('1.1');
    const me = await srv.api('GET', '/v1/me', { token });
    assert.equal(me.status, 200);
    assert.deepEqual(me.body.data.policy, { version: '1.1', accepted: false });
    for (const [m, p, body] of [
      ['PATCH', '/v1/me', { displayName: 'X' }],
      ['GET', '/v1/me/devices'],
      ['DELETE', '/v1/me/devices/nope'],
      ['POST', '/v1/devices/enroll-code'],
      ['GET', '/v1/directory/123'],
      ['POST', '/v1/invites', { role: 'user' }],
      ['GET', '/v1/invites'],
      ['DELETE', '/v1/invites/nope'],
      ['POST', '/v1/pairing/confirm', { code: '123456' }],
    ]) {
      const r = await srv.api(m, p, { token, body });
      assert.equal(r.status, 403, `${m} ${p}`);
      assert.equal(r.body.error, 'policy_required', `${m} ${p}`);
    }
  });

  await t.test('POST /v1/auth/policy rejects other versions and accepts the current one', async () => {
    let r = await srv.api('POST', '/v1/auth/policy', { token, body: { policyVersion: '1.0' } });
    assert.equal(r.status, 400);
    assert.equal(r.body.error, 'bad_request');
    r = await srv.api('POST', '/v1/auth/policy', { token, body: {} });
    assert.equal(r.status, 400);
    r = await srv.api('POST', '/v1/auth/policy', { token, body: { policyVersion: '1.1' } });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.data, { policyVersion: '1.1', accepted: true });
    const devices = await srv.api('GET', '/v1/me/devices', { token });
    assert.equal(devices.status, 200);
  });
});

test('invites: rank rule, listing, revocation', async (t) => {
  const srv = await startServer();
  t.after(() => srv.close());
  const admin = await createUser(srv, { role: 'admin', name: 'Admin' });
  const mod = await createUser(srv, { role: 'moderator', name: 'Mod' });
  const mod2 = await createUser(srv, { role: 'moderator', name: 'Mod2' });
  const user = await createUser(srv, { role: 'user', name: 'Plain' });

  await t.test('user may not manage invites', async () => {
    let r = await srv.api('POST', '/v1/invites', { token: user.token, body: { role: 'user' } });
    assert.equal(r.status, 403);
    assert.equal(r.body.error, 'forbidden');
    r = await srv.api('GET', '/v1/invites', { token: user.token });
    assert.equal(r.status, 403);
    r = await srv.api('DELETE', '/v1/invites/whatever', { token: user.token });
    assert.equal(r.status, 403);
  });

  let modInviteId;
  await t.test('moderator creates only user codes', async () => {
    const r = await srv.api('POST', '/v1/invites', { token: mod.token, body: { role: 'user', note: 'Team A' } });
    assert.equal(r.status, 200, r.text);
    const inv = r.body.data.invite;
    assert.match(inv.code, /^[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$/);
    assert.equal(inv.role, 'user');
    assert.equal(inv.note, 'Team A');
    assert.equal(inv.expiresAt - inv.createdAt, 72 * 3600 * 1000);
    assert.deepEqual(Object.keys(inv).sort(), ['code', 'createdAt', 'expiresAt', 'id', 'note', 'role']);
    modInviteId = inv.id;
    for (const role of ['moderator', 'admin']) {
      const f = await srv.api('POST', '/v1/invites', { token: mod.token, body: { role } });
      assert.equal(f.status, 403, role);
      assert.equal(f.body.error, 'forbidden');
    }
  });

  await t.test('admin creates every role; validation of fields', async () => {
    for (const role of ['user', 'moderator', 'admin']) {
      const r = await srv.api('POST', '/v1/invites', { token: admin.token, body: { role, expiresInHours: 168 } });
      assert.equal(r.status, 200, role);
      assert.equal(r.body.data.invite.expiresAt - r.body.data.invite.createdAt, 168 * 3600 * 1000);
    }
    for (const body of [{ role: 'root' }, { role: 'user', expiresInHours: 0 }, { role: 'user', expiresInHours: 169 }, { role: 'user', note: 'x'.repeat(65) }, {}]) {
      const r = await srv.api('POST', '/v1/invites', { token: admin.token, body });
      assert.equal(r.status, 400, JSON.stringify(body));
      assert.equal(r.body.error, 'bad_request');
    }
  });

  await t.test('created invite works and its role is applied (moderator-created user code)', async () => {
    const r = await srv.api('POST', '/v1/invites', { token: mod.token, body: { role: 'user' } });
    const red = await srv.api('POST', '/v1/auth/redeem', {
      body: { code: r.body.data.invite.code, displayName: 'Neu', callNumber: 600, policyVersion: '1.0', device: { platform: 'ios', name: 'iPhone' } },
    });
    assert.equal(red.status, 200);
    assert.equal(red.body.data.user.role, 'user');
    const list = await srv.api('GET', '/v1/invites', { token: mod.token });
    const entry = list.body.data.invites.find((i) => i.id === r.body.data.invite.id);
    assert.equal(entry.usedByName, 'Neu');
    assert.equal(entry.createdByName, 'Mod');
    assert.equal(typeof entry.usedAt, 'number');
    assert.equal(entry.code, undefined, 'code never listed');
  });

  await t.test('listing: moderator sees own, admin sees all', async () => {
    await srv.api('POST', '/v1/invites', { token: mod2.token, body: { role: 'user' } });
    const modList = await srv.api('GET', '/v1/invites', { token: mod.token });
    assert.ok(modList.body.data.invites.every((i) => i.createdByName === 'Mod'));
    const adminList = await srv.api('GET', '/v1/invites', { token: admin.token });
    const creators = new Set(adminList.body.data.invites.map((i) => i.createdByName));
    assert.ok(creators.has('Mod') && creators.has('Mod2') && creators.has('Admin') && creators.has(null));
    assert.deepEqual(
      Object.keys(adminList.body.data.invites[0]).sort(),
      ['createdAt', 'createdByName', 'expiresAt', 'id', 'note', 'revokedAt', 'role', 'usedAt', 'usedByName']
    );
  });

  await t.test('revocation: moderator only own, admin all, not_found', async () => {
    const other = await srv.api('POST', '/v1/invites', { token: mod2.token, body: { role: 'user' } });
    let r = await srv.api('DELETE', `/v1/invites/${other.body.data.invite.id}`, { token: mod.token });
    assert.equal(r.status, 403);
    assert.equal(r.body.error, 'forbidden');
    r = await srv.api('DELETE', `/v1/invites/${modInviteId}`, { token: mod.token });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.data, { revoked: true });
    r = await srv.api('DELETE', `/v1/invites/${other.body.data.invite.id}`, { token: admin.token });
    assert.equal(r.status, 200);
    r = await srv.api('DELETE', '/v1/invites/00000000-0000-0000-0000-000000000000', { token: admin.token });
    assert.equal(r.status, 404);
    assert.equal(r.body.error, 'not_found');
    const list = await srv.api('GET', '/v1/invites', { token: admin.token });
    assert.equal(typeof list.body.data.invites.find((i) => i.id === modInviteId).revokedAt, 'number');
    const red = await srv.api('POST', '/v1/auth/redeem', {
      body: { code: 'whatever', displayName: 'X', callNumber: 601, policyVersion: '1.0', device: { platform: 'ios' } },
    });
    assert.equal(red.status, 404);
  });
});
