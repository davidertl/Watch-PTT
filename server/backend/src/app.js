'use strict';

const http = require('http');
const logger = require('./logger');
const { log } = logger;
const { initDb } = require('./db');
const { createUsersStore } = require('./users');
const { createInvitesStore } = require('./invites');
const { createDevicesStore } = require('./devices');
const { createPairing } = require('./pairing');
const { createPolicy } = require('./policy');
const { createDsgvo } = require('./dsgvo');
const { createTxLog } = require('./txlog');
const { createRadio } = require('./radio');
const { createWsTransport } = require('./ws-transport');
const { createHttpTransport } = require('./http-transport');
const { createHttpApp } = require('./http');
const { createAdminRouter } = require('./admin');
const { isLoopbackAddress } = require('./http-util');

const RADIO_WS_PATH = '/v1/radio';

function rejectUpgrade(socket, status, statusText, error) {
  const bodyText = JSON.stringify({ ok: false, error });
  try {
    socket.write(
      `HTTP/1.1 ${status} ${statusText}\r\n` +
        'Connection: close\r\n' +
        'Content-Type: application/json; charset=utf-8\r\n' +
        `Content-Length: ${Buffer.byteLength(bodyText)}\r\n\r\n` +
        bodyText
    );
  } catch {
    /* ignore */
  }
  socket.destroy();
}

/**
 * Build the complete backend (database, stores, radio relay, transports,
 * REST API). Used by index.js and the tests.
 *
 * @param {object} config  see config.js
 * @param {{ now?: () => number }} [opts]  injectable clock (tests)
 */
