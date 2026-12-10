import {test} from 'node:test';import assert from 'node:assert/strict';import worker,{validSnapshot} from '../src/index.mjs';
const snapshot={version:1,workspaces:[{id:'b1913815-6761-43a5-b81e-a205217d685e',name:'Personal'}],records:[],conversations:[],preferences:{language:'ru',accent:'Black',appearance:'System',useMemory:false,useHistory:false}};
test('accepts text-only snapshot',()=>assert.ok(validSnapshot(snapshot)));
test('rejects binary/unknown properties',()=>assert.equal(validSnapshot({...snapshot,files:['base64']}),false));
test('rejects private archive',()=>assert.equal(validSnapshot({...snapshot,conversations:[{id:crypto.randomUUID(),workspaceID:snapshot.workspaces[0].id,title:'Private',messages:[],localOnly:true}]}),false));
test('anonymous cannot read another account',async()=>{const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/identity/snapshot'),{});assert.equal(r.status,401)});
test('bad JSON rejected',async()=>{const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/identity/google/start',{method:'POST',headers:{'content-type':'application/json'},body:'bad'}),{});assert.equal(r.status,400)});
import {DatabaseSync} from 'node:sqlite';
import {readFileSync} from 'node:fs';
function fixture(){const db=new DatabaseSync(':memory:');db.exec('PRAGMA foreign_keys=ON;');db.exec(readFileSync(new URL('../migrations/0001_kelvin_identity.sql',import.meta.url),'utf8'));db.exec(readFileSync(new URL('../migrations/0003_kelvin_vault_cloud.sql',import.meta.url),'utf8'));const bind=(sql,args=[])=>({bind:(...a)=>bind(sql,a),async first(){return db.prepare(sql).get(...args)??null},async all(){return {results:db.prepare(sql).all(...args)}},async run(){return {meta:{changes:Number(db.prepare(sql).run(...args).changes)}}}});const env={DB:{prepare:sql=>bind(sql),async batch(stmts){db.exec('BEGIN');try{const result=[];for(const s of stmts)result.push(await s.run());db.exec('COMMIT');return result}catch(e){db.exec('ROLLBACK');throw e}}},KELVIN_DATA_KEY:Buffer.alloc(32,7).toString('base64url')};return {db,env}}
const hashToken=async t=>Buffer.from(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(t))).toString('base64url');
async function account(db,provider,subject){const id=crypto.randomUUID(),token=Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url');db.prepare('INSERT INTO kelvin_identity_users VALUES(?,?,?,?,?)').run(id,provider,subject,null,Math.floor(Date.now()/1000));db.prepare('INSERT INTO kelvin_identity_sessions VALUES(?,?,?)').run(await hashToken(token),id,Math.floor(Date.now()/1000)+600);return {id,token}}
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
  const payload={id,code:'example-code',verifier};const response=await worker.fetch(req('google/exchange',null,'POST',payload),env);assert.equal(response.status,200);const session=await response.json();if(accountID)assert.equal(session.account.id,accountID);accountID=session.account.id;assert.equal((await worker.fetch(req('me',session.token),env)).status,200);assert.equal((await worker.fetch(req('google/exchange',null,'POST',payload),env)).status,401);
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
