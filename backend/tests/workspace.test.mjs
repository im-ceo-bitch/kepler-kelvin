import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {readFileSync,readdirSync} from 'node:fs';
import worker from '../src/index.mjs';

const migrations = new URL('../migrations/',import.meta.url);
const files = readdirSync(migrations).filter(x=>/^\d{4}_.+\.sql$/.test(x)).sort();
const migrate = (db,name)=>db.exec(readFileSync(new URL(name,migrations),'utf8'));
const now=()=>Math.floor(Date.now()/1000);
const digest=async token=>Buffer.from(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(token))).toString('base64url');
async function user(db,subject,expires){
 const id=crypto.randomUUID(), token=Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url');
 const hash=await digest(token);
 db.prepare('INSERT INTO kelvin_identity_users VALUES(?,?,?,?,?)').run(id,'google',subject,null,now());
 db.prepare('INSERT INTO kelvin_identity_sessions VALUES(?,?,?)').run(hash,id,expires);
 return {id,token,hash};
}
function envFor(db){
 const bind=(sql,args=[])=>({bind:(...a)=>bind(sql,a),async first(){return db.prepare(sql).get(...args)??null},async all(){return {results:db.prepare(sql).all(...args)}},async run(){return {meta:{changes:Number(db.prepare(sql).run(...args).changes)}}}});
 // Serialize D1 batches, including rollback, to model their atomic execution.
 let tail=Promise.resolve();
 return {KELVIN_DATA_KEY:Buffer.alloc(32,7).toString('base64url'),DB:{prepare:sql=>bind(sql),batch(stmts){const next=tail.then(async()=>{db.exec('BEGIN');try{const out=[];for(const s of stmts)out.push(await s.run());db.exec('COMMIT');return out}catch(e){db.exec('ROLLBACK');throw e}});tail=next.catch(()=>{});return next}}};
}
function req(path,token,method='GET',body){return new Request('https://api.kelvin.ac/v1/identity/'+path,{method,headers:{Authorization:'Bearer '+token,...(body?{'Content-Type':'application/json'}:{})},...(body?{body:JSON.stringify(body)}:{})})}
const snapshot=label=>({version:1,workspaces:[{id:'b1913815-6761-43a5-b81e-a205217d685e',name:label}],records:[],conversations:[],preferences:{language:'en',accent:'Black',appearance:'System',useMemory:false,useHistory:false}});


