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
  return {db, call, create, assets, env};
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
test('official Telegram pairing is scoped, one-use, metadata-only', async () => {
  const {db,call,create,env} = setup(), a = await create(), b = await create();
  assert.equal((await call('/v1/telegram/pair','POST',a.sessionToken)).status,503);
  env.TELEGRAM_BOT_TOKEN = '123456:' + 'a'.repeat(35); env.TELEGRAM_BOT_USERNAME = 'kelvin_test_bot'; env.TELEGRAM_WEBHOOK_SECRET = 'b'.repeat(64);
  const send = []; const original = globalThis.fetch; globalThis.fetch = async (url,options) => { assert.equal(new URL(url).hostname,'api.telegram.org'); send.push(JSON.parse(options.body)); return Response.json({ok:true}); };
  const webhook = (id,text,secret=env.TELEGRAM_WEBHOOK_SECRET,type='private') => worker.fetch(new Request('https://api.kelvin.ac/v1/telegram/webhook',{method:'POST',headers:{'X-Telegram-Bot-Api-Secret-Token':secret},body:JSON.stringify({message:{chat:{id,type},from:{id,is_bot:false},text}})}),env);
  try {
    assert.equal((await call('/v1/telegram/pair','POST')).status,401);
    const res = await call('/v1/telegram/pair','POST',a.sessionToken); assert.equal(res.status,201);
    const code = new URL((await res.json()).url).searchParams.get('start'); assert.equal(code.length,64);
    assert.notEqual(db.prepare('SELECT code_hash FROM telegram_pair_codes').get().code_hash,code);
    assert.equal((await webhook(101,'/start '+code,'c'.repeat(64))).status,401);
    await webhook(101,'/start '+code,env.TELEGRAM_WEBHOOK_SECRET,'group'); assert.equal(db.prepare('SELECT count(*) n FROM telegram_links').get().n,0);
    await webhook(101,'/start '+code); assert.equal((await (await call('/v1/telegram/link','GET',a.sessionToken)).json()).linked,true);
    assert.equal((await (await call('/v1/telegram/link','GET',b.sessionToken)).json()).linked,false);
    await webhook(102,'/start '+code); assert.equal(db.prepare('SELECT count(*) n FROM telegram_links').get().n,1);
    assert.equal(db.prepare('SELECT chat_id FROM telegram_links').get().chat_id,'101');
    assert.equal(db.prepare('SELECT count(*) n FROM telegram_pair_codes').get().n,0);
    await webhook(101,'sensitive message never stored'); assert.equal(JSON.stringify(db.prepare('SELECT * FROM telegram_links').all()).includes('sensitive'),false);
    assert.equal((await call('/v1/telegram/pair','POST',a.sessionToken)).status,409);
    await call('/v1/telegram/link','DELETE',a.sessionToken); assert.equal(db.prepare('SELECT count(*) n FROM telegram_links').get().n,0);
    assert.ok(send.length >= 2);
  } finally { globalThis.fetch = original; }
});
test('business pairing grants only account verification, cannot reuse or escalate', async () => {
  const {db,call,create}=setup(), a=await create(), b=await create();
  assert.equal((await call('/v1/business/pair','POST')).status,401);
  const issue=await call('/v1/business/pair','POST',a.sessionToken); assert.equal(issue.status,201);
  const {code,expiresAt}=await issue.json(); assert.match(code,/^[a-f0-9]{64}$/); assert.ok(expiresAt<=Date.now()+300000);
  assert.notEqual(db.prepare('SELECT code_hash FROM business_pair_codes').get().code_hash,code);
  const redeemed=await call('/v1/business/exchange','POST',code); assert.equal(redeemed.status,201);
  const child=await redeemed.json(); assert.equal(child.accountId,a.accountId); assert.notEqual(child.sessionToken,a.sessionToken);
  assert.equal((await call('/v1/business/exchange','POST',code)).status,401);
  assert.notEqual(db.prepare('SELECT token_hash FROM business_sessions').get().token_hash,child.sessionToken);
  assert.equal((await (await call('/v1/business/session','GET',child.sessionToken)).json()).accountId,a.accountId);
  for (const [path,method] of [['/v1/account','GET'],['/v1/account','DELETE'],['/v1/session','DELETE'],['/v1/telegram/pair','POST'],['/v1/business/pair','POST']]) assert.equal((await call(path,method,child.sessionToken)).status,401,path);
  assert.equal((await call('/v1/business/session','GET',b.sessionToken)).status,401);
  assert.equal((await call('/v1/business/pair','DELETE',b.sessionToken)).status,200);
  assert.equal((await call('/v1/business/session','GET',child.sessionToken)).status,200);
  assert.equal((await call('/v1/business/session','DELETE',child.sessionToken)).status,200);
  assert.equal((await call('/v1/business/session','GET',child.sessionToken)).status,401);
  assert.equal((await call('/v1/account','GET',a.sessionToken)).status,200);
});
test('business code expires and issuing a replacement invalidates the previous code', async () => {
  const {db,call,create}=setup(), a=await create();
  const issue=async()=> (await (await call('/v1/business/pair','POST',a.sessionToken)).json()).code;
  const old=await issue(), next=await issue(); assert.equal((await call('/v1/business/exchange','POST',old)).status,401);
  db.exec('UPDATE business_pair_codes SET expires_at=0'); assert.equal((await call('/v1/business/exchange','POST',next)).status,401);
  assert.equal(db.prepare('SELECT count(*) n FROM business_sessions').get().n,0);
});
test('revoking business links or parent sessions blocks both outstanding codes and child sessions', async () => {
  const {db,call,create}=setup(), a=await create();
  const issue=async()=> (await (await call('/v1/business/pair','POST',a.sessionToken)).json()).code;
  const exchange=async c=> (await (await call('/v1/business/exchange','POST',c)).json()).sessionToken;
  const child=await exchange(await issue()), pending=await issue();
  await call('/v1/business/pair','DELETE',a.sessionToken);
  assert.equal((await call('/v1/business/session','GET',child)).status,401);
  assert.equal((await call('/v1/business/exchange','POST',pending)).status,401);
  assert.equal((await call('/v1/account','GET',a.sessionToken)).status,200);
  const next=await exchange(await issue()), nextCode=await issue();
  await call('/v1/session','DELETE',a.sessionToken);
  assert.equal((await call('/v1/business/session','GET',next)).status,401);
  assert.equal((await call('/v1/business/exchange','POST',nextCode)).status,401);
  assert.equal(db.prepare('SELECT count(*) n FROM business_sessions').get().n,0);
});
test('business session expires with parent and deletion removes account links', async () => {
  const {db,call,create}=setup(), a=await create();
  const {code}=await (await call('/v1/business/pair','POST',a.sessionToken)).json();
  const child=await (await call('/v1/business/exchange','POST',code)).json();
  db.exec('UPDATE sessions SET expires_at=0'); assert.equal((await call('/v1/business/session','GET',child.sessionToken)).status,401);
  db.prepare('UPDATE sessions SET expires_at=?').run(Date.now()+60000);
  await call('/v1/account','DELETE',a.sessionToken);
  assert.equal(db.prepare('SELECT count(*) n FROM business_sessions').get().n,0);
  assert.equal((await call('/v1/business/session','GET',child.sessionToken)).status,401);
});
