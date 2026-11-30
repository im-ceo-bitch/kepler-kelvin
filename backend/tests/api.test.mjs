import {test} from 'node:test'; import assert from 'node:assert/strict'; import {DatabaseSync} from 'node:sqlite'; import {readFileSync, readdirSync} from 'node:fs';
import worker from '../src/index.mjs';
const admin = 'a'.repeat(64);
function setup(allow = true) {
  const db = new DatabaseSync(':memory:');
  for (const f of readdirSync(new URL('../migrations/', import.meta.url)).filter(f => f.endsWith('.sql')).sort()) db.exec(readFileSync(new URL('../migrations/' + f, import.meta.url), 'utf8'));
  const DB = {prepare(sql) { return {bind(...a) { return {first: async () => db.prepare(sql).get(...a), run: async () => db.prepare(sql).run(...a)}; }}; },
    async batch(s) { db.exec('BEGIN'); try { for (const x of s) await x.run(); db.exec('COMMIT'); } catch (e) { db.exec('ROLLBACK'); throw e; } }};
  const assets = [];
  const env = {DB, PROVISION_TOKEN: admin, API_HOST: 'api.kelvin.ac', RATE_LIMITER: {limit: async () => ({success: allow})},
    ASSETS: {fetch: async r => { assets.push(r.url); return new Response('<html>site</html>', {headers: {'Content-Type': 'text/html'}}); }}};
  const call = (path, method = 'GET', key, host = 'api.kelvin.ac') => worker.fetch(new Request('https://' + host + path, {method, headers: key ? {Authorization: 'Bearer ' + key} : {}}), env);
  const create = async () => { const r = await call('/v1/admin/accounts', 'POST', admin); assert.equal(r.status, 201); return r.json(); };
  return {db, call, create, assets};
}
test('health', async () => { const r = await setup().call('/health'); assert.equal(r.status, 200); const j = await r.json(); assert.equal(j.service, 'kelvin-backend'); assert.ok(j.version >= 2); assert.equal(r.headers.get('Cache-Control'), 'no-store'); });
test('unauthorized provisioning and account', async () => { const {call} = setup(); assert.equal((await call('/v1/admin/accounts', 'POST', 'b'.repeat(64))).status, 401); assert.equal((await call('/v1/account')).status, 401); });
test('token stored hashed and scoped', async () => { const {db, call, create} = setup(), a = await create(), b = await create(); assert.notEqual(a.accountId, b.accountId); assert.equal((await (await call('/v1/account', 'GET', a.sessionToken)).json()).accountId, a.accountId); assert.notEqual(db.prepare('SELECT token_hash FROM sessions').get().token_hash, a.sessionToken); });
test('revoke and expiry', async () => { const {db, call, create} = setup(), a = await create(); assert.equal((await call('/v1/session', 'DELETE', a.sessionToken)).status, 200); assert.equal((await call('/v1/account', 'GET', a.sessionToken)).status, 401); const b = await create(); db.exec('UPDATE sessions SET expires_at=0'); assert.equal((await call('/v1/account', 'GET', b.sessionToken)).status, 401); });
test('delete only own account', async () => { const {db, call, create} = setup(), a = await create(), b = await create(); assert.equal((await call('/v1/account', 'DELETE', a.sessionToken)).status, 200); assert.equal((await call('/v1/account', 'GET', a.sessionToken)).status, 401); assert.equal((await call('/v1/account', 'GET', b.sessionToken)).status, 200); assert.equal(db.prepare('SELECT count(*) AS n FROM accounts').get().n, 1); });
test('rate limit blocks provisioning', async () => { const {call, db} = setup(false); assert.equal((await call('/v1/admin/accounts', 'POST', admin)).status, 429); assert.equal(db.prepare('SELECT count(*) AS n FROM accounts').get().n, 0); });
test('audit contains no bearer and is removed with account', async () => { const {call, create, db} = setup(), a = await create(); const rows = db.prepare('SELECT * FROM account_audit').all(); assert.equal(rows.length, 1); assert.equal(JSON.stringify(rows).includes(a.sessionToken), false); await call('/v1/account', 'DELETE', a.sessionToken); assert.equal(db.prepare('SELECT count(*) AS n FROM account_audit').get().n, 0); });
test('unimplemented app endpoints are explicit 501, never fake data', async () => { const {call} = setup(); for (const p of ['/v1/challenge', '/v1/apple/session', '/v1/me', '/v1/runtime/nodes', '/v1/runtime/jobs', '/v1/runtime/pair']) { const r = await call(p, 'POST'); assert.equal(r.status, 501, p); assert.equal((await r.json()).error, 'not_implemented'); } });
test('site host serves static assets, never the API', async () => { const {call, assets} = setup(); const r = await call('/', 'GET', null, 'kelvin.ac'); assert.equal(r.status, 200); assert.equal(await r.text(), '<html>site</html>'); assert.equal(r.headers.get('X-Content-Type-Options'), 'nosniff'); const h = await call('/health', 'GET', null, 'kelvin.ac'); assert.equal(await h.text(), '<html>site</html>'); assert.equal(assets.length, 2); assert.equal((await call('/', 'POST', null, 'kelvin.ac')).status, 405); });
test('api host never serves site assets', async () => { const {call, assets} = setup(); assert.equal((await call('/')).status, 404); assert.equal(assets.length, 0); });
test('control-plane migration is additive and cascades on account deletion', async () => {
  const {db, call, create} = setup(), a = await create();
  db.exec('PRAGMA foreign_keys=ON');
  db.prepare("INSERT INTO devices (id,account_id,kind,name,created_at) VALUES ('d1',?,'macos','Mac',1)").run(a.accountId);
  db.prepare("INSERT INTO tasks (id,account_id,target_device_id,status,kind,created_at,updated_at) VALUES ('t1',?,'d1','queued','openclaw',1,1)").run(a.accountId);
  await call('/v1/account', 'DELETE', a.sessionToken);
  assert.equal(db.prepare('SELECT count(*) AS n FROM devices').get().n, 0);
  assert.equal(db.prepare('SELECT count(*) AS n FROM tasks').get().n, 0);
});