test('workspace disabled unless deliberately enabled',async()=>{
 const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/workspace/tasks'),{});
 assert.equal(r.status,503);
 assert.equal((await r.json()).error,'WORKSPACE_DISABLED');
});
test('pairing, owner isolation, offline queue, idempotency, leases, receipts, revocation and deletion',async()=>{
 const db=new DatabaseSync(':memory:');try{
 db.exec('PRAGMA foreign_keys=ON;');for(const f of files)migrate(db,f);
 const env=envFor(db);env.KELVIN_WORKSPACE_V1='enabled';
 const a=await user(db,'a',now()+7200),b=await user(db,'b',now()+7200);
 const token=()=>Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url');
 const call=async(path,bearer,data,status=200)=>{
  const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/workspace/'+path,{method:data===undefined?'GET':'POST',headers:{Authorization:'Bearer '+bearer,...(data===undefined?{}:{'Content-Type':'application/json'})},...(data===undefined?{}:{body:JSON.stringify(data)})}),env);
  const j=await r.json();assert.equal(r.status,status,JSON.stringify(j));return j;
 };
 const pair=await call('pair',a.token,{name:'MacBook'}),deviceToken=token();
 const device=(await call('device/activate',pair.code,{credential:deviceToken})).id;
 assert.equal(device,pair.id);
 assert.equal((await call('device/activate',pair.code,{credential:deviceToken})).id,device);
 await call('device/activate',pair.code,{credential:token()},401);
 await call('device/status',a.token,undefined,401);
 assert.equal((await call('devices',b.token)).devices.length,0);
 assert.equal((await call('device/status',deviceToken)).device.id,device);
 await call('device/heartbeat',deviceToken,{running:true});
 const input={deviceId:device,intent:crypto.randomUUID(),kind:'diagnostic',priority:false};
 await call('submit',b.token,input,404);
 const both=await Promise.all([call('submit',a.token,input),call('submit',a.token,input)]);
 const id=both[0].task.id;assert.equal(id,both[1].task.id);
 await call('submit',a.token,{...input,priority:true},409);
 const held=await call('submit',a.token,{deviceId:device,intent:crypto.randomUUID(),kind:'request',priority:true,text:'Private synthetic task'});
 assert.equal(held.task.state,'held');
 assert.notEqual(db.prepare('SELECT payload FROM kelvin_workstation_tasks WHERE id=?').get(held.task.id).payload,'Private synthetic task');
 assert.equal((await call('tasks',b.token)).tasks.length,0);
 // No device call for an arbitrary period is needed to retain the task.
 assert.equal((await call('tasks',a.token)).tasks.find(x=>x.id===id).state,'queued');
 await call('device/heartbeat',deviceToken,{running:false});
 assert.equal((await call('device/claim',deviceToken,{})).claim,null);
 await call('device/heartbeat',deviceToken,{running:true});
 const claims=await Promise.all([call('device/claim',deviceToken,{}),call('device/claim',deviceToken,{})]);
 const c=claims.find(x=>x.claim).claim;assert.equal(claims.filter(x=>x.claim).length,1);assert.equal(c.id,id);
 db.prepare('UPDATE kelvin_workstation_tasks SET lease_until=? WHERE id=?').run(now()-1,id);
 const r=(await call('device/claim',deviceToken,{})).claim;assert.equal(r.id,id);assert.notEqual(r.lease,c.lease);
 await call('device/complete',deviceToken,{id,lease:c.lease},409);
 await call('device/complete',deviceToken,{id,lease:r.lease});
 await call('device/complete',deviceToken,{id,lease:r.lease});
 assert.equal((await call('device/claim',deviceToken,{})).claim,null);
 assert.equal((await call('device/tasks',deviceToken)).tasks.find(x=>x.id===id).result,'connectivity_verified');
 await call('cancel',b.token,{id:held.task.id},409);
 await call('cancel',a.token,{id:held.task.id});
 const next=(await call('submit',a.token,{...input,intent:crypto.randomUUID()})).task;
 db.prepare('UPDATE kelvin_workstation_devices SET expires=? WHERE id=?').run(now()-1,device);
 await call('device/status',deviceToken,undefined,401);
 assert.equal((await call('tasks',a.token)).tasks.find(x=>x.id===next.id).state,'queued');
 assert.equal((await call('devices',a.token)).devices[0].id,device);
 await call('pair',b.token,{name:'Stolen',deviceId:device},409);
 const renewed=await call('pair',a.token,{name:'MacBook',deviceId:device});
 assert.equal(renewed.id,device);
 const newDeviceToken=token();
 assert.equal((await call('device/activate',renewed.code,{credential:newDeviceToken})).id,device);
 await call('device/status',deviceToken,undefined,401);
 assert.equal((await call('device/tasks',newDeviceToken)).tasks.find(x=>x.id===next.id).state,'queued');
 assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_workstation_devices').get().n,1);
 await call('revoke',b.token,{id:device},404);
 await call('revoke',a.token,{id:device});
 await call('device/status',deviceToken,undefined,401);
 assert.equal((await call('tasks',a.token)).tasks.find(x=>x.id===next.id).state,'cancelled');
 db.prepare('DELETE FROM kelvin_identity_users WHERE id=?').run(a.id);
 assert.equal(db.prepare('SELECT count(*) AS n FROM kelvin_workstation_tasks').get().n,0);
 }finally{db.close()}
});

