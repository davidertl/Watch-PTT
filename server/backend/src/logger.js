'use strict';

/**
 * Centralized log-level management (same model as KRT-Com).
 *
 * Log levels:
 *   minimalLOG | only critical / essential workflow messages (written to stderr)
 *   debugLOG   | extended logging for debugging (debug + error + critical)
 *   attackLOG  | everything from debugLOG plus security events (failed auth,
 *                rejected origins, rate limits, HTTPS rejections)
 *
 * Services: radio, http, auth, dsgvo, admin
 *
 * Never log secrets: device tokens, invite/enroll/pairing codes, keys or audio.
 */
const VALID_LEVELS = ['minimalLOG', 'debugLOG', 'attackLOG'];
const LEVEL_RANK = { minimalLOG: 0, debugLOG: 1, attackLOG: 2 };

const SERVICES = ['radio', 'http', 'auth', 'dsgvo', 'admin'];

// Runtime state: global level + per-service overrides (null = use global)
const logConfig = { global: 'debugLOG' };
for (const s of SERVICES) logConfig[s] = null;

let quiet = false;

function getEffectiveLevel(service) {
  return logConfig[service] || logConfig.global;
}

function shouldLog(service, requiredLevel) {
  const effective = getEffectiveLevel(service);
  return LEVEL_RANK[effective] >= LEVEL_RANK[requiredLevel];
}

/**
 * Central log function. Use instead of console.log / console.error.
 * @param {string} service  module tag (radio, http, auth, dsgvo, admin)
 * @param {string} level    minimalLOG | debugLOG | attackLOG
 * @param  {...any} args    message parts (same as console.log)
 */
function log(service, level, ...args) {
  if (quiet) return;
  if (!shouldLog(service, level)) return;
  const prefix = `[${service}]`;
  if (level === 'minimalLOG') {
    console.error(prefix, ...args); // critical -> stderr
  } else {
    console.log(prefix, ...args);
  }
}

function setLevel(service, level) {
  if (!VALID_LEVELS.includes(level)) throw new Error('Invalid log level: ' + level);
  if (service === 'global' || service === 'all') {
    logConfig.global = level;
    // reset per-service overrides so the global level takes effect everywhere
    for (const s of SERVICES) logConfig[s] = null;
  } else if (SERVICES.includes(service)) {
    logConfig[service] = level;
  } else {
    throw new Error('Unknown service: ' + service);
  }
}

function getStatus() {
  const result = { global: logConfig.global };
  for (const s of SERVICES) {
    result[s] = logConfig[s] || logConfig.global;
    if (logConfig[s]) result[s] += ' (override)';
  }
  return result;
}

/**
 * Configure the logger at startup.
 * @param {{ level?: string, quiet?: boolean }} opts
 */
function configure(opts = {}) {
  if (opts.level) {
    if (VALID_LEVELS.includes(opts.level)) setLevel('all', opts.level);
    else console.error('[http] Invalid LOG_LEVEL, keeping', logConfig.global);
  }
  if (typeof opts.quiet === 'boolean') quiet = opts.quiet;
}

/** Shorten an identifier for logs (no full IDs in logs). */
function shortId(id) {
  if (!id) return '-';
  const s = String(id);
  return s.length > 8 ? s.slice(0, 8) + '…' : s;
}

module.exports = { log, setLevel, getStatus, shouldLog, configure, shortId, VALID_LEVELS, SERVICES };
