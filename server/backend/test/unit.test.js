'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const tokens = require('../src/tokens');
const validate = require('../src/validate');
const { isValidFrame, rewriteFrame, MIN_FRAME_LEN, MAX_FRAME_LEN } = require('../src/radio');
const { encodeRecord, decodeRecords } = require('../src/http-transport');
const { canCreateRole, parseExpiresInHours } = require('../src/invites');
const { VECTORS, vector } = require('./helpers');

test('device token format: wpt_ + base64url(32 bytes)', () => {
  const t = tokens.generateDeviceToken();
  assert.match(t, /^wpt_[A-Za-z0-9_-]{43}$/);
  assert.equal(Buffer.from(t.slice(4), 'base64url').length, 32);
  assert.ok(tokens.isDeviceTokenFormat(t));
  assert.ok(!tokens.isDeviceTokenFormat('wpt_short'));
  assert.ok(!tokens.isDeviceTokenFormat(t.replace('wpt_', 'xxx_')));
  assert.notEqual(tokens.generateDeviceToken(), t);
});

test('sha256Hex produces lowercase hex', () => {
  assert.equal(tokens.sha256Hex('abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
});

test('invite codes: 12 chars Crockford base32, display XXXX-XXXX-XXXX', () => {
  for (let i = 0; i < 200; i++) {
    const c = tokens.generateInviteCode();
    assert.match(c, /^[0-9A-HJKMNP-TV-Z]{12}$/);
  }
  assert.equal(tokens.formatInviteCode('ABCDEFGHJKMN'), 'ABCD-EFGH-JKMN');
});

test('invite code normalization: case, separators, O->0, I/L->1', () => {
  assert.equal(tokens.normalizeInviteCode('abcd-efgh-jkmn'), 'ABCDEFGHJKMN');
  assert.equal(tokens.normalizeInviteCode(' ABCD EFGH  JKMN '), 'ABCDEFGHJKMN');
  assert.equal(tokens.normalizeInviteCode('oOiI-lL00-1111'), '00111100' + '1111');
  assert.equal(tokens.normalizeInviteCode('ABCD-EFGH-JKMU'), null); // U is not in the alphabet
  assert.equal(tokens.normalizeInviteCode('ABCD-EFGH-JKM'), null); // too short
  assert.equal(tokens.normalizeInviteCode('ABCD-EFGH-JKMNP'), null); // too long
  assert.equal(tokens.normalizeInviteCode(123), null);
});

test('pairing and enroll code formats', () => {
  for (let i = 0; i < 100; i++) assert.match(tokens.generatePairingCode(), /^\d{6}$/);
  assert.match(tokens.generateEnrollCode(), /^[A-Za-z0-9_-]{43}$/);
  assert.match(tokens.generatePairingId(), /^[A-Za-z0-9_-]{43}$/);
});

test('timingSafeEqualStr', () => {
  assert.ok(tokens.timingSafeEqualStr('secret', 'secret'));
  assert.ok(!tokens.timingSafeEqualStr('secret', 'secreT'));
  assert.ok(!tokens.timingSafeEqualStr('secret', 'secret-longer'));
  assert.ok(!tokens.timingSafeEqualStr(undefined, 'x'));
});

test('validation helpers', () => {
  assert.ok(validate.isGroup(100) && validate.isGroup(999));
  assert.ok(!validate.isGroup(99) && !validate.isGroup(1000) && !validate.isGroup(123.5) && !validate.isGroup('123'));
  assert.equal(validate.normalizeDisplayName('  Anna  '), 'Anna');
  assert.equal(validate.normalizeDisplayName(''), null);
  assert.equal(validate.normalizeDisplayName('   '), null);
  assert.equal(validate.normalizeDisplayName('x'.repeat(32)), 'x'.repeat(32));
  assert.equal(validate.normalizeDisplayName('x'.repeat(33)), null);
  assert.equal(validate.normalizeDisplayName('Ann\u0007a'), null);
  assert.equal(validate.normalizeDisplayName('😀'.repeat(32)), '😀'.repeat(32)); // counted as characters
  assert.deepEqual(validate.normalizeDevice({ platform: 'watchos' }), { platform: 'watchos', name: 'Apple Watch' });
  assert.equal(validate.normalizeDevice({ platform: 'tizen', name: 'x' }), null);
  assert.equal(validate.normalizeNote(undefined), null);
  assert.equal(validate.normalizeNote('x'.repeat(65)), undefined);
});

test('rank rule', () => {
  assert.ok(canCreateRole('admin', 'admin'));
  assert.ok(canCreateRole('admin', 'moderator'));
  assert.ok(canCreateRole('admin', 'user'));
  assert.ok(canCreateRole('moderator', 'user'));
  assert.ok(!canCreateRole('moderator', 'moderator'));
  assert.ok(!canCreateRole('moderator', 'admin'));
  assert.ok(!canCreateRole('user', 'user'));
  assert.ok(canCreateRole(null, 'admin')); // admin CLI
  assert.equal(parseExpiresInHours(undefined), 72);
  assert.equal(parseExpiresInHours(1), 1);
  assert.equal(parseExpiresInHours(168), 168);
  assert.equal(parseExpiresInHours(0), null);
  assert.equal(parseExpiresInHours(169), null);
  assert.equal(parseExpiresInHours(2.5), null);
});

test('test vectors are self-consistent (AES-256-GCM, AAD = version|kind|keyId|seq)', () => {
  const key = Buffer.from(VECTORS.keyHex, 'hex');
  for (const v of VECTORS.cases) {
    const frame = Buffer.from(v.frameHex, 'hex');
    const header = frame.subarray(0, 12);
    assert.equal(header.toString('hex'), v.headerHex, v.name);
    assert.equal(frame[0], 1);
    assert.equal(frame[1], v.kind);
    assert.equal(frame.readUInt16BE(2), v.channel);
    assert.equal(frame.readUInt16BE(4), v.sender);
    assert.equal(frame[6], v.keyId);
    assert.equal(frame.readUInt32BE(8), v.seq);
    const aad = Buffer.concat([frame.subarray(0, 2), frame.subarray(6, 7), frame.subarray(8, 12)]);
    assert.equal(aad.toString('hex'), v.aadHex, v.name);
    const nonce = frame.subarray(12, 24);
    const tag = frame.subarray(frame.length - 16);
    const ct = frame.subarray(24, frame.length - 16);
    const d = crypto.createDecipheriv('aes-256-gcm', key, nonce);
    d.setAAD(aad);
    d.setAuthTag(tag);
    const pt = Buffer.concat([d.update(ct), d.final()]);
    assert.equal(pt.toString('hex'), v.opusHex, v.name);
  }
});

test('server header rewrite reproduces the server_to_client vectors byte-for-byte', () => {
  const g = rewriteFrame(Buffer.from(vector('group_client_to_server').frameHex, 'hex'), 456);
  assert.equal(g.toString('hex'), vector('group_server_to_client').frameHex);
  const p = rewriteFrame(Buffer.from(vector('private_client_to_server').frameHex, 'hex'), 456);
  assert.equal(p.toString('hex'), vector('private_server_to_client').frameHex);
  // input not modified
  const input = Buffer.from(vector('group_client_to_server').frameHex, 'hex');
  rewriteFrame(input, 456);
  assert.equal(input.toString('hex'), vector('group_client_to_server').frameHex);
});

test('frame validation: length bounds and version', () => {
  const ok = Buffer.from(vector('group_client_to_server').frameHex, 'hex');
  assert.ok(isValidFrame(ok));
  assert.equal(MIN_FRAME_LEN, 41);
  assert.ok(isValidFrame(Buffer.concat([Buffer.from([1, 1]), Buffer.alloc(39)])));
  assert.ok(!isValidFrame(Buffer.concat([Buffer.from([1, 1]), Buffer.alloc(38)])));
  assert.ok(isValidFrame(Buffer.concat([Buffer.from([1, 1]), Buffer.alloc(MAX_FRAME_LEN - 2)])));
  assert.ok(!isValidFrame(Buffer.concat([Buffer.from([1, 1]), Buffer.alloc(MAX_FRAME_LEN - 1)])));
  const v2 = Buffer.from(ok);
  v2[0] = 2;
  assert.ok(!isValidFrame(v2));
});

test('HTTPS fallback record framing', () => {
  const a = encodeRecord(1, Buffer.from('{"type":"ping"}'));
  const b = encodeRecord(2, Buffer.from([1, 2, 3]));
  assert.equal(a[0], 1);
  assert.equal(a.readUInt32BE(1), 15);
  const decoded = decodeRecords(Buffer.concat([a, b]));
  assert.equal(decoded.length, 2);
  assert.equal(decoded[0].type, 1);
  assert.equal(decoded[0].body.toString(), '{"type":"ping"}');
  assert.deepEqual([...decoded[1].body], [1, 2, 3]);
  assert.deepEqual(decodeRecords(Buffer.alloc(0)), []);
  assert.equal(decodeRecords(a.subarray(0, a.length - 1)), null); // truncated
  assert.equal(decodeRecords(Buffer.from([1, 0, 0])), null); // short header
  assert.equal(decodeRecords(encodeRecord(3, Buffer.alloc(1))), null); // unknown type
});

test('config: placeholder or short ADMIN_TOKEN/TOKEN_SECRET are not used', () => {
  const { loadConfig } = require('../src/config');
  const long = 'a'.repeat(64);
  let c = loadConfig({ ADMIN_TOKEN: 'change-me', TOKEN_SECRET: 'change-me' });
  assert.equal(c.adminToken, '');
  assert.equal(c.adminTokenRejected, true);
  assert.equal(c.tokenSecretEphemeral, true);
  c = loadConfig({ ADMIN_TOKEN: 'x'.repeat(31) });
  assert.equal(c.adminToken, '');
  assert.equal(c.adminTokenRejected, true);
  c = loadConfig({});
  assert.equal(c.adminToken, '');
  assert.equal(c.adminTokenRejected, false);
  c = loadConfig({ ADMIN_TOKEN: long, TOKEN_SECRET: long });
  assert.equal(c.adminToken, long);
  assert.equal(c.adminTokenRejected, false);
  assert.equal(c.tokenSecretEphemeral, false);
});
