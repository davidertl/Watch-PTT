'use strict';

const ROLES = ['user', 'moderator', 'admin'];
const ROLE_RANK = { user: 0, moderator: 1, admin: 2 };
const PLATFORMS = ['ios', 'android', 'watchos', 'wearos'];
const DEFAULT_DEVICE_NAMES = {
  ios: 'iPhone',
  android: 'Android',
  watchos: 'Apple Watch',
  wearos: 'Wear OS',
};

const CONTROL_CHARS = /\p{Cc}/u;

function isThreeDigit(n) {
  return Number.isInteger(n) && n >= 100 && n <= 999;
}

/** Group number 100-999 (open group channel). */
function isGroup(n) {
  return isThreeDigit(n);
}

/** Personal call number 100-999 (own number range, independent of groups). */
function isCallNumber(n) {
  return isThreeDigit(n);
}

function isRole(r) {
  return typeof r === 'string' && ROLES.includes(r);
}

/**
 * Display name: 1-32 characters after trim, no control characters.
 * Returns the trimmed name or null.
 */
function normalizeDisplayName(value) {
  if (typeof value !== 'string') return null;
  const s = value.trim().normalize('NFC');
  const len = [...s].length;
  if (len < 1 || len > 32) return null;
  if (CONTROL_CHARS.test(s)) return null;
  return s;
}

/**
 * Device descriptor { platform, name }. Name: 1-64 characters, no control
 * characters; defaults to a platform specific name when missing.
 * Returns { platform, name } or null.
 */
function normalizeDevice(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const { platform } = value;
  if (typeof platform !== 'string' || !PLATFORMS.includes(platform)) return null;
  let name = value.name;
  if (name === undefined || name === null || (typeof name === 'string' && name.trim() === '')) {
    name = DEFAULT_DEVICE_NAMES[platform];
  }
  if (typeof name !== 'string') return null;
  name = name.trim().normalize('NFC');
  const len = [...name].length;
  if (len < 1 || len > 64 || CONTROL_CHARS.test(name)) return null;
  return { platform, name };
}

/** Optional invite note: <= 64 characters, no control characters. Returns string|null|undefined(invalid). */
function normalizeNote(value) {
  if (value === undefined || value === null) return null;
  if (typeof value !== 'string') return undefined;
  const s = value.trim().normalize('NFC');
  if ([...s].length > 64 || CONTROL_CHARS.test(s)) return undefined;
  return s === '' ? null : s;
}

function isPlainObject(v) {
  return !!v && typeof v === 'object' && !Array.isArray(v);
}

module.exports = {
  ROLES,
  ROLE_RANK,
  PLATFORMS,
  isGroup,
  isCallNumber,
  isRole,
  normalizeDisplayName,
  normalizeDevice,
  normalizeNote,
  isPlainObject,
};
