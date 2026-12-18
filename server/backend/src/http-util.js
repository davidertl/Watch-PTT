'use strict';

/** Success response: { ok: true, data } */
function ok(res, data = {}) {
  return res.json({ ok: true, data });
}

/** Error response: { ok: false, error, message? } */
function fail(res, status, error, message) {
  const body = { ok: false, error };
  if (message) body.message = message;
  return res.status(status).json(body);
}

/** Extract a Bearer token from the Authorization header. */
function bearerToken(req) {
  const h = req.get('authorization') || '';
  const m = /^Bearer\s+(\S+)\s*$/i.exec(h);
  return m ? m[1] : null;
}

function isLoopbackAddress(ip) {
  if (!ip) return false;
  const s = String(ip);
  return s === '::1' || s.startsWith('127.') || s.startsWith('::ffff:127.');
}

module.exports = { ok, fail, bearerToken, isLoopbackAddress };
