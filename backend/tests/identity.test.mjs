import {test} from 'node:test';import assert from 'node:assert/strict';import worker,{validSnapshot} from '../src/index.mjs';
const snapshot={version:1,workspaces:[{id:'b1913815-6761-43a5-b81e-a205217d685e',name:'Personal'}],records:[],conversations:[],preferences:{language:'ru',accent:'Black',appearance:'System',useMemory:false,useHistory:false}};
test('accepts text-only snapshot',()=>assert.ok(validSnapshot(snapshot)));
test('rejects binary/unknown properties',()=>assert.equal(validSnapshot({...snapshot,files:['base64']}),false));
test('rejects private archive',()=>assert.equal(validSnapshot({...snapshot,conversations:[{id:crypto.randomUUID(),workspaceID:snapshot.workspaces[0].id,title:'Private',messages:[],localOnly:true}]}),false));
test('anonymous cannot read another account',async()=>{const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/identity/snapshot'),{});assert.equal(r.status,401)});
test('bad JSON rejected',async()=>{const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/identity/google/start',{method:'POST',headers:{'content-type':'application/json'},body:'bad'}),{});assert.equal(r.status,400)});
import {DatabaseSync} from 'node:sqlite';
import {readFileSync} from 'node:fs';
function fixture(){const db=new DatabaseSync(':memory:');db.exec('PRAGMA foreign_keys=ON;');db.exec(readFileSync(new URL('../migrations/0001_kelvin_identity.sql',import.meta.url),'utf8'));db.exec(readFileSync(new URL('../migrations/0003_kelvin_vault_cloud.sql',import.meta.url),'utf8'));db.exec(readFileSync(new URL('../migrations/0004_kelvin_spyder_identity.sql',import.meta.url),'utf8'));db.exec(readFileSync(new URL('../migrations/0005_kelvin_session_security.sql',import.meta.url),'utf8'));db.exec(readFileSync(new URL('../migrations/0007_kelvin_session_metadata.sql',import.meta.url),'utf8'));db.exec(readFileSync(new URL('../migrations/0009_kelvin_snapshot_delta.sql',import.meta.url),'utf8'));const bind=(sql,args=[])=>({bind:(...a)=>bind(sql,a),async first(){return db.prepare(sql).get(...args)??null},async all(){return {results:db.prepare(sql).all(...args)}},async run(){return {meta:{changes:Number(db.prepare(sql).run(...args).changes)}}}});const env={DB:{prepare:sql=>bind(sql),async batch(stmts){db.exec('BEGIN');try{const result=[];for(const s of stmts)result.push(await s.run());db.exec('COMMIT');return result}catch(e){db.exec('ROLLBACK');throw e}}},KELVIN_DATA_KEY:Buffer.alloc(32,7).toString('base64url')};return {db,env}}
const hashToken=async t=>Buffer.from(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(t))).toString('base64url');
async function account(db,provider,subject){const id=crypto.randomUUID(),token=Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url');db.prepare('INSERT INTO kelvin_identity_users VALUES(?,?,?,?,?)').run(id,provider,subject,null,Math.floor(Date.now()/1000));db.prepare('INSERT INTO kelvin_identity_sessions VALUES(?,?,?)').run(await hashToken(token),id,Math.floor(Date.now()/1000)+600);db.prepare("INSERT INTO kelvin_session_security(digest,public_id,method,issued_at) VALUES(?,?,?,?)").run(await hashToken(token),crypto.randomUUID(),provider,Math.floor(Date.now()/1000));return {id,token}}
function req(path,token,method='GET',body,headers={}){return new Request('https://api.kelvin.ac/v1/identity/'+path,{method,headers:{...(token?{Authorization:'Bearer '+token}:{}),...(body?{'Content-Type':'application/json'}:{}),...headers},...(body?{body:JSON.stringify(body)}:{})})}
test('D1 round-trip, account isolation, encryption, revision CAS, logout',async()=>{const {db,env}=fixture(),a=await account(db,'google','a'),b=await account(db,'apple','b');let r=await worker.fetch(req('snapshot',a.token),env);assert.deepEqual(await r.json(),{revision:'0',snapshot:null});const sample={...snapshot,conversations:[{id:crypto.randomUUID(),workspaceID:snapshot.workspaces[0].id,title:'Private text in normal chat',messages:[{id:crypto.randomUUID(),role:'user',text:'Привет! My account text',date:1,attachments:[{id:crypto.randomUUID(),name:'photo.jpg',byteCount:123,type:'public.jpeg',sha256:Buffer.alloc(32,0).toString('base64url')}]}]}]};r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:sample}),env);assert.equal(r.status,200);const rev=(await r.json()).revision;assert.equal(db.prepare('SELECT payload FROM kelvin_identity_chunks').get().payload.includes('My account text'),false);r=await worker.fetch(req('snapshot',a.token),env);assert.deepEqual(await r.json(),{revision:rev,snapshot:sample});r=await worker.fetch(req('snapshot',b.token),env);assert.deepEqual(await r.json(),{revision:'0',snapshot:null});r=await worker.fetch(req('snapshot',a.token,'GET',undefined,{'X-Kelvin-Revision':rev}),env);assert.deepEqual(await r.json(),{revision:rev,snapshot:null,unchanged:true});r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot}),env);assert.equal(r.status,409);r=await worker.fetch(req('snapshot',a.token),env);assert.deepEqual((await r.json()).snapshot,sample);r=await worker.fetch(req('logout',a.token,'POST',{}),env);assert.equal(r.status,200);assert.equal((await worker.fetch(req('snapshot',a.token),env)).status,401);db.close()});
test('Apple JWT signature, nonce, replay and stable account identity',async()=>{const {db,env}=fixture();const key=await crypto.subtle.generateKey({name:'RSASSA-PKCS1-v1_5',modulusLength:2048,publicExponent:new Uint8Array([1,0,1]),hash:'SHA-256'},true,['sign','verify']);const jwk={...await crypto.subtle.exportKey('jwk',key.publicKey),kid:'test',alg:'RS256'};const real=globalThis.fetch;globalThis.fetch=async (u,opts)=>{if(opts.redirect==='error')throw new TypeError('Unsupported redirect mode');assert.equal(opts.redirect,'manual');assert.equal(u,'https://appleid.apple.com/auth/keys');return Response.json({keys:[jwk]})};try{const create=async()=>{const c=await (await worker.fetch(req('apple/challenge',null,'POST',{}),env)).json();const t=Math.floor(Date.now()/1000);const header=Buffer.from(JSON.stringify({alg:'RS256',kid:'test'})).toString('base64url');const payload=Buffer.from(JSON.stringify({iss:'https://appleid.apple.com',aud:'com.kelvin.ac',sub:'same-apple-user',iat:t,exp:t+300,nonce:c.nonce,email:'example@example.test',email_verified:true})).toString('base64url');const sig=Buffer.from(await crypto.subtle.sign('RSASSA-PKCS1-v1_5',key.privateKey,new TextEncoder().encode(header+'.'+payload))).toString('base64url');return {id:c.id,token:header+'.'+payload+'.'+sig}};const first=await create();let response=await worker.fetch(req('apple',null,'POST',first),env);assert.equal(response.status,200);const one=await response.json();assert.equal((await worker.fetch(req('apple',null,'POST',first),env)).status,401);const second=await create();response=await worker.fetch(req('apple',null,'POST',second),env);assert.equal(response.status,200);const two=await response.json();assert.equal(one.account.id,two.account.id);assert.notEqual(one.token,two.token);const tamper=await create();tamper.token=tamper.token.slice(0,-10)+'0000000000';assert.equal((await worker.fetch(req('apple',null,'POST',tamper),env)).status,401)}finally{globalThis.fetch=real;db.close()}});

