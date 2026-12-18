'use strict';

const fs = require('fs');
const dotenv = require('dotenv');
const { log } = require('./logger');

const FALLBACK_TEXT = 'No privacy policy configured on this server.';

/**
 * Privacy policy text (Markdown, read from POLICY_FILE) and version
 * (POLICY_VERSION). reload() re-reads the file and, when the .env path is
 * known, the POLICY_VERSION entry of the .env file.
 */
function createPolicy({ file, version, envFile = null }) {
  let currentVersion = String(version || '1.0');
  let text = FALLBACK_TEXT;
  let loaded = false;

  function readText() {
    try {
      text = fs.readFileSync(file, 'utf8');
      loaded = true;
    } catch (err) {
      text = FALLBACK_TEXT;
      loaded = false;
      log('dsgvo', 'minimalLOG', 'Privacy policy file not readable:', file, err.code || err.message);
    }
  }

  function readVersionFromEnvFile() {
    if (!envFile) return;
    try {
      const parsed = dotenv.parse(fs.readFileSync(envFile));
      if (parsed.POLICY_VERSION && parsed.POLICY_VERSION.trim()) {
        currentVersion = parsed.POLICY_VERSION.trim();
      }
    } catch (err) {
      log('dsgvo', 'minimalLOG', 'Could not re-read POLICY_VERSION from', envFile, err.code || err.message);
    }
  }

  readText();

  return {
    getVersion: () => currentVersion,
    getText: () => text,
    isLoaded: () => loaded,
    /** Reload text (and version from .env when available). */
    reload() {
      readVersionFromEnvFile();
      readText();
      log('dsgvo', 'minimalLOG', `Privacy policy reloaded (version ${currentVersion}, loaded=${loaded})`);
      return { version: currentVersion, loaded, length: text.length };
    },
    /** Set the version directly (tests / admin tooling). */
    setVersion(v) {
      currentVersion = String(v);
    },
  };
}

module.exports = { createPolicy };
