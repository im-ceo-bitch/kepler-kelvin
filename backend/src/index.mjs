const reply = (body, status = 200, extraHeaders = {}) => Response.json(body, {
  status,
  headers: {
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
    ...extraHeaders
  }
});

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

const landingHtml = `<!DOCTYPE html>
<html lang="ru">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Kelvin — Персональный ИИ-ассистент</title>
    <style>
        body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #0b0f19; color: #f3f4f6; margin: 0; padding: 40px; display: flex; flex-direction: column; align-items: center; justify-content: center; min-height: 100vh; text-align: center; }
        h1 { font-size: 2.5rem; margin-bottom: 10px; background: linear-gradient(90deg, #60a5fa, #c084fc); -webkit-background-clip: text; -webkit-text-fill-color: transparent; }
        p { color: #9ca3af; max-width: 600px; line-height: 1.6; margin-bottom: 30px; }
        .btn { background: #3b82f6; color: white; padding: 12px 24px; border-radius: 8px; text-decoration: none; font-weight: 600; transition: background 0.2s; display: inline-block; margin: 5px; }
        .btn:hover { background: #2563eb; }
        .card { background: rgba(255, 255, 255, 0.03); border: 1px solid rgba(255, 255, 255, 0.08); padding: 30px; border-radius: 12px; max-width: 600px; width: 100%; box-sizing: border-box; }
    </style>
</head>
<body>
    <div class="card">
        <h1>Kelvin</h1>
        <p>Спокойный, точный, по делу персональный ИИ-ассистент. Интегрированная экосистема управления коммуникациями и нативных вычислений.</p>
        <a href="https://api.kelvin.ac/health" class="btn">Проверить API Health</a>
        <a href="https://github.com/im-ceo-bitch/kepler-kelvin" class="btn" style="background: #1f2937;">GitHub Repository</a>
    </div>
</body>
</html>`;

export default {
  async fetch(req, env, ctx) {
    const url = new URL(req.url);
    const host = url.hostname;
    const path = url.pathname;

    try {
      if (host === 'kelvin.ac' || (!host.startsWith('api.') && path === '/')) {
        return new Response(landingHtml, {
          status: 200,
          headers: {
            'Content-Type': 'text/html; charset=UTF-8',
            'Cache-Control': 'public, max-age=3600'
          }
        });
      }

      if (path === '/health' && req.method === 'GET') {
        return reply({ service: 'kelvin-control-plane', version: 2, status: 'operational', timestamp: Date.now() });
      }

      if (env.RATE_LIMITER) {
        const clientIP = req.headers.get('CF-Connecting-IP') ?? 'unknown';
        const limitResult = await env.RATE_LIMITER.limit({ key: 'source:' + clientIP });
        if (!limitResult.success) {
          return reply({ error: 'rate_limited' }, 429);
        }
      }

      if (path === '/v1/admin/accounts' && req.method === 'POST') {
        if (!await equalSecret(bearer(req), env.PROVISION_TOKEN)) {
          return reply({ error: 'unauthorized' }, 401);
        }
        const id = crypto.randomUUID(), secret = token(), now = Date.now(), expiry = now + 30 * 86400000;
        await env.DB.batch([
          env.DB.prepare('INSERT INTO accounts (id, created_at) VALUES (?, ?)').bind(id, now),
          env.DB.prepare('INSERT INTO sessions (token_hash, account_id, expires_at) VALUES (?, ?, ?)').bind(await digest(secret), id, expiry),
          env.DB.prepare('INSERT INTO account_audit (id, account_id, action, created_at) VALUES (?, ?, ?, ?)').bind(crypto.randomUUID(), id, 'provisioned', now)
        ]);
        return reply({ accountId: id, sessionToken: secret, expiresAt: expiry }, 201);
      }

      if (['/v1/account', '/v1/session', '/v1/devices', '/v1/tasks', '/v1/pairing'].some(p => path.startsWith(p))) {
        const secret = bearer(req);
        if (!secret) return reply({ error: 'unauthorized' }, 401);
        const hash = await digest(secret);
        const session = await env.DB.prepare('SELECT account_id, expires_at FROM sessions WHERE token_hash = ? AND expires_at > ?').bind(hash, Date.now()).first();
        if (!session) return reply({ error: 'unauthorized' }, 401);

        if (env.RATE_LIMITER) {
          const accountLimit = await env.RATE_LIMITER.limit({ key: 'account:' + session.account_id });
          if (!accountLimit.success) return reply({ error: 'rate_limited' }, 429);
        }

        if (path === '/v1/account' && req.method === 'GET') {
          return reply({ accountId: session.account_id, expiresAt: session.expires_at });
        }
        if (path === '/v1/session' && req.method === 'DELETE') {
          await env.DB.batch([
            env.DB.prepare('DELETE FROM sessions WHERE token_hash = ?').bind(hash),
            env.DB.prepare('INSERT INTO account_audit (id, account_id, action, created_at) VALUES (?, ?, ?, ?)').bind(crypto.randomUUID(), session.account_id, 'session_revoked', Date.now())
          ]);
          return reply({ revoked: true });
        }
        if (path === '/v1/account' && req.method === 'DELETE') {
          await env.DB.batch([
            env.DB.prepare('DELETE FROM sessions WHERE account_id = ?').bind(session.account_id),
            env.DB.prepare('DELETE FROM account_audit WHERE account_id = ?').bind(session.account_id),
            env.DB.prepare('DELETE FROM accounts WHERE id = ?').bind(session.account_id)
          ]);
          return reply({ deleted: true });
        }

        if (path === '/v1/devices' && req.method === 'GET') {
          return reply({ devices: [] });
        }
        if (path === '/v1/tasks' && req.method === 'GET') {
          return reply({ tasks: [] });
        }
      }

      return reply({ error: 'not_found' }, 404);
    } catch (err) {
      return reply({ error: 'service_unavailable', details: err.message }, 503);
    }
  }
};
