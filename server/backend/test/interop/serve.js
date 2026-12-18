'use strict';

/**
 * Starts the real Watch-PTT backend for the cross-language interoperability
 * tests (Kotlin :core InteropE2ETest, Swift WatchPTTKit InteropE2ETests):
 * ephemeral port on 127.0.0.1, temporary database and policy file, random
 * admin token, DSGVO mode off (plain HTTP over loopback), generous HTTP rate
 * limits and a short HTTPS fallback poll timeout.
 *
 * Prints exactly one JSON line to stdout once the server listens:
 *   { "url": "http://127.0.0.1:<port>", "wsUrl": "ws://127.0.0.1:<port>/v1/radio",
 *     "adminToken": "...", "policyVersion": "1.0", "pollTimeoutMs": 500,
 *     "envFile": "<tmp>/.env" }
 * envFile holds POLICY_VERSION: a test may rewrite it and call
 * POST /admin/reload to publish a new policy version (and restore it after).
 * Runs until stdin is closed (the test process ended) or SIGTERM/SIGINT, then
 * removes the temporary directory.
 *
 * Not part of `npm test` (the file name does not end in .test.js).
 * Environment: INTEROP_POLL_TIMEOUT_MS (default 500), INTEROP_LOG=1 (server
 * log on stderr).
 */

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { loadConfig } = require('../../src/config');
const { createApp } = require('../../src/app');

async function main() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wptt-interop-'));
  const policyFile = path.join(dir, 'privacy-policy.md');
  fs.writeFileSync(policyFile, '# Interop\n\nTest policy for interoperability tests.\n');
  const envFile = path.join(dir, '.env');
  fs.writeFileSync(envFile, 'POLICY_VERSION=1.0\n');
  const adminToken = crypto.randomBytes(24).toString('hex');

  const config = loadConfig(
    {
      ADMIN_TOKEN: adminToken,
      TOKEN_SECRET: crypto.randomBytes(32).toString('hex'),
      DB_PATH: path.join(dir, 'interop.db'),
      POLICY_FILE: policyFile,
      POLICY_VERSION: '1.0',
      DSGVO_ENABLED: 'false',
      LOG_LEVEL: 'minimalLOG',
    },
    { envFile }
  );
  config.logQuiet = process.env.INTEROP_LOG !== '1';
  config.rateLimit.globalMax = 1000000;
  config.rateLimit.authMax = 1000000;
  const pollTimeoutMs = Number(process.env.INTEROP_POLL_TIMEOUT_MS || 500);
  if (Number.isInteger(pollTimeoutMs) && pollTimeoutMs > 0) config.httpTransport.pollTimeoutMs = pollTimeoutMs;

  const backend = createApp(config);
  const addr = await backend.listen(0, '127.0.0.1');
  const url = `http://127.0.0.1:${addr.port}`;

  let stopping = false;
  async function stop(code) {
    if (stopping) return;
    stopping = true;
    try {
      await backend.close();
    } catch (err) {
      process.stderr.write(`[interop] close failed: ${err && err.message}\n`);
    }
    fs.rmSync(dir, { recursive: true, force: true });
    process.exit(code);
  }

  process.on('SIGTERM', () => stop(0));
  process.on('SIGINT', () => stop(0));
  // The parent test closes our stdin (or dies): shut down.
  process.stdin.on('end', () => stop(0));
  process.stdin.on('error', () => stop(0));
  process.stdin.resume();

  process.stdout.write(
    JSON.stringify({
      url,
      wsUrl: `ws://127.0.0.1:${addr.port}/v1/radio`,
      adminToken,
      policyVersion: config.policyVersion,
      pollTimeoutMs: config.httpTransport.pollTimeoutMs,
      envFile,
    }) + '\n'
  );
}

main().catch((err) => {
  process.stderr.write(`[interop] startup failed: ${err && err.stack ? err.stack : err}\n`);
  process.exit(1);
});
