// kelvin-backend — one Worker for the official site (kelvin.ac) and the app API (api.kelvin.ac).
// Routing is by hostname so the public site and the authorized API keep separate
// security and caching policies. The site is served from Workers Static Assets (env.ASSETS).
import {handleApi} from './api.mjs';

const SITE_HEADERS = {
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'strict-origin-when-cross-origin',
  'X-Frame-Options': 'SAMEORIGIN',
  'Permissions-Policy': 'camera=(), microphone=(), geolocation=()',
  'Strict-Transport-Security': 'max-age=31536000'
};

export function isApiHost(host, env) {
  return host === (env.API_HOST || 'api.kelvin.ac');
}

async function serveSite(req, env) {
  if (req.method !== 'GET' && req.method !== 'HEAD') return new Response('Method Not Allowed', {status: 405, headers: {Allow: 'GET, HEAD'}});
  const res = await env.ASSETS.fetch(req);
  const out = new Response(res.body, res);
  for (const [k, v] of Object.entries(SITE_HEADERS)) if (!out.headers.has(k)) out.headers.set(k, v);
  return out;
}

export default {
  async fetch(req, env) {
    const host = new URL(req.url).hostname;
    return isApiHost(host, env) ? handleApi(req, env) : serveSite(req, env);
  }
};
