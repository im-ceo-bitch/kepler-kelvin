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

function telegramConfigured(env) {
  return /^[0-9]{5,20}:[A-Za-z0-9_-]{20,120}$/.test(env.TELEGRAM_BOT_TOKEN ?? '') && /^[A-Za-z0-9_]{5,32}$/.test(env.TELEGRAM_BOT_USERNAME ?? '') && /^[a-f0-9]{64}$/.test(env.TELEGRAM_WEBHOOK_SECRET ?? '');
}
async function telegramSend(env, chat, text) {
  const res = await fetch('https://api.telegram.org/bot' + env.TELEGRAM_BOT_TOKEN + '/sendMessage', {method:'POST', redirect:'error', headers:{'Content-Type':'application/json'},body:JSON.stringify({chat_id:chat,text,link_preview_options:{is_disabled:true}})});
  if (!res.ok || !(await res.json()).ok) throw new Error('telegram_send_failed');
}
async function telegramWebhook(req, env) {
  if (!telegramConfigured(env)) return json({error:'not_configured'},503);
  if (req.method !== 'POST') return json({error:'method_not_allowed'},405);
  if (!await equalSecret(req.headers.get('X-Telegram-Bot-Api-Secret-Token'),env.TELEGRAM_WEBHOOK_SECRET)) return json({error:'unauthorized'},401);
  const reader = req.body?.getReader(); if (!reader) return json({error:'invalid_request'},400);
  const chunks = []; let size = 0;
  for (;;) { const {done,value} = await reader.read(); if (done) break; size += value.byteLength; if (size > 65536) { await reader.cancel(); return json({error:'invalid_request'},400); } chunks.push(value); }
  const bytes = new Uint8Array(size); let pos = 0; for (const c of chunks) { bytes.set(c,pos); pos += c.length; }
  let update; try { update = JSON.parse(new TextDecoder().decode(bytes)); } catch { return json({error:'invalid_request'},400); }
  const m = update?.message;
  if (m?.chat?.type !== 'private' || !Number.isSafeInteger(m.chat.id) || m.chat.id <= 0 || m.from?.id !== m.chat.id || m.from?.is_bot !== false) return json({ok:true});
  const chat = String(m.chat.id); if (!(await env.RATE_LIMITER.limit({key:'telegram:' + chat})).success) return json({ok:true});
  const challenge = /^\/start ([a-f0-9]{64})$/.exec(m.text ?? '')?.[1];
  if (challenge) {
    const hash = await digest(challenge), now = Date.now();
    // One INSERT SELECT makes concurrent replay safe; neither account nor chat can be silently rebound.
    await env.DB.prepare('INSERT OR IGNORE INTO telegram_links (account_id,chat_id,linked_at) SELECT account_id,?,? FROM telegram_pair_codes WHERE code_hash=? AND expires_at>?').bind(chat,now,hash,now).run();
    const linked = await env.DB.prepare('SELECT l.account_id FROM telegram_links l JOIN telegram_pair_codes p ON p.account_id=l.account_id WHERE p.code_hash=? AND l.chat_id=? AND p.expires_at>?').bind(hash,chat,now).first();
    if (linked) { await env.DB.prepare('DELETE FROM telegram_pair_codes WHERE account_id=?').bind(linked.account_id).run(); await telegramSend(env,chat,'Your Kelvin account is linked. The official bot does not have access to your Vault. Message execution requires a connected runtime.'); }
    else await telegramSend(env,chat,'This pairing is expired or unavailable. Open Kelvin to create a new link.');
  } else if (typeof m.text === 'string' && m.text === '/status') {
    const linked = await env.DB.prepare('SELECT account_id FROM telegram_links WHERE chat_id=?').bind(chat).first();
    await telegramSend(env,chat,linked ? 'Your account is linked. No message execution runtime is available yet.' : 'Open Kelvin to connect your account.');
  }
  return json({ok:true});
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
    if (path === '/v1/telegram/webhook') return await telegramWebhook(req,env);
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
    // Pair exchange accepts only a one-use code. A scoped business bearer is
    // never accepted by ordinary personal-account or Telegram endpoints.
    if (path === '/v1/business/exchange' && req.method === 'POST') {
      const code = bearer(req); if (!code) return json({error:'unauthorized'},401);
      const hash = await digest(code), now = Date.now(), secret = token(), child = await digest(secret);
      // Transactional INSERT SELECT + DELETE. Concurrent exchanges cannot mint two sessions.
      await env.DB.batch([
        env.DB.prepare('INSERT INTO business_sessions(token_hash,parent_hash,expires_at) SELECT ?,p.parent_hash,MIN(s.expires_at,?) FROM business_pair_codes p JOIN sessions s ON s.token_hash=p.parent_hash WHERE p.code_hash=? AND p.expires_at>? AND s.expires_at>?').bind(child,now+30*86400000,hash,now,now),
        env.DB.prepare('DELETE FROM business_pair_codes WHERE code_hash=?').bind(hash)
      ]);
      const result = await env.DB.prepare('SELECT s.account_id, b.expires_at FROM business_sessions b JOIN sessions s ON b.parent_hash=s.token_hash WHERE b.token_hash=? AND b.expires_at>? AND s.expires_at>?').bind(child,now,now).first();
      if (!result) return json({error:'unauthorized'},401);
      return json({accountId:result.account_id,expiresAt:result.expires_at,sessionToken:secret},201);
    }
    if (path === '/v1/business/session') {
      const secret = bearer(req); if (!secret) return json({error:'unauthorized'},401);
      const hash = await digest(secret), now = Date.now();
      const child = await env.DB.prepare('SELECT s.account_id,b.expires_at FROM business_sessions b JOIN sessions s ON b.parent_hash=s.token_hash WHERE b.token_hash=? AND b.expires_at>? AND s.expires_at>?').bind(hash,now,now).first();
      if (!child) return json({error:'unauthorized'},401);
      if (!(await env.RATE_LIMITER.limit({key:'account:'+child.account_id})).success) return json({error:'rate_limited'},429);
      if (req.method === 'GET') return json({accountId:child.account_id,expiresAt:child.expires_at});
      if (req.method === 'DELETE') { await env.DB.prepare('DELETE FROM business_sessions WHERE token_hash=?').bind(hash).run(); return json({revoked:true}); }
      return json({error:'method_not_allowed'},405);
    }
    if (!['/v1/account', '/v1/session', '/v1/telegram/pair', '/v1/telegram/link', '/v1/business/pair'].includes(path)) return json({error: 'not_found'}, 404);
    const secret = bearer(req); if (!secret) return json({error: 'unauthorized'}, 401);
    const hash = await digest(secret);
    const session = await env.DB.prepare('SELECT account_id,expires_at FROM sessions WHERE token_hash=? AND expires_at>?').bind(hash, Date.now()).first();
    if (!session) return json({error: 'unauthorized'}, 401);
    if (!(await env.RATE_LIMITER.limit({key: 'account:' + session.account_id})).success) return json({error: 'rate_limited'}, 429);
    if (path === '/v1/business/pair') {
      if (req.method === 'POST') {
        const code = token(), expiry = Math.min(Date.now()+300000,session.expires_at);
        await env.DB.batch([
          env.DB.prepare('DELETE FROM business_pair_codes WHERE parent_hash=? OR expires_at<=?').bind(hash,Date.now()),
          env.DB.prepare('INSERT INTO business_pair_codes(code_hash,parent_hash,expires_at) VALUES(?,?,?)').bind(await digest(code),hash,expiry)
        ]);
        return json({code,expiresAt:expiry},201);
      }
      if (req.method === 'DELETE') {
        await env.DB.batch([
          env.DB.prepare('DELETE FROM business_pair_codes WHERE parent_hash IN (SELECT token_hash FROM sessions WHERE account_id=?)').bind(session.account_id),
          env.DB.prepare('DELETE FROM business_sessions WHERE parent_hash IN (SELECT token_hash FROM sessions WHERE account_id=?)').bind(session.account_id)
        ]); return json({revoked:true});
      }
      return json({error:'method_not_allowed'},405);
    }
    if (path === '/v1/telegram/pair' || path === '/v1/telegram/link') {
      if (!telegramConfigured(env)) return json({error:'not_configured'},503);
      const account = session.account_id;
      if (path === '/v1/telegram/link' && req.method === 'GET') {
        const link = await env.DB.prepare('SELECT linked_at FROM telegram_links WHERE account_id=?').bind(account).first(); return json({linked:!!link});
      }
      if (path === '/v1/telegram/link' && req.method === 'DELETE') {
        await env.DB.batch([env.DB.prepare('DELETE FROM telegram_pair_codes WHERE account_id=?').bind(account),env.DB.prepare('DELETE FROM telegram_links WHERE account_id=?').bind(account)]); return json({linked:false});
      }
      if (path === '/v1/telegram/pair' && req.method === 'POST') {
        if (await env.DB.prepare('SELECT account_id FROM telegram_links WHERE account_id=?').bind(account).first()) return json({error:'already_linked'},409);
        const code = token(), expiry = Date.now() + 300000;
        await env.DB.batch([env.DB.prepare('DELETE FROM telegram_pair_codes WHERE account_id=? OR expires_at<=?').bind(account,Date.now()),env.DB.prepare('INSERT INTO telegram_pair_codes (code_hash,account_id,expires_at) VALUES (?,?,?)').bind(await digest(code),account,expiry)]);
        return json({url:'https://t.me/' + env.TELEGRAM_BOT_USERNAME + '?start=' + code,expiresAt:expiry},201);
      }
      return json({error:'method_not_allowed'},405);
    }
    if (path === '/v1/account' && req.method === 'GET') return json({accountId: session.account_id, expiresAt: session.expires_at});
    if (path === '/v1/session' && req.method === 'DELETE') {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM business_pair_codes WHERE parent_hash=?').bind(hash),
        env.DB.prepare('DELETE FROM business_sessions WHERE parent_hash=?').bind(hash),
        env.DB.prepare('DELETE FROM sessions WHERE token_hash=?').bind(hash),
        env.DB.prepare('INSERT INTO account_audit (id,account_id,action,created_at) VALUES (?,?,?,?)').bind(crypto.randomUUID(), session.account_id, 'session_revoked', Date.now())]);
      return json({revoked: true});
    }
    if (path === '/v1/account' && req.method === 'DELETE') {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM business_pair_codes WHERE parent_hash IN (SELECT token_hash FROM sessions WHERE account_id=?)').bind(session.account_id),
        env.DB.prepare('DELETE FROM business_sessions WHERE parent_hash IN (SELECT token_hash FROM sessions WHERE account_id=?)').bind(session.account_id),
        env.DB.prepare('DELETE FROM sessions WHERE account_id=?').bind(session.account_id),
        env.DB.prepare('DELETE FROM account_audit WHERE account_id=?').bind(session.account_id),
        env.DB.prepare('DELETE FROM telegram_pair_codes WHERE account_id=?').bind(session.account_id),
        env.DB.prepare('DELETE FROM telegram_links WHERE account_id=?').bind(session.account_id),
        env.DB.prepare('DELETE FROM accounts WHERE id=?').bind(session.account_id)]);
      return json({deleted: true});
    }
    return json({error: 'method_not_allowed'}, 405);
  } catch { return json({error: 'service_unavailable'}, 503); }
}
