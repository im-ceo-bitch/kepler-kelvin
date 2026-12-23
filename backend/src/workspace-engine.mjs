// Dedicated opt-in transport for Rust. No legacy gateway claim or arbitrary tool routes.
export const engineTools = new Set(['system.health','git.version','github.version','cloudflare.version','xcode.version','simulator.list','mac.permissions','browser.apps','provider.status']);
export async function engineRoute({path,req,env,d,owner,t,db,guardSQL,guardArgs,body,fail,json,hash,digest32,uuid,change,key,seal,open,enc,dec,aad}) {
 if(!d||req.method!=='POST')fail(404,'NOT_FOUND');
 const b=await body(req,65536);
 if(!digest32(b?.lease))fail(400,'INVALID_LEASE');
 const digest=await hash(b.lease);
 const scope="device_id=? AND user_id=? AND execution_mode IN ('answer','tool')";
 if(path==='device/engine/claim'){
  // The caller generated and persisted the lease before this HTTP request. Retry recovers
  // precisely the same claim, not another job; a timed-out model is never redispatched.
  const prior=await db("SELECT id,payload,execution_mode,lease_until,state,engine_outcome,engine_receipt FROM kelvin_workstation_tasks WHERE "+scope+" AND lease_digest=?",d.id,owner,digest).first();
  const project=async r=>({id:r.id,mode:r.execution_mode,text:dec.decode(await open(await key(),r.payload,aad(r.id))),mayExecute:env.KELVIN_ENGINE_V1==='enabled'&&r.state==='running'&&r.lease_until>t});
  if(prior){
   if(prior.state==='cancelled')return json({claim:null});
   if(prior.engine_receipt)return json({claim:null,deliveredReceipt:prior.engine_receipt});
   return json({claim:await project(prior)});
  }
  if(env.KELVIN_ENGINE_V1!=='enabled')fail(503,'ENGINE_DISABLED');
  // Expired execution is visibly uncertain, not implicitly retried. Its unique lease
  // remains valid for receipt delivery if the local result was durably committed.
  await change(db("UPDATE kelvin_workstation_tasks SET state='completed',engine_outcome='uncertain',updated=? WHERE "+scope+" AND state='running' AND lease_until<=? AND "+guardSQL,t,d.id,owner,t,...guardArgs));
  const r=await db("UPDATE kelvin_workstation_tasks SET state='running',lease_digest=?,lease_until=?,attempt=attempt+1,updated=? WHERE id=(SELECT id FROM kelvin_workstation_tasks WHERE "+scope+" AND state='queued' AND attempt=0 ORDER BY priority DESC,created,id LIMIT 1) AND "+guardSQL+" AND EXISTS(SELECT 1 FROM kelvin_workstation_devices WHERE id=? AND worker_running=1) AND (SELECT count(*) FROM kelvin_workstation_tasks WHERE device_id=? AND state='running' AND lease_until>?)<2 RETURNING id,payload,execution_mode,lease_until,state,engine_outcome",digest,t+600,t,d.id,owner,...guardArgs,d.id,d.id,t).first();
  return json({claim:r?await project(r):null});
 }
 if(path==='device/engine/complete'){
  // Completion is deliberately independent of the admission flag: drain old outbox even
  // if admission is disabled. A revoked device is denied before this route is entered.
  if(!uuid(b?.id)||!uuid(b?.receipt)||!['completed','failed','uncertain'].includes(b?.outcome)||!['codex','claude','local','none'].includes(b?.provider)||typeof b?.text!=='string'||enc.encode(b.text).length>16000||b.text.length>12000)fail(400,'INVALID_ENGINE_RECEIPT');
  if(b.outcome==='completed'&&!b.text.trim())fail(400,'EMPTY_ENGINE_RESULT');
  const response=JSON.stringify({provider:b.provider,text:b.text,outcome:b.outcome});
  const fingerprint=await hash(JSON.stringify({id:b.id,receipt:b.receipt,response}));
  const row=await db("SELECT state,execution_mode,engine_outcome,engine_receipt,engine_digest FROM kelvin_workstation_tasks WHERE id=? AND "+scope+" AND lease_digest=?",b.id,d.id,owner,digest).first();
  if(!row)fail(409,'LEASE_LOST');
  if(row.engine_receipt){if(row.engine_receipt!==b.receipt||row.engine_digest!==fingerprint)fail(409,'RECEIPT_CONFLICT');return json({ok:true,receipt:b.receipt});}
  if(row.state!=='running'&&!(row.state==='completed'&&row.engine_outcome==='uncertain'))fail(409,'LEASE_LOST');
  if(b.outcome==='completed'&&((row.execution_mode==='answer'&&!['codex','claude'].includes(b.provider))||(row.execution_mode==='tool'&&b.provider!=='local')))fail(400,'INVALID_ENGINE_PROVIDER');
  const encrypted=await seal(await key(),enc.encode(response),aad(b.id)+':engine');
  const n=await change(db("UPDATE kelvin_workstation_tasks SET state='completed',engine_outcome=?,engine_receipt=?,engine_digest=?,engine_response=?,updated=?,lease_until=NULL WHERE id=? AND "+scope+" AND lease_digest=? AND engine_receipt IS NULL AND (state='running' OR (state='completed' AND engine_outcome='uncertain')) AND "+guardSQL,b.outcome,b.receipt,fingerprint,encrypted,t,b.id,d.id,owner,digest,...guardArgs));
  if(!n){
   const prior=await db("SELECT engine_receipt,engine_digest FROM kelvin_workstation_tasks WHERE id=? AND "+scope+" AND lease_digest=?",b.id,d.id,owner,digest).first();
   if(prior?.engine_receipt===b.receipt&&prior.engine_digest===fingerprint)return json({ok:true,receipt:b.receipt});
   fail(409,'LEASE_LOST');
  }
  return json({ok:true,receipt:b.receipt});
 }
 fail(404,'NOT_FOUND');
}