test('Rust execution: opt-in, two claims, stable receipt, lease expiry without replay, account isolation', async()=>{
 const db=new DatabaseSync(':memory:');try{
 db.exec('PRAGMA foreign_keys=ON;');for(const f of files)migrate(db,f);
 const env=envFor(db);env.KELVIN_WORKSPACE_V1='enabled';
 const a=await user(db,'engine-a',now()+7200),b=await user(db,'engine-b',now()+7200);
 const token=()=>Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url');
 const call=async(path,bearer,data,status=200)=>{
  const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/workspace/'+path,{method:data===undefined?'GET':'POST',headers:{Authorization:'Bearer '+bearer,...(data===undefined?{}:{'Content-Type':'application/json'})},...(data===undefined?{}:{body:JSON.stringify(data)})}),env);
  const j=await r.json();assert.equal(r.status,status,JSON.stringify(j));return j;
 };
 const pair=await call('pair',a.token,{name:'Rust review Mac'}),deviceToken=token();
 const device=(await call('device/activate',pair.code,{credential:deviceToken})).id;
 const base={deviceId:device,intent:crypto.randomUUID(),kind:'request',priority:false,text:'A sample prompt'};
 const held=(await call('submit',a.token,base)).task;
 await call('submit',a.token,{...base,intent:crypto.randomUUID(),mode:'answer'},503);
 await call('device/engine/claim',deviceToken,{lease:token()},503);
 env.KELVIN_ENGINE_V1='enabled';
 await call('submit',a.token,{...base,mode:'answer'},409); // never reinterpret an old held request
 await call('submit',a.token,{...base,intent:crypto.randomUUID(),mode:'tool',text:'sh -c echo'},400);
 const one=(await call('submit',a.token,{...base,intent:crypto.randomUUID(),mode:'answer',priority:true})).task;
 const two=(await call('submit',a.token,{...base,intent:crypto.randomUUID(),mode:'tool',text:'system.health'})).task;
 const three=(await call('submit',a.token,{...base,intent:crypto.randomUUID(),mode:'answer'})).task;
 assert.equal(one.state,'queued');
 await call('device/heartbeat',deviceToken,{running:true});
 const [l1,l2,l3]=[token(),token(),token()];
 const [claim1,claim2]=await Promise.all([call('device/engine/claim',deviceToken,{lease:l1}),call('device/engine/claim',deviceToken,{lease:l2})]);
 assert.equal(claim1.claim.id,one.id);assert.notEqual(claim2.claim.id,claim1.claim.id);
 assert.equal((await call('device/engine/claim',deviceToken,{lease:l3})).claim,null);
 assert.equal((await call('device/engine/claim',deviceToken,{lease:l1})).claim.id,one.id);
 // Disable admission while preserving the in-flight receipt path.
 delete env.KELVIN_ENGINE_V1;
 assert.equal((await call('device/engine/claim',deviceToken,{lease:l1})).claim.mayExecute,false);
 const receipt={lease:l1,id:one.id,receipt:crypto.randomUUID(),outcome:'completed',provider:'codex',text:'Synthetic answer only'};
 await call('device/engine/complete',deviceToken,{...receipt,provider:'local'},400);
 await call('device/engine/complete',deviceToken,{...receipt,lease:token()},409);
 const r=await call('device/engine/complete',deviceToken,receipt);
 assert.equal((await call('device/engine/complete',deviceToken,receipt)).receipt,r.receipt);
 assert.equal((await call('device/engine/claim',deviceToken,{lease:l1})).deliveredReceipt,r.receipt);
 await call('device/engine/complete',deviceToken,{...receipt,text:'different'},409);
 const list=await call('tasks',a.token);
 assert.equal(list.tasks.find(x=>x.id===one.id).engineResult.text,receipt.text);
 assert.equal(list.tasks.find(x=>x.id===held.id).state,'held');
 assert.equal((await call('tasks',b.token)).tasks.length,0);
 assert.notEqual(db.prepare('SELECT engine_response FROM kelvin_workstation_tasks WHERE id=?').get(one.id).engine_response,receipt.text);
 env.KELVIN_ENGINE_V1='enabled';
 db.prepare('UPDATE kelvin_workstation_tasks SET lease_until=? WHERE id=?').run(now()-1,claim2.claim.id);
 assert.equal((await call('device/engine/claim',deviceToken,{lease:l2})).claim.mayExecute,false);
 assert.equal((await call('tasks',a.token)).tasks.find(x=>x.id===claim2.claim.id).state,'uncertain');
 const remaining=(await call('device/engine/claim',deviceToken,{lease:l3})).claim;
 assert.ok(remaining);assert.notEqual(remaining.id,claim2.claim.id);
 assert.equal((await call('device/engine/claim',deviceToken,{lease:token()})).claim,null);
 const late={lease:l2,id:claim2.claim.id,receipt:crypto.randomUUID(),outcome:'failed',provider:'none',text:'Interrupted'};
 await call('device/engine/complete',deviceToken,late);
 assert.equal((await call('tasks',a.token)).tasks.find(x=>x.id===claim2.claim.id).state,'failed');
 await call('cancel',a.token,{id:remaining.id});
 await call('device/engine/complete',deviceToken,{lease:l3,id:remaining.id,receipt:crypto.randomUUID(),outcome:'completed',provider:'local',text:'not executed'},409);
 assert.equal(db.prepare('SELECT count(*) n FROM kelvin_workstation_tasks WHERE attempt>1 AND execution_mode!=\'held\'').get().n,0);
 }finally{db.close()}
});

