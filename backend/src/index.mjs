import {workspace} from './workspace.mjs';
const enc = new TextEncoder(), dec = new TextDecoder('utf-8', {fatal:true});
const origin = 'https://api.kelvin.ac', callback = `${origin}/v1/identity/google/callback`, scheme = 'kelvin-identity://oauth';
const MAX = 24 * 1024 * 1024, CHUNK = 384 * 1024;
const b64 = a => { let raw=''; for(let i=0;i<a.length;i+=32768) raw+=String.fromCharCode(...a.subarray(i,i+32768)); return btoa(raw).replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,''); };
const unb64 = s => Uint8Array.from(atob(s.replace(/-/g,'+').replace(/_/g,'/')), x=>x.charCodeAt(0));
const random = () => b64(crypto.getRandomValues(new Uint8Array(32)));
const hash = async s => b64(new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(s))));
const now = () => Math.floor(Date.now()/1000);
const SESSION_TTL = 90 * 24 * 60 * 60;
class Failure extends Error { constructor(status,code){super(code);this.status=status;} }
const fail = (status,code) => {throw new Failure(status,code)};
const json = (x,status=200) => Response.json(x,{status,headers:{'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}});
const redirect = url => new Response(null,{status:302,headers:{Location:url,'Cache-Control':'no-store','Referrer-Policy':'no-referrer'}});
const stmt=(e,s,...p)=>e.DB.prepare(s).bind(...p);
async function body(req,limit=16384){if(!req.headers.get('content-type')?.startsWith('application/json'))fail(415,'JSON_REQUIRED'); const reader=req.body?.getReader();if(!reader)fail(400,'BODY_REQUIRED');let total=0,parts=[];while(true){const {done,value}=await reader.read();if(done)break;total+=value.length;if(total>limit){await reader.cancel();fail(413,'BODY_TOO_LARGE')}parts.push(value)}const bytes=new Uint8Array(total);let i=0;for(const p of parts){bytes.set(p,i);i+=p.length}try{return JSON.parse(dec.decode(bytes))}catch{fail(400,'INVALID_JSON')}}
const str=(s,max=512)=>typeof s==='string'&&s.length>0&&s.length<=max;
const opaque=s=>typeof s==='string'&&/^[A-Za-z0-9_-]{43}$/.test(s);
// Only canonical, unpadded base64url encodings of exactly 32 bytes are accepted.
const digest32=s=>opaque(s)&&b64(unb64(s))===s;
async function step(code, operation, status=503){
 try{return await operation()}catch(e){
  if(e instanceof Failure)throw e;
  // Log only fixed stage codes and standard exception class; never tokens, claims, or SQL parameters.
  console.error('Kelvin Identity stage failed',code,['Error','TypeError','DataError','OperationError','SyntaxError','NetworkError','NotSupportedError'].includes(e?.name)?e.name:'Other');
  fail(status,code);
 }
}
// Workers with older compatibility dates reject redirect:'error' before any HTTP request.
// manual + explicit rejection works on both old and new Workers and never forwards secrets.
const providerURLs={APPLE_KEYS:'https://appleid.apple.com/auth/keys',APPLE_TOKEN:'https://appleid.apple.com/auth/token',APPLE_REVOKE:'https://appleid.apple.com/auth/revoke',GOOGLE_KEYS:'https://www.googleapis.com/oauth2/v3/certs',GOOGLE_TOKEN:'https://oauth2.googleapis.com/token'};
async function providerFetch(stage, options={}) {
 const code=stage==='GOOGLE_TOKEN'?'GOOGLE_TOKEN_ENDPOINT_UNAVAILABLE':stage+'_UNAVAILABLE';
 return step(code,async()=>{
  const response=await globalThis.fetch(providerURLs[stage],{...options,redirect:'manual'});
  if(response.status>=300&&response.status<400){console.error('Kelvin provider redirect rejected',stage,response.status);fail(503,code)}
  if(!response.ok)console.error('Kelvin provider HTTP status',stage,response.status);
  return response;
 });
}
async function providerKeys(stage){return step(stage+'_UNAVAILABLE',async()=>{
 const response=await providerFetch(stage,{headers:{Accept:'application/json'}});
 if(!response.ok)fail(503,stage+'_UNAVAILABLE');
 const data=await response.json();if(!Array.isArray(data?.keys)||!data.keys.length)fail(503,stage+'_UNAVAILABLE');return data.keys;
})}
// No account, credentials, authorization code, or user data is involved in this read-only probe.
async function providerHealth(){
 const checks=await Promise.allSettled([providerKeys('APPLE_KEYS'),providerKeys('GOOGLE_KEYS'),(async()=>{
  const r=await providerFetch('GOOGLE_TOKEN',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded','Accept':'application/json'},body:'grant_type=authorization_code'});
  if(![400,401].includes(r.status))throw new Error('Unexpected probe status');
  const body=await r.json();if(!['invalid_request','invalid_client','invalid_grant','unauthorized_client'].includes(body?.error))throw new Error('Unexpected probe response');return true;
 })()]);
 const [appleKeys,googleKeys,googleToken]=checks.map(x=>x.status==='fulfilled');const ok=appleKeys&&googleKeys&&googleToken;
 return json({ok,appleKeys,googleKeys,googleToken},ok?200:503);
}
const jwtPart=s=>typeof s==='string'&&s.length>0&&/^[A-Za-z0-9_-]+$/.test(s)&&s.length%4!==1;
const object=x=>x!==null&&typeof x==='object'&&!Array.isArray(x);
const uuid=s=>typeof s==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s);
async function verifyJWT(token,provider,env,nonce){
 const apple=provider==='apple', prefix=apple?'APPLE':'GOOGLE', audience=apple?'com.kelvin.ac':env.GOOGLE_CLIENT_ID;
 if(!str(token,16000))fail(401,'INVALID_TOKEN');
 const pieces=token.split('.');if(pieces.length!==3||!pieces.every(jwtPart))fail(401,'INVALID_TOKEN');
 let h,p,signature;try{h=JSON.parse(dec.decode(unb64(pieces[0])));p=JSON.parse(dec.decode(unb64(pieces[1])));signature=unb64(pieces[2])}catch{fail(401,'INVALID_TOKEN')}
 if(!object(h)||!object(p)||h.alg!=='RS256'||!str(h.kid,256)||!str(p.sub,255))fail(401,'INVALID_TOKEN');
 if(!audience||p.aud!==audience)fail(401,prefix+'_AUDIENCE_MISMATCH');
 if(!(apple?p.iss==='https://appleid.apple.com':['https://accounts.google.com','accounts.google.com'].includes(p.iss)))fail(401,prefix+'_ISSUER_MISMATCH');
 if(!Number.isFinite(p.exp)||p.exp<=now()||!Number.isFinite(p.iat)||p.iat>now()+60||p.iat<now()-900)fail(401,prefix+'_TOKEN_EXPIRED');
 if(nonce!==null&&p.nonce!==nonce)fail(401,prefix+'_NONCE_MISMATCH');
 const jwks=await providerKeys(prefix+'_KEYS');
 const key=jwks.find(k=>k?.kid===h.kid&&k.kty==='RSA'&&(!k.alg||k.alg==='RS256')&&(!k.use||k.use==='sig')&&jwtPart(k.n)&&jwtPart(k.e));
 if(!key)fail(401,prefix+'_SIGNING_KEY_NOT_FOUND');
 // Import the public RSA components only, without provider-specific optional JWK fields.
 const pub=await step(prefix+'_KEY_IMPORT_FAILED',()=>crypto.subtle.importKey('jwk',{kty:'RSA',n:key.n,e:key.e,alg:'RS256',ext:true,key_ops:['verify']},{name:'RSASSA-PKCS1-v1_5',hash:'SHA-256'},false,['verify']));
 const valid=await step(prefix+'_SIGNATURE_CHECK_FAILED',()=>crypto.subtle.verify('RSASSA-PKCS1-v1_5',pub,signature,enc.encode(pieces.slice(0,2).join('.'))));
 if(!valid)fail(401,'INVALID_TOKEN');return p;
}
async function user(env,provider,p){return step('IDENTITY_ACCOUNT_WRITE_FAILED',async()=>{
 const id=crypto.randomUUID();const email=(p.email_verified===true||p.email_verified==='true')&&str(p.email,320)?p.email:null;
 await stmt(env,'INSERT INTO kelvin_identity_users(id,provider,subject,email,created_at) VALUES(?,?,?,?,?) ON CONFLICT(provider,subject) DO UPDATE SET email=COALESCE(excluded.email,kelvin_identity_users.email)',id,provider,p.sub,email,now()).run();
 const account=await stmt(env,'SELECT id,email,provider FROM kelvin_identity_users WHERE provider=? AND subject=?',provider,p.sub).first();if(!account||!uuid(account.id))fail(503,'IDENTITY_ACCOUNT_READ_FAILED');return account;
})}
// Reauthentication is bound to the currently authenticated account. A different
// Google/Apple identity must never create a new account as a side effect of deletion.
async function providerAccount(req,env,provider,claims){
 if(!req.headers.has('Authorization'))return await user(env,provider,claims);
 const {u}=await auth(req,env);
 const match=await stmt(env,'SELECT id FROM kelvin_identity_users WHERE id=? AND provider=? AND subject=?',u.id,provider,claims.sub).first();
 if(!match)fail(403,'REAUTH_ACCOUNT_MISMATCH');return u;
}
async function issue(env,u,device=null){return step('IDENTITY_SESSION_WRITE_FAILED',async()=>{
 const token=random(),digest=await hash(token),issued=now(),expires=issued+SESSION_TTL;
 await env.DB.batch([stmt(env,'INSERT INTO kelvin_identity_sessions(digest,user_id,expires) VALUES(?,?,?)',digest,u.id,expires),stmt(env,'INSERT INTO kelvin_session_security(digest,public_id,method,issued_at,identity_id,device_key,verified_at) VALUES(?,?,?,?,?,?,?)',digest,crypto.randomUUID(),device?'spyder':u.provider,issued,device?.identity_id??null,device?.device_key??null,device?issued:null)]);return {token,account:u,expiresAt:expires};
})}
async function auth(req,env){
 const token=req.headers.get('Authorization')?.match(/^Bearer ([A-Za-z0-9_-]{43})$/)?.[1];if(!token)fail(401,'SIGN_IN_REQUIRED');const digest=await hash(token);
 // Compatibility safety net for sessions issued by an old worker during rollout.
 await stmt(env,'UPDATE kelvin_identity_sessions SET expires=? WHERE digest=? AND expires=253402300799',now()+SESSION_TTL,digest).run();
 const read=()=>stmt(env,'SELECT u.id,u.email,u.provider,m.method,m.issued_at,m.identity_id,m.device_key,m.verified_at FROM kelvin_identity_sessions s JOIN kelvin_identity_users u ON u.id=s.user_id LEFT JOIN kelvin_session_security m ON m.digest=s.digest WHERE s.digest=? AND (s.expires=253402300799 OR s.expires>?)',digest,now()).first();
 let row=await read();if(!row)fail(401,'SESSION_EXPIRED');
 if(!row.method && row.provider==='spyder')fail(401,'SESSION_EXPIRED');
 if(row.method==='spyder' && now()-row.verified_at>=60){
  try{await spyVerified(env,spyConfig(env),row.identity_id,row.device_key)}catch(e){if(e instanceof Failure && e.status===401){await stmt(env,'DELETE FROM kelvin_identity_sessions WHERE digest=?',digest).run();fail(401,'SESSION_EXPIRED')}throw e}
  await stmt(env,'UPDATE kelvin_session_security SET verified_at=? WHERE digest=?',now(),digest).run();
  row=await read();if(!row)fail(401,'SESSION_EXPIRED');
 }
 // Authenticated session telemetry. Values are client-reported, never identity proof.
 const device=req.headers.get('X-Kelvin-Device'),platform=req.headers.get('X-Kelvin-Platform'),version=req.headers.get('X-Kelvin-Version');
 const safe=(v,n)=>typeof v==='string'&&v.length>0&&v.length<=n&&/^[A-Za-z0-9 .,_()+-]+$/.test(v)?v:null;
 const d=safe(device,80),p=safe(platform,40),v=safe(version,40),t=now();
 await stmt(env,'UPDATE kelvin_session_security SET last_seen_at=?,device_model=COALESCE(?,device_model),platform=COALESCE(?,platform),app_version=COALESCE(?,app_version) WHERE digest=? AND (last_seen_at IS NULL OR last_seen_at<? OR ( ? IS NOT NULL AND COALESCE(device_model,CHAR(0))<>?) OR (? IS NOT NULL AND COALESCE(platform,CHAR(0))<>?) OR (? IS NOT NULL AND COALESCE(app_version,CHAR(0))<>?))',t,d,p,v,digest,t-60,d,d,p,p,v,v).run();
 return {u:{id:row.id,email:row.email,provider:row.provider},digest,issued:row.issued_at??0};
}
async function listSessions(env,u,digest){
 const rows=await stmt(env,'SELECT m.public_id AS id,m.method,m.issued_at,CASE WHEN s.expires=253402300799 THEN NULL ELSE s.expires END AS expires,m.device_key,m.device_model,m.platform,m.app_version,m.last_seen_at, s.digest=? AS current FROM kelvin_identity_sessions s JOIN kelvin_session_security m ON m.digest=s.digest WHERE s.user_id=? AND (s.expires=253402300799 OR s.expires>?) ORDER BY current DESC,m.last_seen_at DESC,m.issued_at DESC,m.public_id',digest,u.id,now()).all();
 return json({sessions:rows.results.map(r=>({...r,current:!!r.current}))});
}
async function revokeSession(req,env,u,digest){const b=await body(req);if(!keys(b,['id'])||typeof b.id!=='string'||!(/^[a-f0-9]{32}$/.test(b.id)||uuid(b.id)))fail(400,'INVALID_SESSION_ID');
 const r=await stmt(env,'DELETE FROM kelvin_identity_sessions WHERE user_id=? AND digest<>? AND digest IN (SELECT digest FROM kelvin_session_security WHERE public_id=?)',u.id,digest,b.id).run();if(r.meta.changes!==1)fail(404,'SESSION_NOT_FOUND');return json({ok:true});}
async function revokeOtherSessions(env,u,digest){
 await stmt(env,'DELETE FROM kelvin_identity_sessions WHERE user_id=? AND digest<>?',u.id,digest).run();return json({ok:true});}
// The authorization code is single-use, supplied only on confirmed account deletion.
// Match the token's signed Apple subject against this authenticated Kelvin account.
// Apple recommends fulfilling deletion even if revocation is unavailable (TN3194).
async function revokeAppleForDeletion(env,u,code){
 if(!str(code,4096)||!str(env.APPLE_CLIENT_SECRET,4096))return false;
 try{
  const account=await stmt(env,'SELECT subject FROM kelvin_identity_users WHERE id=? AND provider=?',u.id,'apple').first();
  if(!account)return false;
  const client_id='com.kelvin.ac',client_secret=env.APPLE_CLIENT_SECRET;
  const post=(stage,form)=>providerFetch(stage,{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded','Accept':'application/json'},body:new URLSearchParams(form),signal:AbortSignal.timeout(8000)});
  const exchange=await post('APPLE_TOKEN',{client_id,client_secret,code,grant_type:'authorization_code'});
  if(!exchange.ok)return false;
  const tokens=await exchange.json();
  // The token endpoint is authenticated with our client secret. Verify its signed ID token
  // and subject; nonce checking remains mandatory for the original login challenge.
  const claims=await verifyJWT(tokens.id_token,'apple',env,null);
  if(claims.sub!==account.subject)return false;
  const refresh=str(tokens.refresh_token,8192),access=str(tokens.access_token,8192);
  if(!refresh&&!access)return false;
  const revoked=await post('APPLE_REVOKE',{client_id,client_secret,token:refresh?tokens.refresh_token:tokens.access_token,token_type_hint:refresh?'refresh_token':'access_token'});
  return revoked.ok;
 }catch{return false;}
}
async function deleteCloudAccount(req,env,u,digest,issued){
 const b=await body(req);if(!keys(b,['confirmation','appleCode'])||b.confirmation!=='DELETE_KELVIN_ACCOUNT')fail(400,'CONFIRMATION_REQUIRED');if(issued<=0||now()-issued>300)fail(403,'FRESH_SIGN_IN_REQUIRED');
 if(b.appleCode!==undefined&&(u.provider!=='apple'||!str(b.appleCode,4096)))fail(400,'INVALID_APPLE_CODE');
 const appleRevoked=u.provider==='apple'?await revokeAppleForDeletion(env,u,b.appleCode):undefined;
 const r=await env.DB.batch([stmt(env,'DELETE FROM kelvin_identity_challenges WHERE user_id=?',u.id),stmt(env,'DELETE FROM kelvin_identity_users WHERE id=? AND EXISTS(SELECT 1 FROM kelvin_identity_sessions WHERE digest=? AND user_id=? AND (expires=253402300799 OR expires>?))',u.id,digest,u.id,now())]);if(r[1].meta.changes!==1)fail(401,'SESSION_EXPIRED');return json({ok:true,appleRevoked});}

async function challenge(env,provider,verifierHash){return step('IDENTITY_CHALLENGE_WRITE_FAILED',async()=>{
 const id=random(),nonce=random();await env.DB.batch([stmt(env,'DELETE FROM kelvin_identity_challenges WHERE expires<?',now()),stmt(env,'INSERT INTO kelvin_identity_challenges(id,provider,nonce,verifier_hash,expires) VALUES(?,?,?,?,?)',id,provider,nonce,verifierHash,now()+600)]);return {id,nonce};
})}
async function findChallenge(env,id,provider){return step('IDENTITY_CHALLENGE_READ_FAILED',()=>stmt(env,'SELECT id,nonce,verifier_hash FROM kelvin_identity_challenges WHERE id=? AND provider=? AND expires>?',id,provider,now()).first())}
async function take(env,id,provider){return step('IDENTITY_CHALLENGE_CONSUME_FAILED',async()=>{
 const c=await findChallenge(env,id,provider);if(!c)return null;
 // Conditional DELETE + affected-row check ensures only one caller can consume a challenge.
 const result=await stmt(env,'DELETE FROM kelvin_identity_challenges WHERE id=? AND provider=? AND nonce=? AND expires>?',id,provider,c.nonce,now()).run();
 return result.meta.changes===1?c:null;
})}
async function dataKey(env){if(!opaque(env.KELVIN_DATA_KEY))fail(503,'DATA_KEY_NOT_CONFIGURED');return crypto.subtle.importKey('raw',unb64(env.KELVIN_DATA_KEY),'AES-GCM',false,['encrypt','decrypt'])}
async function seal(key,bytes,aad){const iv=crypto.getRandomValues(new Uint8Array(12));const cipher=new Uint8Array(await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:enc.encode(aad)},key,bytes));return b64(iv)+'.'+b64(cipher)}
async function open(key,value,aad){const [iv,cipher]=value.split('.');return new Uint8Array(await crypto.subtle.decrypt({name:'AES-GCM',iv:unb64(iv),additionalData:enc.encode(aad)},key,unb64(cipher)))}
// Strict structure, only text and attachment metadata. Reject arbitrary keys / binary fields.
const keys=(x,allowed)=>x&&typeof x==='object'&&!Array.isArray(x)&&Object.keys(x).every(k=>allowed.includes(k));
const text=(x,max)=>typeof x==='string'&&enc.encode(x).length<=max;
const array=(x,max)=>Array.isArray(x)&&x.length<=max;
const date=x=>typeof x==='number'&&Number.isFinite(x);
const optBool=x=>x===undefined||typeof x==='boolean';
function validAnswerMeta(m){
 const optional=['responseModel','answerSources','replyToID','alternativeOfID','feedback','checklistState'];
 if(m.role!=='assistant')return optional.every(k=>m[k]===undefined);
 if(m.responseModel!==undefined&&(typeof m.responseModel!=='string'||!/^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$/.test(m.responseModel)))return false;
 if(m.replyToID!==undefined&&!uuid(m.replyToID))return false;
 if(m.alternativeOfID!==undefined&&(!uuid(m.alternativeOfID)||!uuid(m.replyToID)))return false;
 if(m.feedback!==undefined&&![-1,0,1].includes(m.feedback))return false;
 if(m.checklistState!==undefined){const v=m.checklistState;if(!v||typeof v!=='object'||Array.isArray(v)||Object.keys(v).length>512||!Object.entries(v).every(([k,b])=>/^[0-9.]{1,100}$/.test(k)&&typeof b==='boolean'))return false;}
 if(m.answerSources!==undefined){if(!array(m.answerSources,64))return false;for(const source of m.answerSources){if(!keys(source,['kind','title','url','recordID'])||!['web','memory','chat'].includes(source.kind)||!text(source.title,1000))return false;if(source.kind==='web'){if(!text(source.url,2048)||source.recordID!==undefined)return false;try{const u=new URL(source.url);if(u.protocol!=='https:'||!u.hostname||u.username||u.password)return false;}catch{return false;}}else if(!uuid(source.recordID)||source.url!==undefined)return false;}}
 return true;
}
function validSnapshot(s){
 if(!keys(s,['version','workspaces','records','conversations','links','deletedMemory','preferences'])||s.version!==1||!array(s.workspaces,1000)||!array(s.records,10000)||!array(s.conversations,10000)||!array(s.links??[],10000)||!array(s.deletedMemory??[],100000))return false;
 const ws=new Set(s.workspaces.map(w=>w?.id));if(ws.size!==s.workspaces.length||!s.workspaces.every(w=>keys(w,['id','name'])&&uuid(w.id)&&text(w.name,480)))return false;
 const ids=new Set();const unique=id=>uuid(id)&&!ids.has(id)&&(ids.add(id),true);
 for(const r of s.records){if(!keys(r,['id','workspaceID','category','source','createdAt','text','updatedAt','confirmed','confidence','shareWithModels','revisions','sourceConversationIDs','sourceMessageID','supersedesID','replacementUpdatedAt','supersededByID','suggestedRelatedIDs'])||!unique(r.id)||!ws.has(r.workspaceID)||!text(r.category,80)||!text(r.source,1000)||!text(r.text,100000)||!date(r.createdAt)||!date(r.updatedAt)||typeof r.confirmed!=='boolean'||typeof r.shareWithModels!=='boolean'||typeof r.confidence!=='number'||r.confidence<0||r.confidence>1||(r.sourceConversationIDs!==undefined&&(!array(r.sourceConversationIDs,10000)||!r.sourceConversationIDs.every(uuid)||new Set(r.sourceConversationIDs).size!==r.sourceConversationIDs.length))||(r.sourceMessageID!==undefined&&(!uuid(r.sourceMessageID)||!(r.sourceConversationIDs??[]).length))||(r.supersedesID!==undefined&&(!uuid(r.supersedesID)||r.supersedesID===r.id))||(r.supersededByID!==undefined&&(!uuid(r.supersededByID)||r.supersededByID===r.id||r.shareWithModels))||(r.replacementUpdatedAt!==undefined&&(!date(r.replacementUpdatedAt)||r.supersedesID===undefined||r.confirmed))||(r.suggestedRelatedIDs!==undefined&&(!array(r.suggestedRelatedIDs,5)||!r.suggestedRelatedIDs.every(id=>uuid(id)&&id!==r.id)||new Set(r.suggestedRelatedIDs).size!==r.suggestedRelatedIDs.length||r.confirmed))||(r.source==='model-suggestion'&&!r.confirmed&&(r.shareWithModels||r.sourceMessageID===undefined||(r.sourceConversationIDs??[]).length!==1||(r.supersedesID!==undefined&&r.replacementUpdatedAt===undefined)))||!array(r.revisions,10000)||!r.revisions.every(v=>keys(v,['text','date'])&&text(v.text,100000)&&date(v.date)))return false}
 for(const c of s.conversations){if(!keys(c,['id','workspaceID','title','messages','pinned','archived','localOnly','vaultOnly','deletedAt','forgetContext','continuedFrom','continuedThrough'])||!unique(c.id)||!ws.has(c.workspaceID)||!text(c.title,800)||c.localOnly===true||c.vaultOnly===true||!optBool(c.vaultOnly)||!optBool(c.localOnly)||!optBool(c.pinned)||!optBool(c.archived)||!array(c.messages,30000)||!optBool(c.forgetContext)||(c.continuedFrom!==undefined&&(!uuid(c.continuedFrom)||c.continuedFrom===c.id))||(c.continuedThrough!==undefined&&(!uuid(c.continuedThrough)||c.continuedFrom===undefined))||(c.deletedAt!==undefined&&(!date(c.deletedAt)||c.title!==''||c.messages.length!==0||c.continuedFrom!==undefined))||(c.forgetContext!==undefined&&c.deletedAt===undefined))return false;for(const m of c.messages){if(!keys(m,['id','role','text','date','voiceTone','attachments','vaultCardIDs','protectedAttachmentCount','responseModel','answerSources','replyToID','alternativeOfID','feedback','checklistState'])||!unique(m.id)||!['user','assistant'].includes(m.role)||!text(m.text,200000)||!date(m.date)||(m.voiceTone!==undefined&&!text(m.voiceTone,50))||!validAnswerMeta(m)||!array(m.attachments??[],20)||!array(m.vaultCardIDs??[],20)||(m.vaultCardIDs!==undefined&&(m.role!=='assistant'||!m.vaultCardIDs.every(uuid)||new Set(m.vaultCardIDs).size!==m.vaultCardIDs.length))||(m.protectedAttachmentCount!==undefined&&(m.role!=='user'||!Number.isSafeInteger(m.protectedAttachmentCount)||m.protectedAttachmentCount<1||m.protectedAttachmentCount>12)))return false;for(const a of m.attachments??[]){if(!keys(a,['id','name','byteCount','type','sha256'])||!unique(a.id)||!text(a.name,1024)||!text(a.type,256)||!Number.isSafeInteger(a.byteCount)||a.byteCount<0||a.byteCount>100*1024*1024||!opaque(a.sha256))return false}}}
 const deletedMemory=new Set();for(const d of s.deletedMemory??[]){if(!keys(d,['id','workspaceID'])||!unique(d.id)||!ws.has(d.workspaceID))return false;deletedMemory.add(d.id)}
 if(s.records.some(r=>!r.confirmed&&deletedMemory.has(r.supersedesID)))return false;
 const chats=new Map(s.conversations.map(c=>[c.id,c]));
 const records=new Map(s.records.map(r=>[r.id,r]));
 for(const r of s.records){
  for(const id of [r.supersedesID,r.supersededByID,...(r.suggestedRelatedIDs??[])])if(id!==undefined&&records.has(id)&&records.get(id).workspaceID!==r.workspaceID)return false;
  if(r.sourceMessageID!==undefined){const c=chats.get(r.sourceConversationIDs[0]);if(c&&c.workspaceID!==r.workspaceID)return false;if(c&&c.deletedAt===undefined&&!c.messages.some(m=>m.id===r.sourceMessageID&&m.role==='user'&&m.protectedAttachmentCount===undefined&&!(m.attachments??[]).length))return false;if(!r.confirmed&&r.source==='model-suggestion'&&(!c||c.deletedAt!==undefined))return false;}
 }
 for(const c of s.conversations){
   if(c.continuedThrough!==undefined){const parent=chats.get(c.continuedFrom);if(!parent||parent.workspaceID!==c.workspaceID||parent.deletedAt!==undefined||!parent.messages.some(m=>m.id===c.continuedThrough&&m.role==='assistant'))return false;}
   const earlier=new Map();for(const m of c.messages){if(m.replyToID!==undefined&&earlier.get(m.replyToID)?.role!=='user')return false;if(m.alternativeOfID!==undefined){const original=earlier.get(m.alternativeOfID);if(original?.role!=='assistant'||(original.replyToID!==undefined&&original.replyToID!==m.replyToID))return false;}earlier.set(m.id,m);}
 }
 const deleted=new Set(s.conversations.filter(c=>c.deletedAt!==undefined).map(c=>c.id));const forgotten=new Set(s.conversations.filter(c=>c.deletedAt!==undefined&&c.forgetContext===true).map(c=>c.id));
 if(s.conversations.some(c=>c.continuedFrom!==undefined&&deleted.has(c.continuedFrom))||s.records.some(r=>(r.sourceConversationIDs??[]).some(id=>forgotten.has(id))))return false;
 for(const l of s.links??[]){if(!keys(l,['id','workspaceID','from','to','relation'])||!unique(l.id)||!ws.has(l.workspaceID)||!uuid(l.from)||!uuid(l.to)||deletedMemory.has(l.from)||deletedMemory.has(l.to)||!text(l.relation,960))return false}
 const p=s.preferences;return keys(p,['language','accent','appearance','useMemory','useHistory','useRelatedHistory','suggestMemory'])&&['ru','en'].includes(p.language)&&text(p.accent,80)&&['System','Light','Dark'].includes(p.appearance)&&typeof p.useMemory==='boolean'&&typeof p.useHistory==='boolean'&&optBool(p.useRelatedHistory)&&optBool(p.suggestMemory);
}
async function getSnapshot(env,u,known){if(known&&uuid(known)){const current=await stmt(env,'SELECT revision FROM kelvin_identity_snapshots WHERE user_id=?',u.id).first();if(current?.revision===known)return json({revision:known,snapshot:null,unchanged:true})}const rows=(await stmt(env,'SELECT s.revision,c.part,c.payload FROM kelvin_identity_snapshots s LEFT JOIN kelvin_identity_chunks c ON c.user_id=s.user_id AND c.revision=s.revision WHERE s.user_id=? ORDER BY c.part',u.id).all()).results;if(!rows.length)return json({revision:'0',snapshot:null});const key=await dataKey(env);const revision=rows[0].revision;let parts=[],size=0;for(const r of rows){if(r.part!==parts.length)fail(500,'SNAPSHOT_CORRUPT');const part=await open(key,r.payload,`${u.id}:${revision}:${r.part}`);parts.push(part);size+=part.length}if(size>MAX)fail(500,'SNAPSHOT_CORRUPT');const bytes=new Uint8Array(size);let i=0;for(const p of parts){bytes.set(p,i);i+=p.length}return json({revision,snapshot:JSON.parse(dec.decode(bytes))})}
// Version 2 transport: bounded, ordered record patches. The legacy snapshot remains authoritative.
const deltaCollections=['workspaces','records','conversations','links','deletedMemory'];
const optionalCollection=k=>k==='links'||k==='deletedMemory';
const canonical=x=>Array.isArray(x)?x.map(canonical):x&&typeof x==='object'?Object.fromEntries(Object.keys(x).sort().map(k=>[k,canonical(x[k])])):x;
const same=(a,b)=>JSON.stringify(canonical(a))===JSON.stringify(canonical(b));
function makeDelta(before,after){const patch={};for(const k of deltaCollections){
 if(same(before[k],after[k]))continue;const a=before[k]??[],b=after[k]??[],byID=new Map(a.map(x=>[x.id,x])),target=new Set(b.map(x=>x.id));
 const upserts=b.filter(x=>!same(byID.get(x.id),x)),removed=a.filter(x=>!target.has(x.id)).map(x=>x.id);
 const natural=[...a.filter(x=>target.has(x.id)).map(x=>x.id),...upserts.filter(x=>!byID.has(x.id)).map(x=>x.id)],order=b.map(x=>x.id);
 patch[k]={upserts,removed,...(!same(natural,order)?{order}:{}),...(after[k]===undefined?{absent:true}:{})};
 }if(!same(before.preferences,after.preferences))patch.preferences=after.preferences;return patch;}
function applyDelta(before,patch){
 if(!keys(patch,[...deltaCollections,'preferences']))fail(400,'INVALID_DELTA');const result={...before};
 for(const k of deltaCollections){if(patch[k]===undefined)continue;const p=patch[k];if(!keys(p,['upserts','removed','order','absent'])||!array(p.upserts,100000)||!array(p.removed,100000)||!p.removed.every(uuid)||!p.upserts.every(x=>x&&uuid(x.id))||!optBool(p.absent)||(p.absent===true&&!optionalCollection(k)))fail(400,'INVALID_DELTA');
 const map=new Map((before[k]??[]).map(x=>[x.id,x])),seen=new Set();for(const id of p.removed){if(seen.has(id)||!map.has(id))fail(400,'INVALID_DELTA');seen.add(id);map.delete(id)}
 for(const item of p.upserts){if(seen.has(item.id))fail(400,'INVALID_DELTA');seen.add(item.id);map.set(item.id,item)}
 let order=[...map.keys()];if(p.order!==undefined){if(!array(p.order,100000)||p.order.length!==map.size||new Set(p.order).size!==map.size||!p.order.every(id=>map.has(id)))fail(400,'INVALID_DELTA');order=p.order}
 if(p.absent===true){if(map.size)fail(400,'INVALID_DELTA');delete result[k]}else result[k]=order.map(id=>map.get(id));
 }if(patch.preferences!==undefined)result.preferences=patch.preferences;if(!validSnapshot(result))fail(400,'INVALID_SNAPSHOT');return result;
}
async function getDelta(env,u,known){
 if(known&&uuid(known)){const row=await stmt(env,'SELECT d.base_revision,d.revision,d.payload FROM kelvin_snapshot_delta d JOIN kelvin_identity_snapshots s ON s.user_id=d.user_id AND s.revision=d.revision WHERE d.user_id=? AND d.base_revision=?',u.id,known).first();if(row){try{const bytes=await open(await dataKey(env),row.payload,`${u.id}:delta:${known}:${row.revision}`);return json({revision:row.revision,baseRevision:known,delta:JSON.parse(dec.decode(bytes))})}catch{return getSnapshot(env,u,null)}}}
 return getSnapshot(env,u,known);
}
async function putDelta(req,env,u){const b=await body(req,MAX+4096);if(!keys(b,['revision','delta'])||!uuid(b.revision))fail(400,'INVALID_DELTA');const previous=await (await getSnapshot(env,u,null)).json();if(previous.revision!==b.revision||!previous.snapshot)fail(409,'SYNC_CONFLICT');return writeSnapshot(env,u,{revision:b.revision,snapshot:applyDelta(previous.snapshot,b.delta)},previous,b.delta);}
async function putSnapshot(req,env,u){const b=await body(req,MAX+4096);if(!keys(b,['revision','snapshot'])||!(b.revision==='0'||uuid(b.revision))||!validSnapshot(b.snapshot))fail(400,'INVALID_SNAPSHOT');const previous=b.revision==='0'?null:await (await getSnapshot(env,u,null)).json();return writeSnapshot(env,u,b,previous,null);}
async function writeSnapshot(env,u,b,previous,suppliedDelta){
 // Preserve deletion markers, including for older clients.
 if(b.revision!=='0'){if(previous?.revision!==b.revision)fail(409,'SYNC_CONFLICT');const nextByID=new Map(b.snapshot.conversations.map(c=>[c.id,c]));for(const prior of previous.snapshot?.conversations??[]){if(prior.deletedAt===undefined)continue;const next=nextByID.get(prior.id);if(!next||next.deletedAt===undefined||next.workspaceID!==prior.workspaceID||(prior.forgetContext===true&&next.forgetContext!==true))fail(409,'DELETION_CONFLICT')}const memoryMarkers=new Map((b.snapshot.deletedMemory??[]).map(d=>[d.id,d.workspaceID]));for(const d of previous.snapshot?.deletedMemory??[]){if(memoryMarkers.get(d.id)!==d.workspaceID)fail(409,'DELETION_CONFLICT')}}
 const bytes=enc.encode(JSON.stringify(b.snapshot));if(bytes.length>MAX)fail(413,'SNAPSHOT_LIMIT');const next=crypto.randomUUID(),key=await dataKey(env);const statements=[stmt(env,"INSERT INTO kelvin_identity_snapshots(user_id,revision) SELECT ?,'0' WHERE ?='0' ON CONFLICT(user_id) DO NOTHING",u.id,b.revision),stmt(env,'UPDATE kelvin_identity_snapshots SET revision=? WHERE user_id=? AND revision=?',next,u.id,b.revision),stmt(env,'DELETE FROM kelvin_identity_chunks WHERE user_id=? AND EXISTS(SELECT 1 FROM kelvin_identity_snapshots WHERE user_id=? AND revision=?)',u.id,u.id,next)];for(let i=0,part=0;i<bytes.length;i+=CHUNK,part++){const sealed=await seal(key,bytes.slice(i,i+CHUNK),`${u.id}:${next}:${part}`);statements.push(stmt(env,'INSERT INTO kelvin_identity_chunks(user_id,revision,part,payload) SELECT ?,?,?,? WHERE EXISTS(SELECT 1 FROM kelvin_identity_snapshots WHERE user_id=? AND revision=?)',u.id,next,part,sealed,u.id,next))}// Keep only the latest bounded delta, encrypted with the existing server memory key.
 {
  statements.push(stmt(env,'DELETE FROM kelvin_snapshot_delta WHERE user_id=? AND EXISTS(SELECT 1 FROM kelvin_identity_snapshots WHERE user_id=? AND revision=?)',u.id,u.id,next));
  if(previous?.snapshot){const patch=suppliedDelta??(bytes.length<=4*1024*1024&&JSON.stringify(previous.snapshot).length<=4*1024*1024?makeDelta(previous.snapshot,b.snapshot):null);const payload=patch===null?null:enc.encode(JSON.stringify(patch));if(payload&&payload.length<=256*1024){const sealed=await seal(key,payload,`${u.id}:delta:${b.revision}:${next}`);statements.push(stmt(env,'INSERT INTO kelvin_snapshot_delta(user_id,base_revision,revision,payload) SELECT ?,?,?,? WHERE EXISTS(SELECT 1 FROM kelvin_identity_snapshots WHERE user_id=? AND revision=?)',u.id,b.revision,next,sealed,u.id,next))}}
 }
 const results=await env.DB.batch(statements);if(results[1].meta.changes!==1)fail(409,'SYNC_CONFLICT');return json({revision:next})}
// Vault v1 accepts only opaque client ciphertext. Never use the server-side memory key here.
const VAULT_MAX = 700 * 1024;
async function getVaultCloud(env,u){
 const row=await stmt(env,'SELECT revision,ciphertext FROM kelvin_vault_cloud WHERE user_id=?',u.id).first();
 return json(row??{revision:0,ciphertext:null});
}
async function putVaultCloud(req,env,u){
 const b=await body(req,VAULT_MAX+1024);
 if(!keys(b,['revision','ciphertext'])||!Number.isSafeInteger(b.revision)||b.revision<0||b.revision>=Number.MAX_SAFE_INTEGER-1||typeof b.ciphertext!=='string'||b.ciphertext.length<40||b.ciphertext.length>VAULT_MAX||!/^[A-Za-z0-9_-]+$/.test(b.ciphertext))fail(400,'INVALID_VAULT_ENVELOPE');
 let raw;try{raw=unb64(b.ciphertext)}catch{fail(400,'INVALID_VAULT_ENVELOPE')}
 if(raw.length<29||raw.length>512*1024+28||b64(raw)!==b.ciphertext)fail(400,'INVALID_VAULT_ENVELOPE');
 const next=b.revision+1;
 const result=b.revision===0?await stmt(env,'INSERT INTO kelvin_vault_cloud(user_id,revision,ciphertext) VALUES(?,?,?) ON CONFLICT(user_id) DO NOTHING',u.id,next,b.ciphertext).run():await stmt(env,'UPDATE kelvin_vault_cloud SET revision=?,ciphertext=? WHERE user_id=? AND revision=?',next,b.ciphertext,u.id,b.revision).run();
 if(result.meta.changes!==1)fail(409,'VAULT_SYNC_CONFLICT');
 return json({revision:next});
}
// Spyder Identity: network authority is independently verified by an operator-owned
// Light Node service. Never accept a client-supplied height or root certificate alone.
const spyHex=(s,n=32)=>typeof s==='string'&&s.length===n*2&&/^[0-9a-f]+$/.test(s);
const spyBytes=s=>Uint8Array.from(s.match(/../g),v=>parseInt(v,16));
const spyJoin=(...parts)=>{const out=new Uint8Array(parts.reduce((n,p)=>n+p.length,0));let i=0;for(const p of parts){out.set(p,i);i+=p.length}return out};
const spyNumber=(n,len)=>{const v=new Uint8Array(len),d=new DataView(v.buffer);if(len===4)d.setUint32(0,n);else d.setBigUint64(0,BigInt(n));return v};
const spyField=s=>{const v=enc.encode(s);return spyJoin(spyNumber(v.length,4),v)};
const spyAudience='https://api.kelvin.ac';
function spyConfig(env){
 if(!str(env.SPYDER_VERIFIER_URL,512)||!str(env.SPYDER_VERIFIER_TOKEN,512)||env.SPYDER_VERIFIER_TOKEN.length<32||!spyHex(env.SPYDER_GENESIS_HASH))fail(503,'SPYDER_NOT_CONFIGURED');
 let u;try{u=new URL(env.SPYDER_VERIFIER_URL)}catch{fail(503,'SPYDER_NOT_CONFIGURED')}
 if(u.protocol!=='https:'||u.username||u.password||u.search||u.hash)fail(503,'SPYDER_NOT_CONFIGURED');
 return {url:u.toString(),chain:'spider-names-devnet-1',genesis:env.SPYDER_GENESIS_HASH};
}
async function spyVerified(env,cfg,identity,device){return step('SPYDER_VERIFIER_UNAVAILABLE',async()=>{
 const r=await fetch(cfg.url,{method:'POST',redirect:'manual',headers:{'Content-Type':'application/json','Authorization':'Bearer '+env.SPYDER_VERIFIER_TOKEN},body:JSON.stringify({chain_id:cfg.chain,genesis_hash:cfg.genesis,identity_id:identity,device_key:device,role:'kelvin'})});
 if(r.status===403||r.status===404)fail(401,'SPYDER_DEVICE_NOT_ACTIVE');if(!r.ok)fail(503,'SPYDER_VERIFIER_UNAVAILABLE');
 const raw=await r.text();if(raw.length>8192)fail(503,'SPYDER_VERIFIER_INVALID');const v=JSON.parse(raw);
 if(v.chain_id!==cfg.chain||v.genesis_hash!==cfg.genesis||v.identity_id!==identity||v.device_key!==device||v.role!=='kelvin'||v.active!==true||!Number.isSafeInteger(v.height)||v.height<1||!Number.isSafeInteger(v.timestamp_ms)||v.timestamp_ms>Date.now()+30000||Date.now()-v.timestamp_ms>120000)fail(401,'SPYDER_DEVICE_NOT_VERIFIED');
 return v;
})}
function spyMessage(c){return spyJoin(enc.encode('SPIDER/IDENTITY/SESSION/V1\0'),spyField(c.chain_id),spyBytes(c.genesis_hash),spyBytes(c.identity_id),spyBytes(c.device_key),Uint8Array.of(2),spyField(c.audience),spyBytes(c.nonce),spyNumber(c.issued_at,8),spyNumber(c.expires_at,8),spyNumber(c.minimum_height,8))}
async function spyChallenge(req,env){const cfg=spyConfig(env),b=await body(req);if(!keys(b,['identity_id','device_key','role'])||!spyHex(b.identity_id)||!spyHex(b.device_key)||b.identity_id===b.device_key||b.role!=='kelvin')fail(400,'INVALID_SPYDER_DEVICE');
 const linkedSession=req.headers.has('Authorization')?await auth(req,env):null;const link=linkedSession?.u.id??null;
 const verified=await spyVerified(env,cfg,b.identity_id,b.device_key),issued=now(),nonce=Array.from(crypto.getRandomValues(new Uint8Array(32)),x=>x.toString(16).padStart(2,'0')).join('');
 const c={chain_id:cfg.chain,genesis_hash:cfg.genesis,identity_id:b.identity_id,device_key:b.device_key,role:'kelvin',audience:spyAudience,nonce,issued_at:issued,expires_at:issued+120,minimum_height:verified.height};
 await env.DB.batch([stmt(env,'DELETE FROM kelvin_spyder_challenges WHERE expires<=?',issued),stmt(env,'INSERT INTO kelvin_spyder_challenges(nonce,payload,expires,link_user,link_session) VALUES(?,?,?,?,?)',nonce,JSON.stringify(c),c.expires_at,link,linkedSession?.digest??null)]);return json(c);
}
async function spyExchange(req,env){const cfg=spyConfig(env),b=await body(req);if(!keys(b,['challenge','signature'])||!spyHex(b?.challenge?.nonce)||!spyHex(b.signature,64))fail(400,'INVALID_SPYDER_PROOF');
 const row=await stmt(env,'SELECT payload,link_user,link_session FROM kelvin_spyder_challenges WHERE nonce=? AND expires>?',b.challenge.nonce,now()).first();if(!row)fail(401,'CHALLENGE_EXPIRED');
 const consumed=await stmt(env,'DELETE FROM kelvin_spyder_challenges WHERE nonce=? AND expires>?',b.challenge.nonce,now()).run();if(consumed.meta.changes!==1)fail(401,'CHALLENGE_EXPIRED');
 const c=JSON.parse(row.payload),sent=b.challenge;if(!keys(sent,Object.keys(c))||Object.keys(c).some(k=>sent[k]!==c[k])||c.chain_id!==cfg.chain||c.genesis_hash!==cfg.genesis||c.audience!==spyAudience||c.expires_at<=now())fail(401,'SPYDER_CHALLENGE_MISMATCH');
 const linkAuth=req.headers.has('Authorization')?await auth(req,env):null;const linked=linkAuth?.u.id??null;if(linked!==row.link_user||(linkAuth?.digest??null)!==row.link_session)fail(401,'SPYDER_LINK_SESSION_MISMATCH');
 const k=await crypto.subtle.importKey('raw',spyBytes(c.device_key),'Ed25519',false,['verify']).catch(()=>fail(401,'SPYDER_INVALID_KEY'));
 if(!await crypto.subtle.verify('Ed25519',k,spyBytes(b.signature),spyMessage(c)))fail(401,'SPYDER_SIGNATURE_INVALID');
 const v=await spyVerified(env,cfg,c.identity_id,c.device_key);if(v.height<c.minimum_height||c.expires_at<=now())fail(401,'SPYDER_STATE_STALE');
 // Preserve existing Kelvin UUID when linking. Never merge an already-owned identity.
 const existing=await stmt(env,'SELECT user_id FROM kelvin_spyder_links WHERE identity_id=?',c.identity_id).first();
 if(linked){if(existing&&existing.user_id!==linked)fail(409,'SPYDER_ALREADY_LINKED');
  const other=await stmt(env,'SELECT identity_id FROM kelvin_spyder_links WHERE user_id=?',linked).first();if(other&&other.identity_id!==c.identity_id)fail(409,'KELVIN_ALREADY_LINKED');
  await stmt(env,'INSERT INTO kelvin_spyder_links(identity_id,user_id) VALUES(?,?) ON CONFLICT DO NOTHING',c.identity_id,linked).run();
  const check=await stmt(env,'SELECT user_id FROM kelvin_spyder_links WHERE identity_id=?',c.identity_id).first();if(check?.user_id!==linked)fail(409,'SPYDER_ALREADY_LINKED');return json({ok:true});
 }
 // New account creation and link are atomic. Use an immutable identity, not its domain.
 if(!existing){const id=crypto.randomUUID();await env.DB.batch([stmt(env,'INSERT INTO kelvin_identity_users(id,provider,subject,email,created_at) SELECT ?,?,?,NULL,? WHERE NOT EXISTS(SELECT 1 FROM kelvin_spyder_links WHERE identity_id=?) ON CONFLICT(provider,subject) DO NOTHING',id,'spyder',c.identity_id,now(),c.identity_id),stmt(env,'INSERT INTO kelvin_spyder_links(identity_id,user_id) SELECT ?,id FROM kelvin_identity_users WHERE provider=? AND subject=? ON CONFLICT DO NOTHING',c.identity_id,'spyder',c.identity_id)]);}
 const account=await stmt(env,'SELECT u.id,u.email,u.provider FROM kelvin_spyder_links l JOIN kelvin_identity_users u ON u.id=l.user_id WHERE l.identity_id=?',c.identity_id).first();if(!account)fail(503,'SPYDER_ACCOUNT_READ_FAILED');return json(await issue(env,account,c));
}
async function spyProfile(req,env){const {u}=await auth(req,env);const link=await stmt(env,'SELECT identity_id FROM kelvin_spyder_links WHERE user_id=?',u.id).first();return json({identity_id:link?.identity_id??null});}

export default {async fetch(req,env){try{const url=new URL(req.url),p=url.pathname,m=req.method;
 if(p.startsWith('/v1/workspace/'))return await workspace(req,env,{auth,body,stmt,fail,json,random,hash,now,dataKey,seal,open,enc,dec,uuid,digest32});
 if(p==='/v1/identity/health'&&m==='GET'){await stmt(env,'SELECT id FROM kelvin_identity_users LIMIT 1').first();await dataKey(env);return json({ok:true,service:'kelvin-backend',database:true,google:!!(env.GOOGLE_CLIENT_ID&&env.GOOGLE_CLIENT_SECRET)})}
 if(p==='/v1/identity/provider-health'&&m==='GET')return await providerHealth();
 if(p==='/v1/identity/spyder/status'&&m==='GET'){const cfg=spyConfig(env);return json({configured:true,chain_id:cfg.chain,genesis_hash:cfg.genesis})}
 if(p==='/v1/identity/spyder/challenge'&&m==='POST')return await spyChallenge(req,env);
 if(p==='/v1/identity/spyder/exchange'&&m==='POST')return await spyExchange(req,env);
 if(p==='/v1/identity/spyder/profile'&&m==='GET')return await spyProfile(req,env);
 if(p==='/v1/identity/apple/challenge'&&m==='POST')return json(await challenge(env,'apple',null));
 if(p==='/v1/identity/apple'&&m==='POST'){const b=await body(req);if(!opaque(b?.id))fail(400,'INVALID_CHALLENGE');const c=await take(env,b.id,'apple');if(!c)fail(401,'CHALLENGE_EXPIRED');return json(await issue(env,await providerAccount(req,env,'apple',await verifyJWT(b.token,'apple',env,c.nonce))))}
 if(p==='/v1/identity/google/start'&&m==='POST'){const b=await body(req);if(!digest32(b?.verifierHash))fail(400,'INVALID_VERIFIER');if(!env.GOOGLE_CLIENT_ID||!env.GOOGLE_CLIENT_SECRET)fail(503,'GOOGLE_NOT_CONFIGURED');const c=await challenge(env,'google',b.verifierHash);const u=new URL('https://accounts.google.com/o/oauth2/v2/auth');u.search=new URLSearchParams({client_id:env.GOOGLE_CLIENT_ID,redirect_uri:callback,response_type:'code',scope:'openid email profile',state:c.id,nonce:c.nonce,code_challenge:b.verifierHash,code_challenge_method:'S256',prompt:'select_account'});return json({url:u.toString()})}
 if(p==='/v1/identity/google/callback'&&m==='GET'){const id=url.searchParams.get('state'),code=url.searchParams.get('code');if(!opaque(id)||!str(code,4096))return redirect(`${scheme}?error=cancelled`);const c=await findChallenge(env,id,'google');if(!c)return redirect(`${scheme}?error=expired`);return redirect(`${scheme}?${new URLSearchParams({id,code})}`)}
 if(p==='/v1/identity/google/exchange'&&m==='POST'){const b=await body(req);if(!opaque(b?.id)||!digest32(b.verifier)||!str(b.code,4096))fail(400,'INVALID_EXCHANGE');const c=await findChallenge(env,b.id,'google');if(!c||c.verifier_hash!==await hash(b.verifier))fail(401,'INVALID_VERIFIER');if(!await take(env,b.id,'google'))fail(401,'CHALLENGE_EXPIRED');const tokens=await step('GOOGLE_TOKEN_ENDPOINT_UNAVAILABLE',async()=>{const response=await providerFetch('GOOGLE_TOKEN',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded','Accept':'application/json'},body:new URLSearchParams({code:b.code,client_id:env.GOOGLE_CLIENT_ID,client_secret:env.GOOGLE_CLIENT_SECRET,redirect_uri:callback,grant_type:'authorization_code',code_verifier:b.verifier})});if(!response.ok){if(response.status>=500||response.status===429)fail(503,'GOOGLE_TOKEN_ENDPOINT_UNAVAILABLE');let error;try{error=(await response.json())?.error}catch{};if(error==='invalid_client'||error==='unauthorized_client')fail(503,'GOOGLE_CLIENT_CONFIGURATION_INVALID');if(error==='invalid_grant')fail(401,'GOOGLE_AUTHORIZATION_CODE_INVALID');fail(401,'GOOGLE_EXCHANGE_FAILED')}return response.json()});return json(await issue(env,await providerAccount(req,env,'google',await verifyJWT(tokens?.id_token,'google',env,c.nonce))))}
 if(p.startsWith('/v1/identity/')){const {u,digest,issued}=await auth(req,env);if(p==='/v1/identity/sessions'&&m==='GET')return await listSessions(env,u,digest);if(p==='/v1/identity/sessions/revoke'&&m==='POST')return await revokeSession(req,env,u,digest);if(p==='/v1/identity/sessions/revoke-others'&&m==='POST')return await revokeOtherSessions(env,u,digest);if(p==='/v1/identity/account/delete'&&m==='POST')return await deleteCloudAccount(req,env,u,digest,issued);if(p==='/v1/identity/me'&&m==='GET')return json(u);if(p==='/v1/identity/logout'&&m==='POST'){await stmt(env,'DELETE FROM kelvin_identity_sessions WHERE digest=?',digest).run();return json({ok:true})}if(p==='/v1/identity/vault'&&m==='GET')return await getVaultCloud(env,u);if(p==='/v1/identity/vault'&&m==='PUT')return await putVaultCloud(req,env,u);if(p==='/v1/identity/snapshot/delta'&&m==='GET')return await getDelta(env,u,req.headers.get('X-Kelvin-Revision'));if(p==='/v1/identity/snapshot/delta'&&m==='PUT')return await putDelta(req,env,u);if(p==='/v1/identity/snapshot'&&m==='GET')return await getSnapshot(env,u,req.headers.get("X-Kelvin-Revision"));if(p==='/v1/identity/snapshot'&&m==='PUT')return await putSnapshot(req,env,u)}return json({error:'NOT_FOUND'},404)
 }catch(e){if(!(e instanceof Failure))console.error('Kelvin Identity unexpected request failure',req.method,new URL(req.url).pathname.startsWith('/v1/identity/')?'identity':'other');return json({error:e instanceof Failure?e.message:'INTERNAL_ERROR'},e instanceof Failure?e.status:500)}}};
export {validSnapshot,verifyJWT};