function createApp(config, { now = Date.now } = {}) {
  logger.configure({ level: config.logLevel, quiet: config.logQuiet });
  if (config.tokenSecretEphemeral) {
    log('http', 'minimalLOG', '[WARN] TOKEN_SECRET not set - using an ephemeral random secret');
  }
  if (config.adminTokenRejected) {
    log('admin', 'minimalLOG', '[WARN] ADMIN_TOKEN is a placeholder or shorter than 32 characters - admin API disabled');
  } else if (!config.adminToken) {
    log('admin', 'minimalLOG', '[WARN] ADMIN_TOKEN not set - admin API disabled');
  }

  const db = initDb(config.dbPath);

  const users = createUsersStore(db, { now });
  const invites = createInvitesStore(db, { now });
  const devices = createDevicesStore(db, {
    now,
    inactivityMs: config.tokens.deviceInactivityMs,
    touchIntervalMs: config.tokens.lastUsedWriteIntervalMs,
  });
  const pairing = createPairing({ now, ...config.pairing });
  const policy = createPolicy({ file: config.policyFile, version: config.policyVersion, envFile: config.envFile });
  const txlog = createTxLog(db, { now });

  let radio = null;
  const dsgvo = createDsgvo({
    db,
    now,
    dsgvoEnabled: config.dsgvoEnabled,
    debugMode: config.debugMode,
    deviceInactivityMs: config.tokens.deviceInactivityMs,
    schedulerIntervalMs: config.dsgvo.schedulerIntervalMs,
    initialDelayMs: config.dsgvo.initialDelayMs,
    activeSessionIds: () => (radio ? radio.activeDbIds() : new Set()),
  });

  const getAudioProfile = () => ({
    codec: 'opus',
    sampleRate: 48000,
    channels: 1,
    frameMs: 20,
    bitrate: config.opusBitrate,
  });

  radio = createRadio({
    db,
    devices,
    dsgvo,
    policy,
    txlog,
    config,
    now,
    tokenSecret: config.tokenSecret,
    getAudioProfile,
  });

  /**
   * Account operations shared by the REST API and the admin API. Every path
   * that removes access also withdraws what the user/device issued earlier:
   * enroll codes and pairing approvals (pairing), unused invites (ban, delete).
   */
  const services = {
    deleteAccount(userId, kickReason = 'deleted') {
      const kicked = radio.kickUser(userId, kickReason);
      pairing.removeUser(userId);
      const result = dsgvo.deleteUser(userId);
      radio.forgetUser(userId);
      return { ...result, kicked };
    },
    ban(userRow, reason) {
      // Enroll codes/pairings of a banned user are refused at enroll/poll time
      // with 'banned' (isBanned check), so they need not be purged here.
      const { invitesRevoked } = dsgvo.banUser(userRow.id, userRow.call_number, reason);
      const kicked = radio.kickUser(userRow.id, 'banned');
      return { kicked, invitesRevoked };
    },
    deleteAndBan(userRow, reason) {
      dsgvo.banUser(userRow.id, userRow.call_number, reason || 'data deletion');
      const kicked = radio.kickUser(userRow.id, 'banned');
      pairing.removeUser(userRow.id);
      const result = dsgvo.deleteUser(userRow.id);
      radio.forgetUser(userRow.id);
      return { ...result, banned: true, kicked };
    },
    /** Revoke one device: token, radio session, its enroll codes and pairing approvals. */
    revokeDevice(deviceId) {
      const revoked = devices.revoke(deviceId);
      pairing.removeDevice(deviceId);
      const kicked = radio.kickDevice(deviceId, 'revoked');
      return { revoked, kicked };
    },
    revokeAllDevices(userId) {
      const ids = devices.revokeAllForUser(userId);
      pairing.removeUser(userId);
      let kicked = 0;
      for (const id of ids) kicked += radio.kickDevice(id, 'revoked');
      return { revoked: ids.length, kicked };
    },
  };

  const wsTransport = createWsTransport({ radio, config });
  const httpTransport = createHttpTransport({ radio, config, now });
  const adminRouter = createAdminRouter({ config, users, invites, dsgvo, policy, radio, txlog, services });

  const app = createHttpApp({
    db,
    config,
    users,
    invites,
    devices,
    pairing,
    policy,
    dsgvo,
    radio,
    httpTransport,
    adminRouter,
    services,
    getAudioProfile,
  });

  const server = http.createServer(app);

  // Own domain origin may be accepted on WebSocket upgrades (KRT behaviour:
  // some native WebSocket stacks send it). Any other Origin = browser = rejected.
  const ownOrigin = config.domain ? `https://${config.domain}` : null;

  // Route WebSocket upgrades. DSGVO HTTPS enforcement: Express trust proxy does
  // not apply to upgrades, so the raw X-Forwarded-Proto header is checked, and
  // only trusted when the connection comes from loopback (Traefik).
  server.on('upgrade', (req, socket, head) => {
    try {
      const remoteAddr = req.socket.remoteAddress || '';
      if (dsgvo.isEnabled()) {
        const proto = isLoopbackAddress(remoteAddr)
          ? String(req.headers['x-forwarded-proto'] || 'http').split(',')[0].trim()
          : 'http';
        if (proto !== 'https') {
          log('http', 'attackLOG', `DSGVO: rejected WS upgrade (not HTTPS) from ${remoteAddr}`);
          return rejectUpgrade(socket, 403, 'Forbidden', 'https_required');
        }
      }
      const origin = req.headers.origin;
      if (origin && origin !== ownOrigin) {
        log('http', 'attackLOG', `Rejected WebSocket with browser Origin: ${origin}`);
        return rejectUpgrade(socket, 403, 'Forbidden', 'forbidden');
      }
      let pathname;
      try {
        pathname = new URL(req.url, 'http://localhost').pathname;
      } catch {
        return rejectUpgrade(socket, 400, 'Bad Request', 'bad_request'); // malformed request target
      }
      if (pathname !== RADIO_WS_PATH) return rejectUpgrade(socket, 404, 'Not Found', 'not_found');
      return wsTransport.handleUpgrade(req, socket, head);
    } catch (err) {
      log('http', 'minimalLOG', 'WebSocket upgrade error:', err.message);
      return rejectUpgrade(socket, 500, 'Internal Server Error', 'server_error');
    }
  });

  const timers = [];
  function startTimers() {
    timers.push(setInterval(() => radio.sweep(), config.radio.sweepIntervalMs));
    timers.push(setInterval(() => httpTransport.sweep(), config.httpTransport.sweepIntervalMs));
    timers.push(setInterval(() => pairing.sweep(), config.pairing.sweepIntervalMs));
    for (const t of timers) t.unref();
    dsgvo.startScheduler();
  }

  function listen(port = config.bindPort, host = config.bindHost) {
    return new Promise((resolve, reject) => {
      server.once('error', reject);
      server.listen(port, host, () => {
        server.off('error', reject);
        startTimers();
        const addr = server.address();
        log('http', 'minimalLOG', `Watch-PTT backend ${config.appVersion} listening on http://${addr.address}:${addr.port}`);
        resolve(addr);
      });
    });
  }

  let closed = false;
  async function close() {
    if (closed) return;
    closed = true;
    for (const t of timers) clearInterval(t);
    dsgvo.stopScheduler();
    radio.closeAll();
    httpTransport.closeAll();
    await wsTransport.close();
    await new Promise((resolve) => {
      server.close(() => resolve());
      server.closeAllConnections();
    });
    db.close();
  }

  return {
    app,
    server,
    db,
    users,
    invites,
    devices,
    pairing,
    policy,
    dsgvo,
    txlog,
    radio,
    httpTransport,
    services,
    listen,
    close,
  };
}

module.exports = { createApp, RADIO_WS_PATH };