test('stage 02 migration preserves historical held requests, identity, and device rows',async()=>{
 const db=new DatabaseSync(':memory:');try{
 db.exec('PRAGMA foreign_keys=ON;');
 for(const f of files.filter(f=>f<'0011_'))migrate(db,f);
 const a=await user(db,'migration-stage2',now()+7200);
 const d=crypto.randomUUID(),id=crypto.randomUUID(),intent=crypto.randomUUID();
 db.prepare("INSERT INTO kelvin_workstation_devices(id,user_id,name,state,expires,created) VALUES(?,?,?,'active',?,?)").run(d,a.id,'Existing Mac',now()+600,now());
 db.prepare("INSERT INTO kelvin_workstation_tasks(id,user_id,device_id,intent,kind,payload,priority,state,created,updated) VALUES(?,?,?,?,?,?,0,'held',?,?)").run(id,a.id,d,intent,'request','encrypted-test-fixture',now(),now());
 migrate(db,'0011_kelvin_engine_execution.sql');
 const item=db.prepare('SELECT id,device_id,state,payload,execution_mode,engine_receipt FROM kelvin_workstation_tasks').get();
 assert.equal(item.id,id);assert.equal(item.device_id,d);assert.equal(item.payload,'encrypted-test-fixture');assert.equal(item.state,'held');assert.equal(item.execution_mode,'held');assert.equal(item.engine_receipt,null);
 migrate(db,'0012_kelvin_engine_agent_routing.sql');
 const route=db.prepare('SELECT engine_protocol,engine_agent,engine_provider,payload FROM kelvin_workstation_tasks').get();
 assert.equal(route.engine_protocol,1);assert.equal(route.engine_agent,'kelvin');assert.equal(route.engine_provider,'auto');assert.equal(route.payload,'encrypted-test-fixture');
 assert.equal(db.prepare('SELECT engine_protocol FROM kelvin_workstation_devices').get().engine_protocol,1);
 migrate(db,'0013_kelvin_operator_extension.sql');
 assert.equal(db.prepare('SELECT engine_operator FROM kelvin_workstation_tasks').get().engine_operator,0);
 assert.equal(db.prepare('SELECT engine_operator FROM kelvin_workstation_devices').get().engine_operator,0);
 assert.equal(db.prepare('SELECT count(*) n FROM kelvin_identity_users').get().n,1);
 assert.equal(db.prepare('SELECT count(*) n FROM kelvin_workstation_devices').get().n,1);
 }finally{db.close()}
});

