'use strict';

const { WebSocketServer, WebSocket } = require('ws');
const { log } = require('./logger');
const { CLOSE_AUTH, CLOSE_PROTOCOL } = require('./radio');

/**
 * WebSocket transport for the radio relay: wss://<domain>/v1/radio
 * Text frames carry JSON control messages, binary frames carry audio frames.
 */
function createWsTransport({ radio, config }) {
  const rc = config.radio;
  const wss = new WebSocketServer({
    noServer: true,
    maxPayload: rc.wsMaxPayload,
    perMessageDeflate: false,
    clientTracking: true,
  });

  wss.on('connection', (ws) => {
    let session = null;
    let authPending = true;

    const conn = {
      sendJson(obj) {
        if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
      },
      sendBinary(buf) {
        if (ws.readyState !== WebSocket.OPEN) return;
        // Backpressure: drop audio for receivers that cannot keep up
        if (ws.bufferedAmount > rc.wsMaxBufferedBytes) return;
        ws.send(buf, { binary: true });
      },
      close(code, reason) {
        if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) ws.close(code, reason);
      },
    };

    const authTimer = setTimeout(() => {
      if (authPending) {
        authPending = false;
        log('radio', 'attackLOG', 'WS auth timeout');
        ws.close(CLOSE_AUTH, 'auth_timeout');
      }
    }, rc.authTimeoutMs);

    ws.on('message', (data, isBinary) => {
      if (session) {
        if (isBinary) {
          radio.handleFrame(session, Buffer.isBuffer(data) ? data : Buffer.concat(data));
          return;
        }
        let msg;
        try {
          msg = JSON.parse(data.toString('utf8'));
        } catch {
          msg = null; // -> bad_message (rate limited like any control message)
        }
        radio.handleControl(session, msg);
        return;
      }

      if (!authPending) return; // auth failed / timed out; connection is closing

      // First message must be { type: 'auth', ... }
      let msg = null;
      if (!isBinary) {
        try {
          msg = JSON.parse(data.toString('utf8'));
        } catch {
          msg = null;
        }
      }
      if (!msg || typeof msg !== 'object' || msg.type !== 'auth') {
        authPending = false;
        clearTimeout(authTimer);
        ws.close(CLOSE_PROTOCOL, 'auth_expected');
        return;
      }
      authPending = false;
      clearTimeout(authTimer);
      const result = radio.openSession({ token: msg.token, client: msg.client, transport: 'ws', conn });
      if (!result.ok) {
        conn.sendJson({ type: 'auth_error', reason: result.reason });
        ws.close(CLOSE_AUTH, result.reason);
        return;
      }
      session = result.session;
      conn.sendJson(result.authOk);
      radio.activate(session);
    });

    ws.on('close', () => {
      clearTimeout(authTimer);
      authPending = false;
      if (session) radio.disconnect(session);
    });

    ws.on('error', (err) => {
      log('radio', 'debugLOG', 'WS error:', err.message);
    });
  });

  function handleUpgrade(req, socket, head) {
    wss.handleUpgrade(req, socket, head, (ws) => {
      wss.emit('connection', ws, req);
    });
  }

  function close() {
    for (const ws of wss.clients) {
      try {
        ws.terminate();
      } catch {
        /* ignore */
      }
    }
    return new Promise((resolve) => wss.close(() => resolve()));
  }

  return { handleUpgrade, close, wss };
}

module.exports = { createWsTransport };
