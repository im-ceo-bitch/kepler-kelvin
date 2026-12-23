import {engineRoute,engineTools} from "./workspace-engine.mjs";
import {paritySubmission} from "./workspace-parity.mjs";
// Candidate transport v1. The legacy Kelvin Connect gateway remains unchanged.
// Explicit activation is required. All mutations are conditional SQL statements.
export async function workspace(req,env,h) {
 const {auth,body,stmt,fail,json,random,hash,now,dataKey,seal,open,enc,dec,uuid,digest32}=h;
 if(env.KELVIN_WORKSPACE_V1!=='enabled')fail(503,'WORKSPACE_DISABLED');
 const url=new URL(req.url),path=url.pathname.slice('/v1/workspace/'.length),m=req.method;
 const t=now(), db=(sql,...params)=>stmt(env,sql,...params);
 const key=()=>dataKey(env);
 const failIf=(condition,status,code)=>{if(condition)fail(status,code)};
 const code=req.headers.get('Authorization')?.match(/^Bearer ([A-Za-z0-9_-]{43})$/)?.[1];
 const deviceRoutes=path.startsWith('device/');
 const devicePublic='id,name,state,expires,last_seen,worker_running,created,engine_protocol,engine_operator';
 const change=async q=>(await q.run()).meta.changes;
 const deviceAuth=async()=>{
  if(!digest32(code))fail(401,'DEVICE_REQUIRED');
  const digest=await hash(code), d=await db("SELECT id,user_id FROM kelvin_workstation_devices WHERE credential_digest=? AND state='active' AND expires>?",digest,t).first();
  if(!d)fail(401,'DEVICE_REVOKED');
  return {...d,digest};
 };
 const authDeviceSQL="EXISTS(SELECT 1 FROM kelvin_workstation_devices d WHERE d.id=? AND d.credential_digest=? AND d.state='active' AND d.expires>?)";
 const authSessionSQL="EXISTS(SELECT 1 FROM kelvin_identity_sessions s WHERE s.digest=? AND s.user_id=? AND s.expires>?)";
 if(path==='device/activate'&&m==='POST'){
  const b=await body(req);
  if(!digest32(code)||!digest32(b?.credential)||code===b.credential)fail(400,'INVALID_PAIRING');
  const digest=await hash(code), credential=await hash(b.credential);
  // A retry after a lost response can recover only with the same new credential.
  const existing=await db("SELECT id FROM kelvin_workstation_devices WHERE credential_digest=? AND state='active' AND expires>?",credential,t).first();
  if(existing)return json({id:existing.id});
  if(await db('SELECT id FROM kelvin_workstation_devices WHERE credential_digest=?',credential).first())fail(409,'RENEW_CREDENTIAL');
  const count=await change(db("UPDATE kelvin_workstation_devices SET state='active',pairing_digest=NULL,credential_digest=?,expires=?,last_seen=?,worker_running=0 WHERE pairing_digest=? AND state='pending' AND expires>?",credential,t+30*86400,t,digest,t));
  if(count!==1)fail(401,'PAIRING_EXPIRED');
  const d=await db("SELECT id FROM kelvin_workstation_devices WHERE credential_digest=?",credential).first();
  return json({id:d.id});
 }
 const d=deviceRoutes?await deviceAuth():null;
 const a=d?null:await auth(req,env), owner=d?.user_id??a.u.id;
 const guardSQL=d?authDeviceSQL:authSessionSQL;
 const guardArgs=d?[d.id,d.digest,t]:[a.digest,owner,t];
 const owned=async id=>{
  if(!uuid(id))fail(400,'INVALID_DEVICE');
  const row=await db("SELECT id FROM kelvin_workstation_devices WHERE id=? AND user_id=? AND state='active' AND expires>?",id,owner,t).first();
  if(!row)fail(404,'DEVICE_UNAVAILABLE');
 };
 if(path==='pair'&&m==='POST'){
  const b=await body(req),name=typeof b?.name==='string'?b.name.trim():'';
  if(!name||name.length>60||/[\x00-\x1f\x7f]/.test(name))fail(400,'INVALID_NAME');
  const pairing=random(),id=b.deviceId??crypto.randomUUID();
  if(b.deviceId!==undefined&&b.deviceId!==null){
   if(!uuid(id))fail(400,'INVALID_DEVICE');
   // Re-pair an expired workstation IN PLACE; retain its task IDs, queue and receipts.
   // Active credentials are never silently replaced.
   if(!await change(db("UPDATE kelvin_workstation_devices SET state='pending',name=?,pairing_digest=?,credential_digest=NULL,expires=?,last_seen=NULL,worker_running=0,engine_protocol=1,engine_operator=0 WHERE id=? AND user_id=? AND state IN ('active','pending') AND expires<=? AND "+guardSQL,name,await hash(pairing),t+600,id,owner,t,...guardArgs)))fail(409,'DEVICE_NOT_RENEWABLE');
   return json({id,code:pairing,expires:t+600});
  }
  const n=await change(db("INSERT INTO kelvin_workstation_devices(id,user_id,name,pairing_digest,state,expires,created) SELECT ?,?,?,?,'pending',?,? WHERE "+guardSQL+" AND (SELECT count(*) FROM kelvin_workstation_devices WHERE user_id=? AND state IN ('active','pending'))<8 AND (SELECT count(*) FROM kelvin_workstation_devices WHERE user_id=? AND created>?)<30",id,owner,name,await hash(pairing),t+600,t,...guardArgs,owner,owner,t-86400));
  if(!n)fail(409,'DEVICE_LIMIT');
  return json({id,code:pairing,expires:t+600});
 }
 if(path==='devices'&&m==='GET'){
  const rows=await db("SELECT "+devicePublic+" FROM kelvin_workstation_devices WHERE user_id=? AND state!='revoked' ORDER BY created DESC LIMIT 30",owner).all();
  return json({devices:rows.results,serverTime:t});
 }
 if((path==='revoke'||path==='device/disconnect')&&m==='POST'){
  const b=await body(req),id=d?.id??b?.id;
  if(!uuid(id))fail(400,'INVALID_DEVICE');
  const results=await env.DB.batch([
   db("UPDATE kelvin_workstation_devices SET state='revoked',pairing_digest=NULL,credential_digest=NULL,worker_running=0 WHERE id=? AND user_id=? AND state!='revoked' AND "+guardSQL,id,owner,...guardArgs),
   db("UPDATE kelvin_workstation_tasks SET state='cancelled',updated=?,lease_until=NULL WHERE user_id=? AND device_id=? AND state IN ('held','queued','running') AND EXISTS(SELECT 1 FROM kelvin_workstation_devices WHERE id=? AND state='revoked')",t,owner,id,id)
  ]);
  if(!results[0].meta.changes)fail(404,'DEVICE_UNAVAILABLE');
  return json({ok:true});
 }
 if(path==='device/status'&&m==='GET'){
  const row=await db("SELECT "+devicePublic+" FROM kelvin_workstation_devices WHERE id=? AND "+guardSQL,d.id,...guardArgs).first();
  if(!row)fail(401,'DEVICE_REVOKED');
  return json({device:row,serverTime:t});
 }
 if(path==='device/heartbeat'&&m==='POST'){
  const b=await body(req),protocol=b?.protocolVersion??1,operator=b?.operatorVersion??0;if(typeof b?.running!=='boolean'||![1,2].includes(protocol)||![0,1].includes(operator)||(operator===1&&protocol!==2))fail(400,'INVALID_HEARTBEAT');
  if(!await change(db("UPDATE kelvin_workstation_devices SET last_seen=?,worker_running=?,engine_protocol=?,engine_operator=? WHERE id=? AND "+guardSQL,t,b.running?1:0,protocol,operator,d.id,...guardArgs)))fail(401,'DEVICE_REVOKED');
  return json({ok:true,serverTime:t});
 }
 const taskPath=d?path.slice(7):path;
 const publicFields="id,device_id,intent,kind,priority,state,created,updated,attempt,lease_until,result,execution_mode,engine_outcome,engine_receipt,engine_response,engine_protocol,engine_agent,engine_provider,engine_operator";
 const aad=(id)=>'kelvin-workstation-v1:'+owner+':'+id;
 async function present(row,k){
  const {payload,engine_response,...safe}=row;
  const engineResult=engine_response?JSON.parse(dec.decode(await open(k,engine_response,aad(row.id)+':engine'))):null;
  if(safe.execution_mode!=='held'&&safe.state==='running'&&safe.lease_until<=t)safe.state='uncertain';
  if(safe.engine_outcome&&safe.state==='completed')safe.state=safe.engine_outcome;
  return {...safe,engineResult,text:dec.decode(await open(k,payload,aad(row.id)))};
 }
 if(path.startsWith('device/engine/'))return await engineRoute({path,req,env,d,owner,t,db,guardSQL,guardArgs,body,fail,json,hash,digest32,uuid,change,key,seal,open,enc,dec,aad});
 if(taskPath==='tasks'&&m==='GET'){
  const rows=await db("SELECT "+publicFields+",payload FROM kelvin_workstation_tasks WHERE user_id=? "+(d?"AND device_id=? ":"")+"ORDER BY created DESC,id DESC LIMIT 200",owner,...(d?[d.id]:[])).all();
  const k=await key(); return json({tasks:await Promise.all(rows.results.map(row=>present(row,k))),serverTime:t});
 }
 if(taskPath==='submit'&&m==='POST'){
  const b=await body(req), device=d?.id??b?.deviceId,intent=typeof b?.intent==='string'?b.intent.toLowerCase():null,kind=b?.kind,priority=b?.priority===true?1:0;
  if(!uuid(intent)||!['diagnostic','request'].includes(kind)||typeof b?.priority!=='boolean'||!uuid(device))fail(400,'INVALID_TASK');
  let text=kind==='diagnostic'?'Kelvin connectivity check':typeof b.text==='string'?b.text.trim():'';
  if(!text||text.length>8000||enc.encode(text).length>12000)fail(400,'INVALID_TASK_TEXT');
  const mode=b?.mode??'held';
  if(!['held','answer','tool'].includes(mode)||(kind==='diagnostic'&&mode!=='held'))fail(400,'INVALID_EXECUTION_MODE');
  const route=paritySubmission(b,mode,text,engineTools,fail);
  text=route.text??text;
  if(route.operator===1&&env.KELVIN_ENGINE_OPERATOR_V1!=='enabled')fail(503,'OPERATOR_DISABLED');
  if(route.protocol===2&&env.KELVIN_ENGINE_V2!=='enabled')fail(503,'ENGINE_V2_DISABLED');
  if(mode!=='held'&&env.KELVIN_ENGINE_V1!=='enabled')fail(503,'ENGINE_DISABLED');
  const k=await key();
  const matches=async row=>row.device_id===device&&row.kind===kind&&row.execution_mode===mode&&row.engine_protocol===route.protocol&&row.engine_operator===route.operator&&row.engine_agent===route.agent&&row.engine_provider===route.provider&&row.priority===priority&&dec.decode(await open(k,row.payload,aad(row.id)))===text;
  const existing=async()=>db("SELECT "+publicFields+",payload FROM kelvin_workstation_tasks WHERE user_id=? AND intent=?",owner,intent).first();
  let row=await existing();
  if(row){if(!await matches(row))fail(409,'INTENT_CONFLICT');return json({task:await present(row,k)})}
  await owned(device);
  if(route.protocol===2&&!await db("SELECT id FROM kelvin_workstation_devices WHERE id=? AND user_id=? AND engine_protocol=2",device,owner).first())fail(409,'ENGINE_DEVICE_UNSUPPORTED');
  if(route.operator===1&&!await db("SELECT id FROM kelvin_workstation_devices WHERE id=? AND user_id=? AND engine_operator=1",device,owner).first())fail(409,'OPERATOR_DEVICE_UNSUPPORTED');
  const id=crypto.randomUUID(), sealed=await seal(k,enc.encode(text),aad(id));
  await change(db("INSERT INTO kelvin_workstation_tasks(id,user_id,device_id,intent,kind,payload,priority,state,created,updated,execution_mode,engine_protocol,engine_agent,engine_provider,engine_operator) SELECT ?,?,?,?,?,?,?,?,?,?,?,?,?,?,? WHERE "+guardSQL+" AND EXISTS(SELECT 1 FROM kelvin_workstation_devices WHERE id=? AND user_id=? AND state='active' AND expires>?) AND (SELECT count(*) FROM kelvin_workstation_tasks WHERE user_id=?)<200 ON CONFLICT(user_id,intent) DO NOTHING",id,owner,device,intent,kind,sealed,priority,(kind==='diagnostic'||mode!=='held')?'queued':'held',t,t,mode,route.protocol,route.agent,route.provider,route.operator,...guardArgs,device,owner,t,owner));
  row=await existing(); if(!row)fail(409,'TASK_LIMIT_OR_DEVICE_UNAVAILABLE');
  if(!await matches(row))fail(409,'INTENT_CONFLICT');
  return json({task:await present(row,k)});
 }
 if(taskPath==='cancel'&&m==='POST'){
  const b=await body(req);if(!uuid(b?.id))fail(400,'INVALID_TASK');
  if(!await change(db("UPDATE kelvin_workstation_tasks SET state='cancelled',updated=?,lease_until=NULL WHERE id=? AND user_id=? "+(d?"AND device_id=? ":"")+"AND state IN ('held','queued','running') AND "+guardSQL,t,b.id,owner,...(d?[d.id]:[]),...guardArgs)))fail(409,'TASK_NOT_CANCELLABLE');
  return json({ok:true});
 }
 if(path==='device/claim'&&m==='POST'){
  // Only the built-in no-op diagnostic is safe to lease in this release.
  const token=random(),digest=await hash(token);
  // The durable row stays queued during disconnect. One lease per device.
  const r=await db("UPDATE kelvin_workstation_tasks SET state='running',lease_digest=?,lease_until=?,attempt=attempt+1,updated=? WHERE id=(SELECT id FROM kelvin_workstation_tasks WHERE device_id=? AND kind='diagnostic' AND (state='queued' OR (state='running' AND lease_until<=?)) ORDER BY priority DESC,created,id LIMIT 1) AND "+guardSQL+" AND EXISTS(SELECT 1 FROM kelvin_workstation_devices WHERE id=? AND worker_running=1) AND NOT EXISTS(SELECT 1 FROM kelvin_workstation_tasks WHERE device_id=? AND state='running' AND lease_until>?) RETURNING id,lease_until",digest,t+60,t,d.id,t,...guardArgs,d.id,d.id,t).first();
  return json({claim:r?{id:r.id,lease:token,leaseUntil:r.lease_until}:null});
 }
 if(path==='device/complete'&&m==='POST'){
  const b=await body(req);if(!uuid(b?.id)||!digest32(b?.lease))fail(400,'INVALID_RECEIPT');
  const digest=await hash(b.lease);
  const row=await db("SELECT state,result FROM kelvin_workstation_tasks WHERE id=? AND device_id=? AND lease_digest=?",b.id,d.id,digest).first();
  if(row?.state==='completed')return json({ok:true,result:row.result});
  if(!await change(db("UPDATE kelvin_workstation_tasks SET state='completed',result='connectivity_verified',updated=?,lease_until=NULL WHERE id=? AND device_id=? AND kind='diagnostic' AND state='running' AND lease_digest=? AND lease_until>? AND "+guardSQL,t,b.id,d.id,digest,t,...guardArgs)))fail(409,'LEASE_LOST');
  return json({ok:true,result:'connectivity_verified'});
 }
 fail(404,'NOT_FOUND');
}