test('protocol 2 admission, owner isolation, role allowlist, old worker compatibility and durable receipts',async()=>{
 const db=new DatabaseSync(':memory:');try{
 db.exec('PRAGMA foreign_keys=ON;');for(const f of files)migrate(db,f);
 const env=envFor(db);env.KELVIN_WORKSPACE_V1='enabled';env.KELVIN_ENGINE_V1='enabled';
 const a=await user(db,'v2-a',now()+7200),b=await user(db,'v2-b',now()+7200);
 const token=()=>Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url');
 const call=async(path,bearer,data,status=200)=>{
  const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/workspace/'+path,{method:data===undefined?'GET':'POST',headers:{Authorization:'Bearer '+bearer,...(data===undefined?{}:{'Content-Type':'application/json'})},...(data===undefined?{}:{body:JSON.stringify(data)})}),env);
  const j=await r.json();assert.equal(r.status,status,JSON.stringify(j));return j;
 };
 const pair=await call('pair',a.token,{name:'Protocol 2 review Mac'}),dt=token();
 const device=(await call('device/activate',pair.code,{credential:dt})).id;
 const base={deviceId:device,kind:'request',priority:true,mode:'answer',text:'Review a fictional proposal',engineProtocol:2,agent:'sales-agency',providerPreference:'claude'};
 const submit=(obj={},status=200,who=a.token)=>call('submit',who,{...base,intent:crypto.randomUUID(),...obj},status);
 assert.equal((await submit({},503)).error,'ENGINE_V2_DISABLED');
 env.KELVIN_ENGINE_V2='enabled';
 assert.equal((await submit({},409)).error,'ENGINE_DEVICE_UNSUPPORTED');
 await call('device/heartbeat',dt,{running:true,protocolVersion:2});
 assert.equal((await call('devices',a.token)).devices[0].engine_protocol,2);
 await submit({},404,b.token);
 await submit({agent:'main'},400);
 await submit({providerPreference:'gemini'},400);
 await submit({mode:'tool',providerPreference:'auto',text:'system.health'},400);
 await submit({mode:'tool',agent:'kelvin-engineer',providerPreference:'auto',text:'{"operation":"project.status","project":"../private"}'},400);
 await submit({mode:'tool',agent:'kelvin-engineer',providerPreference:'auto',text:'{"operation":"project.status","project":"repo","path":"/"}'},400);
 const intent=crypto.randomUUID(),routed=(await submit({intent})).task;
 assert.equal(routed.engine_agent,'sales-agency');assert.equal(routed.engine_provider,'claude');assert.equal(routed.engine_protocol,2);
 assert.equal((await submit({intent})).task.id,routed.id);
 await submit({intent,providerPreference:'codex'},409);
 const legacy=(await submit({engineProtocol:1,agent:'kelvin',providerPreference:'auto',priority:false})).task;
 const project=(await submit({agent:'kelvin-engineer',mode:'tool',providerPreference:'auto',text:'{"operation":"project.status","project":"repo"}',priority:false})).task;
 const l1=token(),l2=token(),l3=token();
 const oldClaim=(await call('device/engine/claim',dt,{lease:l1})).claim;
 assert.equal(oldClaim.id,legacy.id);assert.equal('protocolVersion' in oldClaim,false);
 assert.equal((await call('device/engine/claim',dt,{lease:token()})).claim,null);
 const newClaim=(await call('device/engine/claim',dt,{lease:l2,protocolVersion:2})).claim;
 assert.equal(newClaim.id,routed.id);assert.equal(newClaim.agent,'sales-agency');assert.equal(newClaim.providerPreference,'claude');
 await call('device/engine/claim',dt,{lease:l2},409);
 const receipt={lease:l2,id:routed.id,receipt:crypto.randomUUID(),outcome:'completed',provider:'claude',text:'Synthetic response'};
 await call('device/engine/complete',dt,{...receipt,provider:'codex'},400);
 delete env.KELVIN_ENGINE_V2;
 assert.equal((await call('device/engine/claim',dt,{lease:l2,protocolVersion:2})).claim.mayExecute,false);
 await call('device/engine/complete',dt,receipt);
 await call('device/engine/complete',dt,receipt);
 assert.equal((await call('device/engine/claim',dt,{lease:l2,protocolVersion:2})).deliveredReceipt,receipt.receipt);
 assert.equal((await call('device/engine/claim',dt,{lease:l3,protocolVersion:2})).claim,null);
 env.KELVIN_ENGINE_V2='enabled';
 const pc=(await call('device/engine/claim',dt,{lease:l3,protocolVersion:2})).claim;
 assert.equal(pc.id,project.id);assert.equal(pc.agent,'kelvin-engineer');
 assert.equal((await call('tasks',b.token)).tasks.length,0);
 assert.equal((await call('tasks',a.token)).tasks.find(x=>x.id===routed.id).engineResult.text,receipt.text);
 }finally{db.close()}
});

