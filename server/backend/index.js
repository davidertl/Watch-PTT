'use strict';

/**
 * Watch-PTT backend entry point.
 * Configuration is read from .env next to this file (see .env.example).
 */
const path = require('path');

const ENV_FILE = path.join(__dirname, '.env');
require('dotenv').config({ path: ENV_FILE, quiet: true });

const { loadConfig } = require('./src/config');
const { createApp } = require('./src/app');

async function main() {
  const config = loadConfig(process.env, { baseDir: __dirname, envFile: ENV_FILE });
  const backend = createApp(config);
  await backend.listen();

  let stopping = false;
  const shutdown = async (signal) => {
    if (stopping) return;
    stopping = true;
    console.log(`[http] ${signal} received, shutting down`);
    try {
      await backend.close();
    } catch (err) {
      console.error('[http] Error during shutdown:', err);
    }
    process.exit(0);
  };
  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));
}

main().catch((err) => {
  console.error('[http] Fatal startup error:', err);
  process.exit(1);
});
