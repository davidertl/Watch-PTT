'use strict';

const crypto = require('crypto');

/** Crockford base32 alphabet (no I, L, O, U). */
const CROCKFORD = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
const INVITE_CODE_LENGTH = 12;
const INVITE_CODE_RE = /^[0-9A-HJKMNP-TV-Z]{12}$/;
const DEVICE_TOKEN_PREFIX = 'wpt_';
// 32 random bytes -> 43 base64url characters (no padding)
const DEVICE_TOKEN_RE = /^wpt_[A-Za-z0-9_-]{43}$/;
const ENROLL_CODE_RE = /^[A-Za-z0-9_-]{43}$/;
const PAIRING_CODE_RE = /^[0-9]{6}$/;

function sha256Hex(value) {
  return crypto.createHash('sha256').update(String(value), 'utf8').digest('hex');
}

function randomBase64Url(bytes) {
  return crypto.randomBytes(bytes).toString('base64url');
}

function generateDeviceToken() {
  return DEVICE_TOKEN_PREFIX + randomBase64Url(32);
}

function isDeviceTokenFormat(token) {
  return typeof token === 'string' && DEVICE_TOKEN_RE.test(token);
}

function generateInviteCode() {
  let out = '';
  for (let i = 0; i < INVITE_CODE_LENGTH; i++) out += CROCKFORD[crypto.randomInt(32)];
  return out;
}

/**
 * Normalize user input of an invite code.
 * Case-insensitive; '-' and whitespace removed; O->0, I/L->1.
 * Returns the canonical 12-character code or null if malformed.
 */
function normalizeInviteCode(input) {
  if (typeof input !== 'string') return null;
  const s = input
    .toUpperCase()
    .replace(/[\s-]+/g, '')
    .replace(/O/g, '0')
    .replace(/[IL]/g, '1');
  return INVITE_CODE_RE.test(s) ? s : null;
}

/** Display format XXXX-XXXX-XXXX. */
function formatInviteCode(code) {
  return `${code.slice(0, 4)}-${code.slice(4, 8)}-${code.slice(8, 12)}`;
}

function generatePairingCode() {
  return String(crypto.randomInt(0, 1000000)).padStart(6, '0');
}

function generateEnrollCode() {
  return randomBase64Url(32);
}

function generatePairingId() {
  return randomBase64Url(32);
}

function generateSessionId() {
  return randomBase64Url(24);
}

/** Keyed hash for internal identifiers stored in the database. */
function hmacHex(secret, value) {
  return crypto.createHmac('sha256', secret).update(String(value), 'utf8').digest('hex');
}

/**
 * Constant-time string comparison (length is hidden by hashing both sides first).
 */
function timingSafeEqualStr(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string') return false;
  const ha = crypto.createHash('sha256').update(a, 'utf8').digest();
  const hb = crypto.createHash('sha256').update(b, 'utf8').digest();
  return crypto.timingSafeEqual(ha, hb);
}

module.exports = {
  CROCKFORD,
  DEVICE_TOKEN_RE,
  ENROLL_CODE_RE,
  PAIRING_CODE_RE,
  INVITE_CODE_RE,
  sha256Hex,
  randomBase64Url,
  generateDeviceToken,
  isDeviceTokenFormat,
  generateInviteCode,
  normalizeInviteCode,
  formatInviteCode,
  generatePairingCode,
  generateEnrollCode,
  generatePairingId,
  generateSessionId,
  hmacHex,
  timingSafeEqualStr,
};