test('operator extension opt-in and exact receipt drain; old protocol 2 never claims operator plans',async()=>{
 const db=new DatabaseSync(':memory:');try{
 db.exec('PRAGMA foreign_keys=ON;');for(const f of files)migrate(db,f);
 const env=envFor(db);env.KELVIN_WORKSPACE_V1='enabled';env.KELVIN_ENGINE_V1='enabled';env.KELVIN_ENGINE_V2='enabled';
 const a=await user(db,'operator-a',now()+7200),b=await user(db,'operator-b',now()+7200);
 const token=()=>Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url');
 const call=async(path,bearer,data,status=200)=>{
  const r=await worker.fetch(new Request('https://api.kelvin.ac/v1/workspace/'+path,{method:data===undefined?'GET':'POST',headers:{Authorization:'Bearer '+bearer,...(data===undefined?{}:{'Content-Type':'application/json'})},...(data===undefined?{}:{body:JSON.stringify(data)})}),env);
  const j=await r.json();assert.equal(r.status,status,JSON.stringify(j));return j;
 };
 const pair=await call('pair',a.token,{name:'Operator review Mac'}),dt=token(),device=(await call('device/activate',pair.code,{credential:dt})).id;
 const base={deviceId:device,kind:'request',priority:true,mode:'tool',engineProtocol:2,agent:'kelvin',providerPreference:'auto',operatorVersion:1,text:JSON.stringify({operation:'operator.request',plan:{steps:[{operation:'mac.activate',bundle:'com.apple.TextEdit'}]}})};
 const submit=(obj={},status=200,who=a.token)=>call('submit',who,{...base,intent:crypto.randomUUID(),...obj},status);
 await call('device/heartbeat',dt,{running:true,protocolVersion:2});
 assert.equal((await submit({},503)).error,'OPERATOR_DISABLED');
 env.KELVIN_ENGINE_OPERATOR_V1='enabled';assert.equal((await submit({},409)).error,'OPERATOR_DEVICE_UNSUPPORTED');
 await call('device/heartbeat',dt,{running:true,protocolVersion:2,operatorVersion:1});
 assert.equal((await call('devices',a.token)).devices[0].engine_operator,1);
 await submit({},404,b.token);
 await submit({mode:'answer'},400);await submit({engineProtocol:1},400);
 await submit({text:'{"operation":"operator.approve","id":"x"}'},400);
 const job=(await submit()).task;assert.equal(job.engine_operator,1);
 const legacy=(await submit({operatorVersion:0,text:'system.health',priority:false})).task;
 const l1=token(),l2=token();assert.equal((await call('device/engine/claim',dt,{lease:l1,protocolVersion:2})).claim.id,legacy.id);
 assert.equal((await call('device/engine/claim',dt,{lease:token(),protocolVersion:2})).claim,null);
 const c=(await call('device/engine/claim',dt,{lease:l2,protocolVersion:2,operatorVersion:1})).claim;
 assert.equal(c.id,job.id);assert.equal(c.operatorVersion,1);
 await call('device/engine/claim',dt,{lease:l2,protocolVersion:2},409);
 delete env.KELVIN_ENGINE_OPERATOR_V1;
 assert.equal((await call('device/engine/claim',dt,{lease:l2,protocolVersion:2,operatorVersion:1})).claim.mayExecute,false);
 const receipt={lease:l2,id:job.id,receipt:crypto.randomUUID(),outcome:'completed',provider:'local',text:'{"state":"pending"}'};
 await call('device/engine/complete',dt,receipt);
 assert.equal((await call('device/engine/claim',dt,{lease:l2,protocolVersion:2,operatorVersion:1})).deliveredReceipt,receipt.receipt);
 assert.equal((await call('tasks',b.token)).tasks.length,0);
 }finally{db.close()}
});
