// Kelvin native-app API (served on api.kelvin.ac).
// Implemented logic is the reviewed control-plane code from Kelvin/Backend/worker.mjs.
// Endpoints the app already calls but that have no server implementation yet answer
// 501 not_implemented — they are listed in docs/backend.md and never return fake data.
const json = (body, status = 200) => Response.json(body, {status, headers: {'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff'}});
const digest = async s => Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s))), b => b.toString(16).padStart(2, '0')).join('');
const token = () => Array.from(crypto.getRandomValues(new Uint8Array(32)), b => b.toString(16).padStart(2, '0')).join('');
const bearer = req => /^Bearer ([a-f0-9]{64})$/.exec(req.headers.get('Authorization') ?? '')?.[1];
async function equalSecret(a, b) {
  if (!a || !b || !/^[a-f0-9]{64}$/.test(b)) return false;
  const x = await digest(a), y = await digest(b);
  let difference = 0;
  for (let i = 0; i < x.length; i++) difference |= x.charCodeAt(i) ^ y.charCodeAt(i);
  return difference === 0;
}

export const SERVICE = 'kelvin-backend';
export const API_VERSION = 2;
// Called by the app today (Kelvin/Features/AccountView.swift) but not implemented server-side.
export const NOT_IMPLEMENTED = ['/v1/challenge', '/v1/apple/session', '/v1/me', '/v1/runtime'];

export async function handleApi(req, env) {
  const path = new URL(req.url).pathname;
  try {
    if (path === '/health') {
      if (req.method !== 'GET' && req.method !== 'HEAD') return json({error: 'method_not_allowed'}, 405);
      return json({service: SERVICE, version: API_VERSION, status: 'ok'});
    }
    if (!env.RATE_LIMITER || !(await env.RATE_LIMITER.limit({key: 'source:' + (req.headers.get('CF-Connecting-IP') ?? 'unknown')})).success) return json({error: 'rate_limited'}, 429);
    if (NOT_IMPLEMENTED.some(p => path === p || path.startsWith(p + '/'))) return json({error: 'not_implemented', path}, 501);
    if (path === '/v1/admin/accounts' && req.method === 'POST') {
      if (!await equalSecret(bearer(req), env.PROVISION_TOKEN)) return json({error: 'unauthorized'}, 401);
      const id = crypto.randomUUID(), secret = token(), now = Date.now(), expiry = now + 30 * 86400000;
      await env.DB.batch([
        env.DB.prepare('INSERT INTO accounts (id,created_at) VALUES (?,?)').bind(id, now),
        env.DB.prepare('INSERT INTO sessions (token_hash,account_id,expires_at) VALUES (?,?,?)').bind(await digest(secret), id, expiry),
        env.DB.prepare('INSERT INTO account_audit (id,account_id,action,created_at) VALUES (?,?,?,?)').bind(crypto.randomUUID(), id, 'provisioned', now)]);
      return json({accountId: id, sessionToken: secret, expiresAt: expiry}, 201);
    }
    if (!['/v1/account', '/v1/session'].includes(path)) return json({error: 'not_found'}, 404);
    const secret = bearer(req); if (!secret) return json({error: 'unauthorized'}, 401);
    const hash = await digest(secret);
    const session = await env.DB.prepare('SELECT account_id,expires_at FROM sessions WHERE token_hash=? AND expires_at>?').bind(hash, Date.now()).first();
    if (!session) return json({error: 'unauthorized'}, 401);
    if (!(await env.RATE_LIMITER.limit({key: 'account:' + session.account_id})).success) return json({error: 'rate_limited'}, 429);
    if (path === '/v1/account' && req.method === 'GET') return json({accountId: session.account_id, expiresAt: session.expires_at});
    if (path === '/v1/session' && req.method === 'DELETE') {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM sessions WHERE token_hash=?').bind(hash),
        env.DB.prepare('INSERT INTO account_audit (id,account_id,action,created_at) VALUES (?,?,?,?)').bind(crypto.randomUUID(), session.account_id, 'session_revoked', Date.now())]);
      return json({revoked: true});
    }
    if (path === '/v1/account' && req.method === 'DELETE') {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM sessions WHERE account_id=?').bind(session.account_id),
        env.DB.prepare('DELETE FROM account_audit WHERE account_id=?').bind(session.account_id),
        env.DB.prepare('DELETE FROM accounts WHERE id=?').bind(session.account_id)]);
      return json({deleted: true});
    }
    return json({error: 'method_not_allowed'}, 405);
  } catch { return json({error: 'service_unavailable'}, 503); }
}
