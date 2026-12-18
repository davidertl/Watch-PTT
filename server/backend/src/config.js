'use strict';

const path = require('path');
const crypto = require('crypto');

const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

const DEFAULT_OPUS_BITRATE = 32000;
// Opus supports 6 kbit/s .. 510 kbit/s (RFC 6716)
const OPUS_BITRATE_MIN = 6000;
const OPUS_BITRATE_MAX = 510000;

function boolEnv(env, name, def) {
  const v = env[name];
  if (v === undefined || v === '') return def;
  return /^(1|true|yes|on|ja)$/i.test(String(v).trim());
}

function intEnv(env, name, def, min, max) {
  const v = env[name];
  if (v === undefined || v === '') return def;
  const n = Number(String(v).trim());
  if (!Number.isInteger(n) || n < min || n > max) {
    console.error(`[http] Invalid ${name}=${v}, using default ${def}`);
    return def;
  }
  return n;
}

/**
 * Build the runtime configuration from environment variables (.env).
 * All tunables live here so tests can override them.
 *
 * @param {Record<string,string|undefined>} env
 * @param {{ baseDir?: string, envFile?: string|null }} [opts]
 */
const MIN_ADMIN_TOKEN_LENGTH = 32;

/** ADMIN_TOKEN, or '' (admin API disabled) for a placeholder or a token shorter than 32 chars. */
function adminTokenFrom(value) {
  const v = (value || '').trim();
  if (!v || v === 'change-me' || v.length < MIN_ADMIN_TOKEN_LENGTH) return '';
  return v;
}

function loadConfig(env = process.env, opts = {}) {
  const baseDir = opts.baseDir || path.join(__dirname, '..');

  let tokenSecret = env.TOKEN_SECRET && env.TOKEN_SECRET !== 'change-me' ? env.TOKEN_SECRET : '';
  let tokenSecretEphemeral = false;
  if (!tokenSecret) {
    // Same behaviour as KRT: warn, but keep running. A random secret only
    // affects internal session-id hashing, so nothing breaks on restart.
    tokenSecret = crypto.randomBytes(32).toString('hex');
    tokenSecretEphemeral = true;
  }

  return {
    appVersion: env.APP_VERSION || require('../package.json').version,
    bindHost: env.BIND_HOST || '127.0.0.1',
    bindPort: intEnv(env, 'BIND_PORT', 3000, 0, 65535),
    domain: (env.DOMAIN || '').trim(),
    dbPath: env.DB_PATH || path.join(baseDir, 'data', 'watch-ptt.db'),
    policyFile: env.POLICY_FILE || path.join(baseDir, '..', 'config', 'privacy-policy.md'),
    policyVersion: (env.POLICY_VERSION || '1.0').trim(),
    envFile: opts.envFile === undefined ? null : opts.envFile,
    tokenSecret,
    tokenSecretEphemeral,
    // Placeholders and short tokens disable the admin API (install.sh generates 64 hex chars)
    adminToken: adminTokenFrom(env.ADMIN_TOKEN),
    adminTokenRejected: Boolean(env.ADMIN_TOKEN) && !adminTokenFrom(env.ADMIN_TOKEN),
    dsgvoEnabled: boolEnv(env, 'DSGVO_ENABLED', true),
    debugMode: boolEnv(env, 'DEBUG_MODE', false),
    logLevel: env.LOG_LEVEL || 'debugLOG',
    logQuiet: false,
    opusBitrate: intEnv(env, 'OPUS_BITRATE', DEFAULT_OPUS_BITRATE, OPUS_BITRATE_MIN, OPUS_BITRATE_MAX),

    rateLimit: {
      windowMs: 15 * MINUTE,
      globalMax: intEnv(env, 'RATE_LIMIT_GLOBAL_MAX', 200, 1, 1000000),
      authMax: intEnv(env, 'RATE_LIMIT_AUTH_MAX', 20, 1, 1000000),
      // HTTPS fallback transport: own limiter, per authenticated radio session
      radioHttpWindowMs: 1000,
      radioHttpMax: 50,
      // Pairing poll (watch polls every pollIntervalMs for up to ttlMs): own
      // limiter per active pairing instead of the global per-IP limiter, so
      // several watches pairing behind one NAT do not lock that IP out.
      pairingPollWindowMs: 10 * 1000,
      pairingPollMax: 10,
    },

    bodyLimit: '16kb',

    tokens: {
      deviceInactivityMs: 30 * DAY, // sliding expiry
      lastUsedWriteIntervalMs: MINUTE, // write last_used_at_ms at most once a minute
    },

    pairing: {
      ttlMs: 5 * MINUTE,
      pollIntervalMs: 2000,
      maxFailures: 5,
      failureWindowMs: 10 * MINUTE,
      enrollTtlMs: 10 * MINUTE,
      maxActive: 10000,
      sweepIntervalMs: MINUTE,
    },

    radio: {
      protocol: 1,
      heartbeatMs: 15000,
      heartbeatTimeoutMs: 60000,
      authTimeoutMs: 10000,
      sweepIntervalMs: 5000,
      maxGroupsPerSession: 4,
      maxCallsPerSession: 8,
      maxSessionsPerUser: 3,
      maxFramesPerSecond: 100,
      // Control messages (JSON) per session: token bucket. Legitimate clients
      // send a handful per PTT press; a reconnect re-sends at most ~15 messages.
      maxControlPerSecond: 20,
      controlBurst: 40,
      // tx_start that opens a transmission (stored as TX event, fanned out as rx_start)
      maxTxStartPerSecond: 5,
      txStartBurst: 10,
      // Persistent overrun: close the session (4400) after this many dropped
      // control messages within the window.
      controlOverrunCloseAfter: 200,
      controlOverrunWindowMs: 10 * 1000,
      pairKeyIdleMs: 60 * MINUTE,
      // keyId of a deleted pair key is remembered this long (next key = keyId + 1)
      pairKeyIdRetentionMs: DAY,
      dbTouchIntervalMs: MINUTE,
      wsMaxPayload: 64 * 1024,
      wsMaxBufferedBytes: 1024 * 1024,
    },

    httpTransport: {
      pollTimeoutMs: 25000,
      maxResponseBytes: 256 * 1024,
      bufferMs: 10000,
      bufferRecords: 2000,
      maxUpBytes: 64 * 1024,
      idleTimeoutMs: 60000, // session ends without a downstream call for 60 s
      closedGraceMs: 30000, // closed sessions keep undelivered records (e.g. 'kicked') this long
      sweepIntervalMs: 5000,
    },

    dsgvo: {
      schedulerIntervalMs: DAY,
      // First automatic cleanup after a start when the last one is overdue
      // (or unknown); otherwise the next run is due 24 h after the last one.
      initialDelayMs: MINUTE,
    },
  };
}

module.exports = { loadConfig, MINUTE, HOUR, DAY, OPUS_BITRATE_MIN, OPUS_BITRATE_MAX };