async function signingFixture(){
 const key=await crypto.subtle.generateKey({name:'RSASSA-PKCS1-v1_5',modulusLength:2048,publicExponent:new Uint8Array([1,0,1]),hash:'SHA-256'},true,['sign','verify']);
 const jwk={...await crypto.subtle.exportKey('jwk',key.publicKey),kid:'provider-key',alg:'RS256',use:'sig'};
 return {jwk,async token(claims){const h=Buffer.from(JSON.stringify({alg:'RS256',kid:jwk.kid})).toString('base64url');const p=Buffer.from(JSON.stringify(claims)).toString('base64url');const s=Buffer.from(await crypto.subtle.sign('RSASSA-PKCS1-v1_5',key.privateKey,new TextEncoder().encode(h+'.'+p))).toString('base64url');return h+'.'+p+'.'+s}};
}
const googleEnv=env=>Object.assign(env,{GOOGLE_CLIENT_ID:'test-client.apps.googleusercontent.com',GOOGLE_CLIENT_SECRET:'fake-test-secret'});
const verifier=Buffer.alloc(32,2).toString('base64url');
const googleStart=async env=>worker.fetch(req('google/start',null,'POST',{verifierHash:await hashToken(verifier)}),env);
test('Google full PKCE start, callback, token exchange, stable account and replay prevention',async()=>{
 const {db,env}=fixture();googleEnv(env);const signer=await signingFixture();const original=globalThis.fetch;let nonce,exchanges=0;
 globalThis.fetch=async (url,opts)=>{if(opts.redirect==='error')throw new TypeError('Unsupported redirect mode');assert.equal(opts.redirect,'manual');if(url==='https://oauth2.googleapis.com/token'){assert.equal(opts.headers['Content-Type'],'application/x-www-form-urlencoded');
  exchanges++;assert.equal(opts.body.get('code_verifier'),verifier);assert.equal(opts.body.get('redirect_uri'),'https://api.kelvin.ac/v1/identity/google/callback');assert.equal(opts.body.get('client_id'),env.GOOGLE_CLIENT_ID);assert.equal(opts.body.get('client_secret'),env.GOOGLE_CLIENT_SECRET);assert.equal(opts.body.get('grant_type'),'authorization_code');
  const t=Math.floor(Date.now()/1000);return Response.json({id_token:await signer.token({iss:'https://accounts.google.com',aud:env.GOOGLE_CLIENT_ID,sub:'stable-google-user',iat:t,exp:t+300,nonce,email:'test@example.test',email_verified:true})});
 }assert.equal(url,'https://www.googleapis.com/oauth2/v3/certs');return Response.json({keys:[signer.jwk]})};
 try{let accountID;for(let i=0;i<2;i++){
  const start=await googleStart(env);assert.equal(start.status,200);const url=new URL((await start.json()).url);assert.equal(url.hostname,'accounts.google.com');assert.equal(url.searchParams.get('code_challenge'),await hashToken(verifier));assert.equal(url.searchParams.get('code_challenge_method'),'S256');assert.match(url.searchParams.get('code_challenge'),/^[A-Za-z0-9_-]{43}$/);nonce=url.searchParams.get('nonce');const id=url.searchParams.get('state');assert.equal(db.prepare('SELECT verifier_hash FROM kelvin_identity_challenges WHERE id=?').get(id).verifier_hash,await hashToken(verifier));
  const callback=await worker.fetch(req('google/callback?'+new URLSearchParams({state:id,code:'example-code'})),env);assert.equal(callback.status,302);const redirect=new URL(callback.headers.get('Location'));assert.equal(redirect.protocol,'kelvin-identity:');assert.equal(redirect.searchParams.get('id'),id);assert.equal(redirect.searchParams.get('code'),'example-code');
  const invalid=await worker.fetch(req('google/exchange',null,'POST',{id,code:'example-code',verifier:Buffer.alloc(32,3).toString('base64url')}),env);assert.equal(invalid.status,401);assert.equal((await invalid.json()).error,'INVALID_VERIFIER');
  const payload={id,code:'example-code',verifier};const response=await worker.fetch(req('google/exchange',null,'POST',payload),env);assert.equal(response.status,200);const session=await response.json();assert.ok(session.expiresAt>Math.floor(Date.now()/1000)+7775990);assert.ok(session.expiresAt<=Math.floor(Date.now()/1000)+7776000);assert.equal(db.prepare('SELECT expires FROM kelvin_identity_sessions WHERE digest=?').get(await hashToken(session.token)).expires,session.expiresAt);if(accountID)assert.equal(session.account.id,accountID);accountID=session.account.id;assert.equal((await worker.fetch(req('me',session.token),env)).status,200);assert.equal((await worker.fetch(req('google/exchange',null,'POST',payload),env)).status,401);
 }assert.equal(exchanges,2);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_users').get().n,1);
 }finally{globalThis.fetch=original;db.close()}
});
test('Google rejects missing and noncanonical PKCE before writing a challenge',async()=>{const {db,env}=fixture();googleEnv(env);try{for(const value of [undefined,'undefined','A'.repeat(42)+'B','A'.repeat(42)+'=']){const response=await worker.fetch(req('google/start',null,'POST',{verifierHash:value}),env);assert.equal(response.status,400)}assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_challenges').get().n,0)}finally{db.close()}});
test('Apple identifies nonce and audience mismatches; invalid JWT never creates an account',async()=>{const {db,env}=fixture();const signer=await signingFixture();try{for(const [field,value,expected] of [['nonce','wrong','APPLE_NONCE_MISMATCH'],['aud','wrong.bundle','APPLE_AUDIENCE_MISMATCH']]){const c=await(await worker.fetch(req('apple/challenge',null,'POST',{}),env)).json();const t=Math.floor(Date.now()/1000);const token=await signer.token({iss:'https://appleid.apple.com',aud:'com.kelvin.ac',sub:'apple-user',iat:t,exp:t+300,nonce:c.nonce,[field]:value});const r=await worker.fetch(req('apple',null,'POST',{id:c.id,token}),env);assert.equal(r.status,401);assert.equal((await r.json()).error,expected)}assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_users').get().n,0)}finally{db.close()}});
test('Apple provider network failures have a safe specific diagnostic',async()=>{const {db,env}=fixture();const signer=await signingFixture();const original=globalThis.fetch;globalThis.fetch=async()=>{throw new TypeError('private provider details')};try{const c=await(await worker.fetch(req('apple/challenge',null,'POST',{}),env)).json();const t=Math.floor(Date.now()/1000);const token=await signer.token({iss:'https://appleid.apple.com',aud:'com.kelvin.ac',sub:'apple-user',iat:t,exp:t+300,nonce:c.nonce});const r=await worker.fetch(req('apple',null,'POST',{id:c.id,token}),env);assert.equal(r.status,503);assert.deepEqual(await r.json(),{error:'APPLE_KEYS_UNAVAILABLE'});assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_users').get().n,0)}finally{globalThis.fetch=original;db.close()}});
test('D1 challenge failure is reported without exposing raw exception',async()=>{const env={DB:{prepare(){throw new Error('private database information')}}};const r=await worker.fetch(req('apple/challenge',null,'POST',{}),env);assert.equal(r.status,503);assert.deepEqual(await r.json(),{error:'IDENTITY_CHALLENGE_WRITE_FAILED'})});
test('Apple concurrent use of one challenge creates exactly one session',async()=>{const {db,env}=fixture();const signer=await signingFixture();const original=globalThis.fetch;globalThis.fetch=async()=>Response.json({keys:[signer.jwk]});try{const c=await(await worker.fetch(req('apple/challenge',null,'POST',{}),env)).json();const t=Math.floor(Date.now()/1000);const token=await signer.token({iss:'https://appleid.apple.com',aud:'com.kelvin.ac',sub:'apple-user',iat:t,exp:t+300,nonce:c.nonce});const results=await Promise.all([1,2].map(()=>worker.fetch(req('apple',null,'POST',{id:c.id,token}),env)));assert.deepEqual(results.map(r=>r.status).sort(),[200,401]);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_sessions').get().n,1)}finally{globalThis.fetch=original;db.close()}});

test('provider health checks all three endpoints in legacy Workers mode, without sending credentials',async()=>{
 const original=globalThis.fetch;const urls=[];
 globalThis.fetch=async(url,opts)=>{if(opts.redirect==='error')throw new TypeError('Unsupported redirect mode');assert.equal(opts.redirect,'manual');urls.push(url);
 if(url==='https://oauth2.googleapis.com/token'){assert.equal(opts.method,'POST');assert.equal(opts.body,'grant_type=authorization_code');return Response.json({error:'invalid_request'},{status:400});}
 assert.equal(opts.body,undefined);return Response.json({keys:[{kid:'public'}]});};
 try{const r=await worker.fetch(req('provider-health'),{});assert.equal(r.status,200);assert.deepEqual(await r.json(),{ok:true,appleKeys:true,googleKeys:true,googleToken:true});assert.equal(urls.length,3);}finally{globalThis.fetch=original}
});
test('provider health rejects redirects without contacting another host',async()=>{
 const original=globalThis.fetch;let calls=0;
 globalThis.fetch=async(url,opts)=>{calls++;assert.equal(opts.redirect,'manual');assert.ok(['https://appleid.apple.com/auth/keys','https://www.googleapis.com/oauth2/v3/certs','https://oauth2.googleapis.com/token'].includes(url));return new Response(null,{status:302,headers:{Location:'https://untrusted.example/'}})};
 try{const r=await worker.fetch(req('provider-health'),{});assert.equal(r.status,503);assert.deepEqual(await r.json(),{ok:false,appleKeys:false,googleKeys:false,googleToken:false});assert.equal(calls,3)}finally{globalThis.fetch=original}
});
test('Google exchange blocks redirects and distinguishes invalid client configuration',async()=>{
 const {db,env}=fixture();googleEnv(env);const original=globalThis.fetch;
 try{for(const [status,data,expected] of [[302,null,'GOOGLE_TOKEN_ENDPOINT_UNAVAILABLE'],[401,{error:'invalid_client'},'GOOGLE_CLIENT_CONFIGURATION_INVALID'],[400,{error:'invalid_grant'},'GOOGLE_AUTHORIZATION_CODE_INVALID'],[503,{},'GOOGLE_TOKEN_ENDPOINT_UNAVAILABLE']]){
 let calls=0;globalThis.fetch=async(url,opts)=>{calls++;assert.equal(url,'https://oauth2.googleapis.com/token');assert.equal(opts.redirect,'manual');return status===302?new Response(null,{status,headers:{Location:'https://untrusted.example/'}}):Response.json(data,{status});};
 const start=await googleStart(env);const id=new URL((await start.json()).url).searchParams.get('state');const r=await worker.fetch(req('google/exchange',null,'POST',{id,code:'example-code',verifier}),env);assert.equal((await r.json()).error,expected);assert.equal(calls,1);
 }assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_users').get().n,0)}finally{globalThis.fetch=original;db.close()}
});

// Client-generated ciphertext only; use a real AES-GCM envelope in the exact combined format.
async function vaultEnvelope(accountId, revision, clear) {
 const root=await crypto.subtle.importKey('raw',new Uint8Array(32).fill(9),'HKDF',false,['deriveKey']);
 const enc=new TextEncoder();
 const key=await crypto.subtle.deriveKey({name:'HKDF',hash:'SHA-256',salt:enc.encode(accountId),info:enc.encode('kelvin-vault-payload-v1')},root,{name:'AES-GCM',length:256},false,['encrypt']);
 const iv=crypto.getRandomValues(new Uint8Array(12));
 const cipher=await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:enc.encode(`kelvin-vault-cloud-v1:${accountId}:${revision}`)},key,enc.encode(clear));
 return Buffer.concat([Buffer.from(iv),Buffer.from(cipher)]).toString('base64url');
}
test('vault requires a session and isolates accounts, stores ciphertext without server data key',async()=>{
 const {db,env}=fixture();delete env.KELVIN_DATA_KEY;
 try{const a=await account(db,'apple','vault-a'),b=await account(db,'google','vault-b');
 assert.equal((await worker.fetch(req('vault'),env)).status,401);
 assert.deepEqual(await (await worker.fetch(req('vault',a.token),env)).json(),{revision:0,ciphertext:null});
 const ciphertext=await vaultEnvelope(a.id,1,'example-vault-secret-never-store-plaintext');
 let r=await worker.fetch(req('vault',a.token,'PUT',{revision:0,ciphertext}),env);assert.equal(r.status,200);assert.deepEqual(await r.json(),{revision:1});
 assert.deepEqual(await (await worker.fetch(req('vault',a.token),env)).json(),{revision:1,ciphertext});
 assert.deepEqual(await (await worker.fetch(req('vault',b.token),env)).json(),{revision:0,ciphertext:null});
 assert.equal(db.prepare('SELECT ciphertext FROM kelvin_vault_cloud WHERE user_id=?').get(a.id).ciphertext,ciphertext);
 assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_snapshots').get().n,0);
 assert.equal((await worker.fetch(req('vault',b.token,'PUT',{revision:1,ciphertext}),env)).status,409);
 }finally{db.close()}
});
test('vault CAS rejects stale and competing writes and never recreates missing nonzero revision',async()=>{
 const {db,env}=fixture();try{const a=await account(db,'apple','vault-cas');
 const ciphertext=await vaultEnvelope(a.id,1,'first');
 assert.equal((await worker.fetch(req('vault',a.token,'PUT',{revision:1,ciphertext}),env)).status,409);
 const first=await Promise.all([1,2].map(()=>worker.fetch(req('vault',a.token,'PUT',{revision:0,ciphertext}),env)));
 assert.deepEqual(first.map(r=>r.status).sort(),[200,409]);
 const next=await vaultEnvelope(a.id,2,'second');
 assert.equal((await worker.fetch(req('vault',a.token,'PUT',{revision:1,ciphertext:next}),env)).status,200);
 assert.equal((await worker.fetch(req('vault',a.token,'PUT',{revision:0,ciphertext}),env)).status,409);
 assert.deepEqual(await (await worker.fetch(req('vault',a.token),env)).json(),{revision:2,ciphertext:next});
 }finally{db.close()}
});
test('vault rejects plaintext fields, malformed encoding, invalid revision and excess size',async()=>{
 const {db,env}=fixture();try{const a=await account(db,'apple','vault-invalid'),ciphertext=await vaultEnvelope(a.id,1,'sample');
 for(const value of [{revision:0,ciphertext,secret:'plaintext'},{revision:0,ciphertext:'not an envelope'},{revision:0,ciphertext:ciphertext+'='},{revision:-1,ciphertext},{revision:0.1,ciphertext},{revision:'0',ciphertext},{revision:0,ciphertext:Buffer.alloc(512*1024+29).toString('base64url')}]){
 assert.ok([400,413].includes((await worker.fetch(req('vault',a.token,'PUT',value),env)).status));
 }
 assert.deepEqual(await (await worker.fetch(req('vault',a.token),env)).json(),{revision:0,ciphertext:null});
 }finally{db.close()}
});

// Real Ed25519 signatures, in-memory D1; trusted verifier HTTP is simulated.
async function spyFixture(env){
 const key=await crypto.subtle.generateKey('Ed25519',true,['sign','verify']);
 const device=Buffer.from(await crypto.subtle.exportKey('raw',key.publicKey)).toString('hex');
 const identity='aa'.repeat(32),genesis='bb'.repeat(32);Object.assign(env,{SPYDER_VERIFIER_URL:'https://verifier.example.test/verify',SPYDER_VERIFIER_TOKEN:'t'.repeat(40),SPYDER_GENESIS_HASH:genesis});
 let active=true,height=42,stale=false,redirect=false;const original=globalThis.fetch;globalThis.fetch=async(u,o)=>{
 assert.equal(u,env.SPYDER_VERIFIER_URL);assert.equal(o.redirect,'manual');assert.equal(o.headers.Authorization,'Bearer '+env.SPYDER_VERIFIER_TOKEN);
 if(redirect)return new Response(null,{status:302,headers:{Location:'https://untrusted.example'}});if(!active)return new Response(null,{status:403});
 return Response.json({...JSON.parse(o.body),active:true,height,timestamp_ms:Date.now()-(stale?180000:0)});
 };
 const start=async(token)=>worker.fetch(req('spyder/challenge',token,'POST',{identity_id:identity,device_key:device,role:'kelvin'}),env);
 const sign=async(c)=>{const field=s=>{const x=Buffer.from(s),n=Buffer.alloc(4);n.writeUInt32BE(x.length);return Buffer.concat([n,x])};const n=v=>{const b=Buffer.alloc(8);b.writeBigUInt64BE(BigInt(v));return b};const bytes=Buffer.concat([Buffer.from('SPIDER/IDENTITY/SESSION/V1\0'),field(c.chain_id),Buffer.from(c.genesis_hash,'hex'),Buffer.from(c.identity_id,'hex'),Buffer.from(c.device_key,'hex'),Buffer.from([2]),field(c.audience),Buffer.from(c.nonce,'hex'),n(c.issued_at),n(c.expires_at),n(c.minimum_height)]);return {challenge:c,signature:Buffer.from(await crypto.subtle.sign('Ed25519',key.privateKey,bytes)).toString('hex')}};
 return {identity,device,start,sign,exchange:(proof,token)=>worker.fetch(req('spyder/exchange',token,'POST',proof),env),inactive:()=>active=false,lower:()=>height=41,stale:()=>stale=true,redirect:()=>redirect=true,close:()=>globalThis.fetch=original};
}
test('Spyder is unavailable when operator configuration is missing',async()=>{const {db,env}=fixture();try{assert.equal((await worker.fetch(req('spyder/status'),env)).status,503);assert.equal((await worker.fetch(req('spyder/challenge',null,'POST',{}),env)).status,503)}finally{db.close()}});
test('Spyder genuine signature signs in, restores same Kelvin ID, and rejects replay',async()=>{const {db,env}=fixture(),s=await spyFixture(env);try{let id;for(let i=0;i<2;i++){const c=await(await s.start()).json();const proof=await s.sign(c),r=await s.exchange(proof);assert.equal(r.status,200);const session=await r.json();assert.ok(session.expiresAt>Math.floor(Date.now()/1000)+7775990);assert.ok(session.expiresAt<=Math.floor(Date.now()/1000)+7776000);assert.equal(db.prepare('SELECT expires FROM kelvin_identity_sessions WHERE digest=?').get(await hashToken(session.token)).expires,session.expiresAt);if(id)assert.equal(session.account.id,id);id=session.account.id;assert.equal((await worker.fetch(req('me',session.token),env)).status,200);assert.equal((await s.exchange(proof)).status,401)}assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_users').get().n,1)}finally{s.close();db.close()}});
test('Spyder links existing account without changing UUID and rejects another owner',async()=>{const {db,env}=fixture(),s=await spyFixture(env);try{const a=await account(db,'google','old'),b=await account(db,'apple','other');const p=await s.sign(await(await s.start(a.token)).json());assert.equal((await s.exchange(p,a.token)).status,200);const check=await(await worker.fetch(req('spyder/profile',a.token),env)).json();assert.equal(check.identity_id,s.identity);const r=await s.exchange(await s.sign(await(await s.start()).json()));assert.equal(r.status,200);assert.equal((await r.json()).account.id,a.id);assert.equal((await s.exchange(await s.sign(await(await s.start(b.token)).json()),b.token)).status,409);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_users').get().n,2)}finally{s.close();db.close()}});
test('Spyder challenge tamper, bad signature and linked session substitution fail closed',async()=>{const {db,env}=fixture(),s=await spyFixture(env);try{const a=await account(db,'google','old'),b=await account(db,'apple','other');let p=await s.sign(await(await s.start()).json());p.challenge.minimum_height++;assert.equal((await s.exchange(p)).status,401);p=await s.sign(await(await s.start()).json());p.signature='00'.repeat(64);assert.equal((await s.exchange(p)).status,401);p=await s.sign(await(await s.start(a.token)).json());assert.equal((await s.exchange(p,b.token)).status,401);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_spyder_links').get().n,0)}finally{s.close();db.close()}});
test('Spyder fresh state rechecked at exchange: revoked or stale device denied',async()=>{for(const change of ['inactive','lower','stale','redirect']){const {db,env}=fixture(),s=await spyFixture(env);try{const p=await s.sign(await(await s.start()).json());s[change]();assert.equal((await s.exchange(p)).status,change==='redirect'?503:401);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_users').get().n,0)}finally{s.close();db.close()}}});
test('Spyder concurrent exchange issues only one session',async()=>{const {db,env}=fixture(),s=await spyFixture(env);try{const p=await s.sign(await(await s.start()).json());const rs=await Promise.all([s.exchange(p),s.exchange(p)]);assert.deepEqual(rs.map(r=>r.status).sort(),[200,401]);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_sessions').get().n,1)}finally{s.close();db.close()}});

test('session list contains only opaque public identifiers for own account; revoke never crosses accounts',async()=>{
 const {db,env}=fixture();try{const a=await account(db,'apple','session-a'),b=await account(db,'google','session-b');
 const token=await issueTestSession(db,a.id);const own=await(await worker.fetch(req('sessions',a.token),env)).json();const other=await(await worker.fetch(req('sessions',b.token),env)).json();assert.equal(own.sessions.length,2);assert.equal(own.sessions.filter(s=>s.current).length,1);assert.equal(other.sessions.length,1);assert.equal(JSON.stringify(own).includes(token),false);
 let r=await worker.fetch(req('sessions/revoke',a.token,'POST',{id:other.sessions[0].id}),env);assert.equal(r.status,404);r=await worker.fetch(req('sessions/revoke',a.token,'POST',{id:own.sessions.find(s=>s.current).id}),env);assert.equal(r.status,404);
 r=await worker.fetch(req('sessions/revoke',a.token,'POST',{id:own.sessions.find(s=>!s.current).id}),env);assert.equal(r.status,200);assert.equal((await worker.fetch(req('me',token),env)).status,401);assert.equal((await worker.fetch(req('me',b.token),env)).status,200);
 }finally{db.close()}
});
async function issueTestSession(db,id){const token=Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url'),digest=await hashToken(token),n=Math.floor(Date.now()/1000);db.prepare('INSERT INTO kelvin_identity_sessions VALUES(?,?,?)').run(digest,id,n+600);db.prepare('INSERT INTO kelvin_session_security(digest,public_id,method,issued_at) VALUES(?,?,?,?)').run(digest,crypto.randomUUID(),'apple',n);return token}
test('Spyder sessions on legacy account revalidate and revoked devices lose server access',async()=>{
 const {db,env}=fixture(),s=await spyFixture(env);try{const a=await account(db,'google','linked-security');assert.equal((await s.exchange(await s.sign(await(await s.start(a.token)).json()),a.token)).status,200);const session=await(await s.exchange(await s.sign(await(await s.start()).json()))).json();assert.equal(session.account.id,a.id);const d=await hashToken(session.token);assert.equal(db.prepare('SELECT method FROM kelvin_session_security WHERE digest=?').get(d).method,'spyder');db.prepare('UPDATE kelvin_session_security SET verified_at=0 WHERE digest=?').run(d);s.inactive();assert.equal((await worker.fetch(req('me',session.token),env)).status,401);assert.equal((await worker.fetch(req('me',a.token),env)).status,200);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_sessions WHERE digest=?').get(d).n,0);
 }finally{s.close();db.close()}
});
test('Spyder revalidation outage fails closed without deleting session',async()=>{const {db,env}=fixture(),s=await spyFixture(env);try{const session=await(await s.exchange(await s.sign(await(await s.start()).json()))).json();const digest=await hashToken(session.token);db.prepare('UPDATE kelvin_session_security SET verified_at=0 WHERE digest=?').run(digest);s.redirect();assert.equal((await worker.fetch(req('me',session.token),env)).status,503);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_sessions WHERE digest=?').get(digest).n,1)}finally{s.close();db.close()}});
test('link challenge cannot move between sessions even for the same account',async()=>{const {db,env}=fixture(),s=await spyFixture(env);try{const a=await account(db,'apple','link-security'),b=await issueTestSession(db,a.id);const proof=await s.sign(await(await s.start(a.token)).json());assert.equal((await s.exchange(proof,b)).status,401);assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_spyder_links').get().n,0)}finally{s.close();db.close()}});
test('account deletion requires explicit fresh session and cascades only the selected account',async()=>{const {db,env}=fixture();try{const a=await account(db,'google','delete-a'),b=await account(db,'apple','keep-b');const d=await hashToken(a.token);const second=await issueTestSession(db,a.id);assert.equal((await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot}),env)).status,200);const cipher=await vaultEnvelope(a.id,1,'secret');assert.equal((await worker.fetch(req('vault',a.token,'PUT',{revision:0,ciphertext:cipher}),env)).status,200);
 const payload={confirmation:'DELETE_KELVIN_ACCOUNT'};assert.equal((await worker.fetch(req('account/delete',a.token,'POST',{}),env)).status,400);db.prepare('UPDATE kelvin_session_security SET issued_at=0 WHERE digest=?').run(d);assert.equal((await worker.fetch(req('account/delete',a.token,'POST',payload),env)).status,403);assert.equal((await worker.fetch(req('account/delete',second,'POST',payload),env)).status,200);
 for(const table of ['kelvin_identity_sessions','kelvin_identity_snapshots','kelvin_identity_chunks','kelvin_vault_cloud'])assert.equal(db.prepare(`SELECT count(*) AS n FROM ${table} WHERE user_id=?`).get(a.id).n,0);assert.equal((await worker.fetch(req('me',a.token),env)).status,401);assert.equal((await worker.fetch(req('me',b.token),env)).status,200);
 }finally{db.close()}});

test('protected chat references round-trip and reject secret-shaped payloads',()=>{const base={...snapshot,conversations:[{id:crypto.randomUUID(),workspaceID:snapshot.workspaces[0].id,title:'Protected',messages:[{id:crypto.randomUUID(),role:'user',text:'iPhone 13 mini',date:1,protectedAttachmentCount:1},{id:crypto.randomUUID(),role:'assistant',text:'Saved',date:2,vaultCardIDs:[crypto.randomUUID()]}]}]};assert.equal(validSnapshot(base),true);const alter=(f)=>{const copy=structuredClone(base);f(copy.conversations[0].messages);return validSnapshot(copy)};assert.equal(alter(m=>m[1].vaultCardIDs=['raw-secret']),false);assert.equal(alter(m=>m[1].vaultCardIDs=[m[1].vaultCardIDs[0],m[1].vaultCardIDs[0]]),false);assert.equal(alter(m=>m[0].protectedAttachmentCount=13),false);assert.equal(alter(m=>m[0].vaultCardIDs=[crypto.randomUUID()]),false);assert.equal(alter(m=>m[1].secret='raw-secret'),false)});

test('conversation tombstone cannot be removed or downgraded by stale clients',async()=>{
 const {db,env}=fixture(),a=await account(db,'google','deletion');try{
 const workspaceID=snapshot.workspaces[0].id,id=crypto.randomUUID();
 const old={...snapshot,conversations:[{id,workspaceID,title:'Old transcript',messages:[{id:crypto.randomUUID(),role:'user',text:'Old message',date:1}]}]};
 let r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:old}),env);assert.equal(r.status,200);let rev=(await r.json()).revision;
 const deleted={...snapshot,conversations:[{id,workspaceID,title:'',messages:[],deletedAt:2,forgetContext:true}]};
 r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:rev,snapshot:deleted}),env);assert.equal(r.status,200);rev=(await r.json()).revision;
 for(const copy of [old,snapshot,{...deleted,conversations:[{...deleted.conversations[0],forgetContext:false}]}]){
 r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:rev,snapshot:copy}),env);assert.equal(r.status,409);
 }
 r=await worker.fetch(req('snapshot',a.token),env);assert.deepEqual((await r.json()).snapshot,deleted);
 }finally{db.close()}
});
test('rejects retained transcript or explicitly forgotten context in a deletion snapshot',()=>{
 const id=crypto.randomUUID(),workspaceID=snapshot.workspaces[0].id;
 const marker={id,workspaceID,title:'',messages:[],deletedAt:2,forgetContext:true};
 assert.ok(validSnapshot({...snapshot,conversations:[marker]}));
 assert.equal(validSnapshot({...snapshot,conversations:[{...marker,title:'Old title'}]}),false);
 assert.equal(validSnapshot({...snapshot,conversations:[marker,{id:crypto.randomUUID(),workspaceID,title:'Child',messages:[],continuedFrom:id}]}),false);
 const memory={id:crypto.randomUUID(),workspaceID,category:'conversation',source:'chat',text:'Old context',createdAt:1,updatedAt:1,confirmed:true,confidence:1,shareWithModels:true,revisions:[],sourceConversationIDs:[id]};
 assert.equal(validSnapshot({...snapshot,conversations:[marker],records:[memory]}),false);
});

test('answer metadata and branch shape survive snapshot round trip; invalid metadata fails closed',async()=>{
 const {db,env}=fixture(),a=await account(db,'google','native-chat');try{
 const workspaceID=snapshot.workspaces[0].id,id=crypto.randomUUID(),user=crypto.randomUUID(),answer=crypto.randomUUID();
 const c={id,workspaceID,title:'Chat',messages:[{id:user,role:'user',text:'Question',date:1},{id:answer,role:'assistant',text:'Response',date:2,responseModel:'gpt-fixture',replyToID:user,feedback:1,checklistState:{'0.1':true},answerSources:[{kind:'web',title:'Example',url:'https://example.org/article'},{kind:'chat',title:'Conversation context',recordID:id}]},{id:crypto.randomUUID(),role:'assistant',text:'Alternative',date:3,replyToID:user,alternativeOfID:answer}]};
 const branch={id:crypto.randomUUID(),workspaceID,title:'Branch',messages:[],continuedFrom:id,continuedThrough:answer};
 const value={...snapshot,conversations:[c,branch]};assert.equal(validSnapshot(value),true);
 const variants=[x=>x.conversations[0].messages[0].feedback=1,x=>x.conversations[0].messages[1].feedback=2,x=>x.conversations[0].messages[1].checklistState={'secret':true},x=>x.conversations[0].messages[1].checklistState={'0.1':'secret'},x=>x.conversations[0].messages[1].answerSources[0].url='javascript:alert(1)',x=>x.conversations[0].messages[1].answerSources[0].url='https://user:pass@example.org',x=>x.conversations[0].messages[1].answerSources[0].secret='raw',x=>delete x.conversations[1].continuedFrom,x=>x.conversations[1].continuedThrough=crypto.randomUUID(),x=>x.conversations[0].messages[1].replyToID=crypto.randomUUID(),x=>x.conversations[0].messages[2].alternativeOfID=user];
 for(const change of variants){const copy=structuredClone(value);change(copy);assert.equal(validSnapshot(copy),false)}
 const r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:value}),env);assert.equal(r.status,200);assert.deepEqual((await(await worker.fetch(req('snapshot',a.token),env)).json()).snapshot,value);
 }finally{db.close()}
});

test('cross-chat consent is optional for old snapshots and typed for new snapshots',()=>{
 assert.equal(validSnapshot(snapshot),true);
 for(const flag of [true,false]) assert.equal(validSnapshot({...snapshot,preferences:{...snapshot.preferences,useRelatedHistory:flag}}),true);
 for(const flag of ["true",1,null]) assert.equal(validSnapshot({...snapshot,preferences:{...snapshot.preferences,useRelatedHistory:flag}}),false);
});

test('memory suggestions, source anchors, supersession and consent survive snapshots',async()=>{
 const {db,env}=fixture(),a=await account(db,'google','memory-intelligence');try{
 const workspaceID=snapshot.workspaces[0].id,id=crypto.randomUUID(),user=crypto.randomUUID(),old=crypto.randomUUID(),next=crypto.randomUUID();
 const chat={id,workspaceID,title:'Device',messages:[{id:user,role:'user',text:'iPhone 13 mini',date:1}]};
 const base={id:old,workspaceID,category:'decisions',source:'user',text:'iPhone 13',createdAt:1,updatedAt:1,confirmed:true,confidence:1,shareWithModels:true,revisions:[]};
 const proposal={id:next,workspaceID,category:'decisions',source:'model-suggestion',text:'iPhone 13 mini',createdAt:2,updatedAt:2,confirmed:false,confidence:0.5,shareWithModels:false,revisions:[],sourceConversationIDs:[id],sourceMessageID:user,supersedesID:old,replacementUpdatedAt:1,suggestedRelatedIDs:[]};
 const value={...snapshot,records:[base,proposal],conversations:[chat],preferences:{...snapshot.preferences,suggestMemory:true}};
 assert.equal(validSnapshot(value),true);for(const change of [x=>x.records[1].shareWithModels=true,x=>x.records[1].sourceMessageID=crypto.randomUUID(),x=>x.records[1].supersedesID=next,x=>delete x.records[1].replacementUpdatedAt,x=>x.records[1].suggestedRelatedIDs=[old,old],x=>x.preferences.suggestMemory='yes',x=>x.conversations[0].messages[0].protectedAttachmentCount=1]){const v=structuredClone(value);change(v);assert.equal(validSnapshot(v),false)}
 const approved=structuredClone(value);approved.records[0].supersededByID=next;approved.records[0].shareWithModels=false;approved.records[1].confirmed=true;approved.records[1].shareWithModels=true;delete approved.records[1].replacementUpdatedAt;delete approved.records[1].suggestedRelatedIDs;
 assert.equal(validSnapshot(approved),true);const bad=structuredClone(approved);bad.records[0].shareWithModels=true;assert.equal(validSnapshot(bad),false);
 const result=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:approved}),env);assert.equal(result.status,200);assert.deepEqual((await(await worker.fetch(req('snapshot',a.token),env)).json()).snapshot,approved);
 }finally{db.close()}
});

test('memory tombstones survive conflicts and cannot be dropped or resurrected by older clients',async()=>{
 const {db,env}=fixture(),a=await account(db,'google','memory-tombstones');try{
 const workspaceID=snapshot.workspaces[0].id,id=crypto.randomUUID();
 const fact={id,workspaceID,category:'preferences',source:'user',text:'Private preference',createdAt:1,updatedAt:1,confirmed:true,confidence:1,shareWithModels:true,revisions:[]};
 const old={...snapshot,records:[fact]}, erased={...snapshot,deletedMemory:[{id,workspaceID}]};
 assert.equal(validSnapshot(erased),true);assert.equal(validSnapshot({...erased,records:[fact]}),false);assert.equal(validSnapshot({...erased,deletedMemory:[{id,workspaceID},{id,workspaceID}]}),false);
 let response=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:old}),env);assert.equal(response.status,200);
 let revision=(await response.json()).revision;
 response=await worker.fetch(req('snapshot',a.token,'PUT',{revision,snapshot:erased}),env);assert.equal(response.status,200);revision=(await response.json()).revision;
 response=await worker.fetch(req('snapshot',a.token,'PUT',{revision,snapshot:old}),env);assert.equal(response.status,409);assert.equal((await response.json()).error,'DELETION_CONFLICT');
 response=await worker.fetch(req('snapshot',a.token,'PUT',{revision,snapshot}),env);assert.equal(response.status,409);
 assert.deepEqual((await(await worker.fetch(req('snapshot',a.token),env)).json()).snapshot,erased);
 }finally{db.close()}
});

test('cloud capacity above prior 8 MiB limit restores all chunks and account isolation',async()=>{
 const {db,env}=fixture(),a=await account(db,'google','large-cloud'),b=await account(db,'apple','large-cloud-other');try{
 const workspaceID=snapshot.workspaces[0].id;
 const large={...snapshot,conversations:[{id:crypto.randomUUID(),workspaceID,title:'Large import',messages:Array.from({length:50},(_,i)=>({id:crypto.randomUUID(),role:'user',text:'x'.repeat(180000)+i,date:i+1}))}]};
 assert.ok(JSON.stringify(large).length>8*1024*1024);assert.equal(validSnapshot(large),true);
 const result=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:large}),env);assert.equal(result.status,200);
 const restored=(await(await worker.fetch(req('snapshot',a.token),env)).json()).snapshot;assert.deepEqual(restored,large);
 assert.deepEqual((await(await worker.fetch(req('snapshot',b.token),env)).json()).snapshot,null);
 }finally{db.close()}
});

test('persistent session migration preserves active tokens, does not resurrect expired tokens, and preserves revocation',async()=>{
 const {db,env}=fixture();try{
  const a=await account(db,'google','persistent'), b=await account(db,'apple','expired');
  db.prepare('UPDATE kelvin_identity_sessions SET expires=? WHERE digest=?').run(1,await hashToken(b.token));
  db.exec(readFileSync(new URL('../migrations/0006_kelvin_persistent_sessions.sql',import.meta.url),'utf8'));
  assert.equal(db.prepare('SELECT expires FROM kelvin_identity_sessions WHERE digest=?').get(await hashToken(a.token)).expires,253402300799);
  db.prepare('UPDATE kelvin_session_security SET issued_at=? WHERE digest=?').run(1,await hashToken(a.token));
  assert.equal((await worker.fetch(req('me',a.token),env)).status,200);
  assert.equal((await worker.fetch(req('me',b.token),env)).status,401);
  const list=await (await worker.fetch(req('sessions',a.token),env)).json();assert.ok(list.sessions[0].expires>Math.floor(Date.now()/1000)+7775990);assert.ok(list.sessions[0].expires<=Math.floor(Date.now()/1000)+7776000);
  assert.equal((await worker.fetch(req('account/delete',a.token,'POST',{confirmation:'DELETE_KELVIN_ACCOUNT'}),env)).status,403);
  assert.equal((await worker.fetch(req('logout',a.token,'POST',{}),env)).status,200);
  assert.equal((await worker.fetch(req('me',a.token),env)).status,401);
 }finally{db.close()}
});

test('Apple reauthentication is bound to existing Kelvin account and wrong account does not create a profile',async()=>{
 const {db,env}=fixture(), signer=await signingFixture(), original=globalThis.fetch;
 globalThis.fetch=async()=>Response.json({keys:[signer.jwk]});
 try{
  const a=await account(db,'apple','owner');
  const reauth=async sub=>{const c=await(await worker.fetch(req('apple/challenge',null,'POST',{}),env)).json();const t=Math.floor(Date.now()/1000);const token=await signer.token({iss:'https://appleid.apple.com',aud:'com.kelvin.ac',sub,iat:t,exp:t+300,nonce:c.nonce});return worker.fetch(req('apple',a.token,'POST',{id:c.id,token}),env)};
  const wrong=await reauth('different-owner');assert.equal(wrong.status,403);assert.equal((await wrong.json()).error,'REAUTH_ACCOUNT_MISMATCH');
  assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_identity_users').get().n,1);
  assert.equal((await worker.fetch(req('me',a.token),env)).status,200);
  const good=await reauth('owner');assert.equal(good.status,200);const proof=await good.json();assert.equal(proof.account.id,a.id);
  assert.equal((await worker.fetch(req('account/delete',proof.token,'POST',{confirmation:'DELETE_KELVIN_ACCOUNT'}),env)).status,200);
  assert.equal((await worker.fetch(req('me',a.token),env)).status,401);
 }finally{globalThis.fetch=original;db.close()}
});

test('Apple deletion exchanges the fresh code and revokes only the matching Apple subject',async()=>{
 const {db,env}=fixture(),signer=await signingFixture(),original=globalThis.fetch;
 env.APPLE_CLIENT_SECRET='fixture-apple-client-secret';
 try{
  const a=await account(db,'apple','apple-revoke-owner');const proof=await issueTestSession(db,a.id);let revokes=0,exchanges=0;
  globalThis.fetch=async(url,opts)=>{
   assert.equal(opts.redirect,'manual');
   if(url==='https://appleid.apple.com/auth/token'){
    exchanges++;assert.equal(opts.body.get('code'),'fixture-code');assert.equal(opts.body.get('client_id'),'com.kelvin.ac');assert.equal(opts.body.get('client_secret'),env.APPLE_CLIENT_SECRET);assert.equal(opts.body.get('grant_type'),'authorization_code');
    const t=Math.floor(Date.now()/1000);return Response.json({id_token:await signer.token({iss:'https://appleid.apple.com',aud:'com.kelvin.ac',sub:'apple-revoke-owner',iat:t,exp:t+300}),refresh_token:'fixture-refresh'});
   }
   if(url==='https://appleid.apple.com/auth/revoke'){revokes++;assert.equal(opts.body.get('token'),'fixture-refresh');assert.equal(opts.body.get('token_type_hint'),'refresh_token');return new Response(null,{status:200})}
   assert.equal(url,'https://appleid.apple.com/auth/keys');return Response.json({keys:[signer.jwk]});
  };
  const r=await worker.fetch(req('account/delete',proof,'POST',{confirmation:'DELETE_KELVIN_ACCOUNT',appleCode:'fixture-code'}),env);
  assert.equal(r.status,200);assert.deepEqual(await r.json(),{ok:true,appleRevoked:true});assert.equal(exchanges,1);assert.equal(revokes,1);
  assert.equal((await worker.fetch(req('me',a.token),env)).status,401);
 }finally{globalThis.fetch=original;db.close()}
});
test('Apple deletion does not revoke another Apple subject and still fulfills Kelvin deletion',async()=>{
 const {db,env}=fixture(),signer=await signingFixture(),original=globalThis.fetch;env.APPLE_CLIENT_SECRET='fixture-secret';
 try{
  const a=await account(db,'apple','target'),b=await account(db,'apple','other');const proof=await issueTestSession(db,a.id);let revokes=0;
  globalThis.fetch=async(url)=>{
   if(url==='https://appleid.apple.com/auth/token'){const t=Math.floor(Date.now()/1000);return Response.json({id_token:await signer.token({iss:'https://appleid.apple.com',aud:'com.kelvin.ac',sub:'other',iat:t,exp:t+300}),refresh_token:'foreign-refresh'})}
   if(url==='https://appleid.apple.com/auth/revoke'){revokes++;return new Response(null,{status:200})}
   return Response.json({keys:[signer.jwk]});
  };
  const r=await worker.fetch(req('account/delete',proof,'POST',{confirmation:'DELETE_KELVIN_ACCOUNT',appleCode:'fixture-code'}),env);
  assert.equal(r.status,200);assert.deepEqual(await r.json(),{ok:true,appleRevoked:false});assert.equal(revokes,0);
  assert.equal((await worker.fetch(req('me',b.token),env)).status,200);assert.equal((await worker.fetch(req('me',a.token),env)).status,401);
 }finally{globalThis.fetch=original;db.close()}
});
test('Apple deletion succeeds without credentials and on provider outage; other providers cannot supply Apple codes',async()=>{
 const {db,env}=fixture(),original=globalThis.fetch;
 try{
  const a=await account(db,'apple','no-config'),b=await account(db,'apple','offline'),c=await account(db,'google','google');
  let calls=0;globalThis.fetch=async()=>{calls++;throw new TypeError('fixture outage')};
  const payload={confirmation:'DELETE_KELVIN_ACCOUNT',appleCode:'fixture-code'};
  let r=await worker.fetch(req('account/delete',await issueTestSession(db,a.id),'POST',payload),env);assert.deepEqual(await r.json(),{ok:true,appleRevoked:false});assert.equal(calls,0);
  env.APPLE_CLIENT_SECRET='fixture-secret';r=await worker.fetch(req('account/delete',await issueTestSession(db,b.id),'POST',payload),env);assert.deepEqual(await r.json(),{ok:true,appleRevoked:false});assert.equal(calls,1);
  r=await worker.fetch(req('account/delete',await issueTestSession(db,c.id),'POST',payload),env);assert.equal(r.status,400);assert.equal((await worker.fetch(req('me',c.token),env)).status,200);
 }finally{globalThis.fetch=original;db.close()}
});

test('session metadata and atomic revoke others preserve current and other accounts',async()=>{
 const {db,env}=fixture();try{const a=await account(db,'apple','session-a'),b=await account(db,'google','session-b');const old=await issueTestSession(db,a.id);
 const h={'X-Kelvin-Device':'iPhone 11','X-Kelvin-Platform':'iOS 26.0','X-Kelvin-Version':'1.2 (40)'};
 let r=await worker.fetch(req('sessions',a.token,'GET',undefined,h),env);assert.equal(r.status,200);const list=(await r.json()).sessions;const current=list.find(x=>x.current);assert.equal(current.device_model,'iPhone 11');assert.equal(current.platform,'iOS 26.0');assert.equal(current.app_version,'1.2 (40)');assert.ok(current.last_seen_at>0);assert.equal(list.find(x=>!x.current).device_model,null);
 r=await worker.fetch(req('sessions/revoke-others',a.token,'POST',{}),env);assert.equal(r.status,200);assert.equal((await worker.fetch(req('me',old),env)).status,401);assert.equal((await worker.fetch(req('me',a.token),env)).status,200);assert.equal((await worker.fetch(req('me',b.token),env)).status,200);
 assert.equal((await (await worker.fetch(req('sessions',a.token),env)).json()).sessions.length,1);
 }finally{db.close()}
});

test('bounded migration caps legacy sessions without extending or resurrecting tokens',async()=>{
 const {db,env}=fixture();try{
  const a=await account(db,'google','legacy-ttl'),b=await account(db,'apple','finite-ttl'),c=await account(db,'google','expired-ttl'),d=await account(db,'apple','revoked-ttl');
  const [ha,hb,hc,hd]=await Promise.all([a,b,c,d].map(x=>hashToken(x.token))),t=Math.floor(Date.now()/1000);
  const set=(h,v)=>db.prepare('UPDATE kelvin_identity_sessions SET expires=? WHERE digest=?').run(v,h);
  const get=h=>db.prepare('SELECT expires FROM kelvin_identity_sessions WHERE digest=?').get(h)?.expires;
  set(ha,253402300799);set(hb,t+120);set(hc,t-1);db.prepare('DELETE FROM kelvin_identity_sessions WHERE digest=?').run(hd);
  const migration=readFileSync(new URL('../migrations/0008_kelvin_bounded_sessions.sql',import.meta.url),'utf8');db.exec(migration);
  const cap=get(ha);assert.ok(cap>=t+7776000&&cap<=Math.floor(Date.now()/1000)+7776000);db.exec(migration);
  assert.equal(get(ha),cap);assert.equal(get(hb),t+120);assert.equal(get(hc),t-1);assert.equal(get(hd),undefined);
  for(const x of [a,b])assert.equal((await worker.fetch(req('me',x.token),env)).status,200);
  for(const x of [c,d])assert.equal((await worker.fetch(req('me',x.token),env)).status,401);
  assert.equal(get(ha),cap);set(ha,t-1);
  for(const path of ['me','snapshot','sessions'])assert.equal((await worker.fetch(req(path,a.token),env)).status,401);
 }finally{db.close()}
});
test('legacy rollout token is capped once and cannot slide expiry',async()=>{
 const {db,env}=fixture();try{
  const a=await account(db,'google','rollout-legacy'),digest=await hashToken(a.token);
  db.prepare('UPDATE kelvin_identity_sessions SET expires=? WHERE digest=?').run(253402300799,digest);
  assert.equal((await worker.fetch(req('me',a.token),env)).status,200);
  const get=()=>db.prepare('SELECT expires FROM kelvin_identity_sessions WHERE digest=?').get(digest).expires;
  const first=get();assert.ok(first<=Math.floor(Date.now()/1000)+7776000);assert.ok(first>Math.floor(Date.now()/1000)+7775990);
  assert.equal((await worker.fetch(req('me',a.token),env)).status,200);assert.equal(get(),first);
 }finally{db.close()}
});

test('delta transport round-trip, revision CAS, encrypted journal, legacy reader and old-base fallback',async()=>{
 const {db,env}=fixture();try{const a=await account(db,'apple','delta-a'),b=await account(db,'google','delta-b');
 const w=snapshot.workspaces[0],c={id:crypto.randomUUID(),workspaceID:w.id,title:'first',messages:[]};
 let r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:{...snapshot,conversations:[c]}}),env);assert.equal(r.status,200);const first=(await r.json()).revision;
 const changed={...c,title:'private delta text'},next={id:crypto.randomUUID(),workspaceID:w.id,title:'second',messages:[]};const delta={conversations:{upserts:[changed,next],removed:[]}};
 r=await worker.fetch(req('snapshot/delta',a.token,'PUT',{revision:first,delta}),env);assert.equal(r.status,200);const second=(await r.json()).revision;
 assert.equal(db.prepare('SELECT payload FROM kelvin_snapshot_delta WHERE user_id=?').get(a.id).payload.includes('private delta text'),false);
 assert.deepEqual(await(await worker.fetch(req('snapshot/delta',a.token,'GET',undefined,{'X-Kelvin-Revision':first}),env)).json(),{revision:second,baseRevision:first,delta});
 assert.deepEqual((await(await worker.fetch(req('snapshot',a.token),env)).json()).snapshot.conversations,[changed,next]);
 assert.equal((await worker.fetch(req('snapshot/delta',a.token,'PUT',{revision:first,delta}),env)).status,409);
 assert.deepEqual(await(await worker.fetch(req('snapshot/delta',b.token,'GET',undefined,{'X-Kelvin-Revision':first}),env)).json(),{revision:'0',snapshot:null});
 assert.equal((await worker.fetch(req('snapshot/delta',null,'PUT',{revision:second,delta}),env)).status,401);
 const reordered={...snapshot,conversations:[next,changed],links:[]};r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:second,snapshot:reordered}),env);assert.equal(r.status,200);const third=(await r.json()).revision;
 const downloaded=await(await worker.fetch(req('snapshot/delta',a.token,'GET',undefined,{'X-Kelvin-Revision':second}),env)).json();assert.equal(downloaded.revision,third);assert.deepEqual(downloaded.delta.conversations.order,[next.id,changed.id]);assert.deepEqual(downloaded.delta.links,{upserts:[],removed:[]});
 assert.deepEqual(await(await worker.fetch(req('snapshot/delta',a.token,'GET',undefined,{'X-Kelvin-Revision':first}),env)).json(),{revision:third,snapshot:reordered});
 assert.deepEqual(await(await worker.fetch(req('snapshot/delta',a.token,'GET',undefined,{'X-Kelvin-Revision':third}),env)).json(),{revision:third,snapshot:null,unchanged:true});
 }finally{db.close()}
});
test('delta rejects duplicate IDs, bad order, orphan references and removal of deletion markers atomically',async()=>{
 const {db,env}=fixture();try{const a=await account(db,'apple','delta-invalid');const w=snapshot.workspaces[0],c={id:crypto.randomUUID(),workspaceID:w.id,title:'',messages:[],deletedAt:1,forgetContext:true};
 const initial={...snapshot,conversations:[c],deletedMemory:[{id:crypto.randomUUID(),workspaceID:w.id}]};let r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:initial}),env);const rev=(await r.json()).revision;
 for(const [delta,status] of [[{conversations:{upserts:[c,c],removed:[]}},400],[{conversations:{upserts:[],removed:[],order:[]}},400],[{workspaces:{upserts:[],removed:[w.id]}},400],[{conversations:{upserts:[],removed:[c.id]}},409],[{deletedMemory:{upserts:[],removed:[initial.deletedMemory[0].id],absent:true}},409],[{conversations:{upserts:[{...c,deletedAt:undefined,forgetContext:undefined,title:'resurrected'}],removed:[]}},409]]){
  r=await worker.fetch(req('snapshot/delta',a.token,'PUT',{revision:rev,delta}),env);assert.equal(r.status,status);assert.deepEqual(await(await worker.fetch(req('snapshot',a.token),env)).json(),{revision:rev,snapshot:initial});
 }
 assert.equal(db.prepare('SELECT count(*) n FROM kelvin_snapshot_delta').get().n,0);
 }finally{db.close()}
});
test('large transition falls back to full snapshot, journal is bounded and cascades on account deletion',async()=>{
 const {db,env}=fixture();try{const a=await account(db,'apple','delta-large');let r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot}),env);const rev=(await r.json()).revision;
 const c={id:crypto.randomUUID(),workspaceID:snapshot.workspaces[0].id,title:'big',messages:[1,2].map(i=>({id:crypto.randomUUID(),role:'user',text:'x'.repeat(150000),date:i}))};
 r=await worker.fetch(req('snapshot/delta',a.token,'PUT',{revision:rev,delta:{conversations:{upserts:[c],removed:[]}}}),env);assert.equal(r.status,200);const second=(await r.json()).revision;
 assert.equal(db.prepare('SELECT count(*) n FROM kelvin_snapshot_delta').get().n,0);assert.deepEqual((await(await worker.fetch(req('snapshot/delta',a.token,'GET',undefined,{'X-Kelvin-Revision':rev}),env)).json()).snapshot.conversations,[c]);
 r=await worker.fetch(req('snapshot/delta',a.token,'PUT',{revision:second,delta:{preferences:{...snapshot.preferences,useMemory:true}}}),env);assert.equal(r.status,200);assert.equal(db.prepare('SELECT count(*) n FROM kelvin_snapshot_delta').get().n,1);
 db.prepare('DELETE FROM kelvin_identity_users WHERE id=?').run(a.id);assert.equal(db.prepare('SELECT count(*) n FROM kelvin_snapshot_delta').get().n,0);
 }finally{db.close()}
});
test('a damaged optional delta journal falls back to the authoritative snapshot',async()=>{
 const {db,env}=fixture();try{const a=await account(db,'apple','delta-corrupt');let r=await worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot}),env);const rev=(await r.json()).revision;
 const updated={...snapshot,preferences:{...snapshot.preferences,useMemory:true}};r=await worker.fetch(req('snapshot/delta',a.token,'PUT',{revision:rev,delta:{preferences:updated.preferences}}),env);const next=(await r.json()).revision;
 db.prepare('UPDATE kelvin_snapshot_delta SET payload=? WHERE user_id=?').run('invalid',a.id);
 assert.deepEqual(await(await worker.fetch(req('snapshot/delta',a.token,'GET',undefined,{'X-Kelvin-Revision':rev}),env)).json(),{revision:next,snapshot:updated});
 }finally{db.close()}
});
