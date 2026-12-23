//! Durable single-host queue. No production connector or arbitrary shell execution.
use anyhow::{anyhow, bail, Context, Result};
use rusqlite::{params, Connection, OptionalExtension, Row, Transaction, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{path::Path, time::{Duration, SystemTime, UNIX_EPOCH}};
use uuid::Uuid;

pub mod runtime;
pub mod scheduler;
pub mod parity;
pub const SCHEMA: &str = include_str!("schema.sql");
const TASK_FIELDS: &str = "id,idempotency_key,agent,kind,resource,payload,retry_safe,max_attempts,state,attempt,worker,lease_until_ms,created_ms,updated_ms,result";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NewTask {
    pub idempotency_key: String,
    pub agent: String,
    pub kind: String,
    pub resource: Option<String>,
    pub payload: Value,
    pub retry_safe: bool,
    pub max_attempts: u32,
}
#[derive(Debug, Clone, Serialize)]
pub struct Task {
    pub id: String,
    pub idempotency_key: String,
    pub agent: String,
    pub kind: String,
    pub resource: Option<String>,
    pub payload: Value,
    pub retry_safe: bool,
    pub max_attempts: u32,
    pub state: String,
    pub attempt: u32,
    pub worker: Option<String>,
    pub lease_until_ms: Option<i64>,
    pub created_ms: i64,
    pub updated_ms: i64,
    pub result: Option<Value>,
}
#[derive(Debug, Clone, Serialize)]
pub struct Claim { pub task: Task, pub lease_token: String }
#[derive(Debug, Clone, Serialize)]
pub struct Receipt {
    pub receipt_id: String, pub task_id: String, pub attempt: u32,
    pub outcome: String, pub result: Value, pub digest: String,
    pub committed_ms: i64, pub acknowledged_ms: Option<i64>,
}
#[derive(Debug, Clone, Serialize)]
pub struct Recovery { pub task_id: String, pub state: String }
pub struct Store { conn: Connection }

fn digest(s: &str) -> String { format!("{:x}", Sha256::digest(s.as_bytes())) }
fn uid() -> String { Uuid::new_v4().to_string() }
pub fn now_ms() -> i64 { SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis().min(i64::MAX as u128) as i64 }
fn json_value(s: String, idx: usize) -> rusqlite::Result<Value> {
    serde_json::from_str(&s).map_err(|e| rusqlite::Error::FromSqlConversionFailure(idx, rusqlite::types::Type::Text, Box::new(e)))
}
fn task(row: &Row<'_>) -> rusqlite::Result<Task> {
    Ok(Task {
        id: row.get(0)?, idempotency_key: row.get(1)?, agent: row.get(2)?, kind: row.get(3)?,
        resource: row.get(4)?, payload: json_value(row.get(5)?,5)?, retry_safe: row.get(6)?,
        max_attempts: row.get(7)?, state: row.get(8)?, attempt: row.get(9)?,
        worker: row.get(10)?, lease_until_ms: row.get(11)?, created_ms: row.get(12)?, updated_ms: row.get(13)?,
        result: row.get::<_,Option<String>>(14)?.map(|s|json_value(s,14)).transpose()?,
    })
}
fn receipt(row: &Row<'_>) -> rusqlite::Result<Receipt> {
    Ok(Receipt { receipt_id:row.get(0)?, task_id:row.get(1)?, attempt:row.get(2)?, outcome:row.get(3)?,
        result:json_value(row.get(4)?,4)?, digest:row.get(5)?, committed_ms:row.get(6)?, acknowledged_ms:row.get(7)? })
}
fn get_task(conn: &Connection, id: &str) -> Result<Task> {
    conn.query_row(&format!("SELECT {TASK_FIELDS} FROM tasks WHERE id=?1"),[id],task).optional()?.ok_or_else(||anyhow!("unknown task"))
}
fn event(tx:&Transaction<'_>,id:&str,kind:&str,attempt:u32,at:i64,detail:&Value)->Result<()> {
    tx.execute("INSERT INTO events(task_id,kind,attempt,created_ms,detail) VALUES (?1,?2,?3,?4,?5)",params![id,kind,attempt,at,serde_json::to_string(detail)?])?;
    Ok(())
}
fn validate_label(field:&str,v:&str)->Result<()> {
    if v.is_empty()||v.len()>160||!v.bytes().all(|b|b.is_ascii_alphanumeric()||b"._:/-".contains(&b)){bail!("invalid {field}");}
    Ok(())
}
fn validate_spec(s:&NewTask)->Result<()> {
    validate_label("idempotency key",&s.idempotency_key)?; validate_label("agent",&s.agent)?; validate_label("kind",&s.kind)?;
    if let Some(r)=&s.resource {validate_label("resource",r)?;}
    if !(1..=20).contains(&s.max_attempts){bail!("max_attempts must be 1..20");}
    if !s.retry_safe && s.max_attempts!=1 {bail!("non-replayable jobs must have max_attempts=1");}
    if serde_json::to_vec(&s.payload)?.len()>262144 {bail!("payload exceeds 256 KiB");}
    Ok(())
}
fn receipt_digest(id:&str,attempt:u32,outcome:&str,result:&Value)->Result<String>{
    Ok(digest(&serde_json::to_string(&json!({"task_id":id,"attempt":attempt,"outcome":outcome,"result":result}))?))
}
fn write_receipt(tx:&Transaction<'_>,id:&str,attempt:u32,token:&str,outcome:&str,result:&Value,at:i64)->Result<Receipt>{
    let receipt_id=uid(); let d=receipt_digest(id,attempt,outcome,result)?;
    tx.execute("INSERT INTO receipts(receipt_id,task_id,attempt,lease_token,outcome,result,digest,committed_ms) VALUES (?1,?2,?3,?4,?5,?6,?7,?8)",params![receipt_id,id,attempt,token,outcome,serde_json::to_string(result)?,d,at])?;
    Ok(Receipt{receipt_id,task_id:id.into(),attempt,outcome:outcome.into(),result:result.clone(),digest:d,committed_ms:at,acknowledged_ms:None})
}
fn expire_tx(tx:&Transaction<'_>,at:i64)->Result<Vec<Recovery>>{
    let items:Vec<(String,bool,u32,u32)> = {
        let mut stmt=tx.prepare("SELECT id,retry_safe,attempt,max_attempts FROM tasks WHERE state='running' AND lease_until_ms<=?1 ORDER BY id")?;
        let rows=stmt.query_map([at],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?)))?;
        rows.collect::<rusqlite::Result<_>>()?
    };
    let mut out=Vec::new();
    for (id,safe,attempt,max) in items {
        // Non-replayable work may have produced an external effect before losing the lease.
        let next=if !safe {"uncertain"} else if attempt<max {"queued"} else {"failed"};
        let result=json!({"reason":"lease_expired","replay_safe":safe});
        let encoded=if next=="failed" {Some(serde_json::to_string(&result)?)}else{None};
        tx.execute("UPDATE tasks SET state=?2,worker=NULL,lease_token=NULL,lease_until_ms=NULL,updated_ms=?3,result=?4 WHERE id=?1",params![id,next,at,encoded])?;
        event(tx,&id,"lease_expired",attempt,at,&json!({"next":next}))?;
        if next=="failed" { write_receipt(tx,&id,attempt,"system-expired","failed",&result,at)?; }
        out.push(Recovery{task_id:id,state:next.into()});
    }
    Ok(out)
}

impl Store {
    pub fn open(path:impl AsRef<Path>)->Result<Self>{
        let conn=Connection::open(path).context("open queue database")?;
        conn.busy_timeout(Duration::from_secs(10))?;
        // Reject unrelated databases before changing their journal mode or schema.
        fn verify_identity(c:&Connection)->Result<()> {
            let id:i64=c.query_row("PRAGMA application_id",[],|r|r.get(0))?;
            let version:i64=c.query_row("PRAGMA user_version",[],|r|r.get(0))?;
            if id==1262832726 && version==1 {return Ok(());}
            let existing:i64=c.query_row("SELECT COUNT(*) FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%'",[],|r|r.get(0))?;
            if id!=0 || version!=0 || existing!=0 {bail!("database is not an empty or compatible Kelvin staging database");}
            Ok(())
        }
        verify_identity(&conn)?;
        conn.execute_batch("PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;")?;
        conn.execute_batch("BEGIN IMMEDIATE;")?;
        verify_identity(&conn)?;
        conn.execute_batch(&format!("{SCHEMA} COMMIT;"))?;
        Ok(Self{conn})
    }
    pub fn submit(&mut self,spec:&NewTask,at:i64)->Result<Task>{
        validate_spec(spec)?;
        let hash=digest(&serde_json::to_string(spec)?);
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let existing:Option<(String,String)>=tx.query_row("SELECT id,spec_hash FROM tasks WHERE idempotency_key=?1",[&spec.idempotency_key],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
        if let Some((id,old))=existing {
            if old!=hash{bail!("idempotency conflict: same key, different task");}
            let t=get_task(&tx,&id)?;tx.commit()?;return Ok(t);
        }
        let id=uid();
        tx.execute("INSERT INTO tasks(id,idempotency_key,spec_hash,agent,kind,resource,payload,retry_safe,max_attempts,state,created_ms,updated_ms) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,'queued',?10,?10)",params![id,spec.idempotency_key,hash,spec.agent,spec.kind,spec.resource,serde_json::to_string(&spec.payload)?,spec.retry_safe,spec.max_attempts,at])?;
        event(&tx,&id,"queued",0,at,&json!({}))?;
        let t=get_task(&tx,&id)?;tx.commit()?;Ok(t)
    }
    pub fn get(&self,id:&str)->Result<Task>{get_task(&self.conn,id)}
    pub fn list(&self,limit:u32)->Result<Vec<Task>>{
        let mut stmt=self.conn.prepare(&format!("SELECT {TASK_FIELDS} FROM tasks ORDER BY created_ms DESC,id DESC LIMIT ?1"))?;
        let rows=stmt.query_map([limit.clamp(1,1000)],task)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
    pub fn claim(&mut self,worker:&str,kind:&str,lease_ms:i64,at:i64)->Result<Option<Claim>>{
        validate_label("worker",worker)?;validate_label("kind",kind)?;
        if !(1_000..=3_600_000).contains(&lease_ms){bail!("lease must be 1s..1h");}
        let until=at.checked_add(lease_ms).ok_or_else(||anyhow!("invalid lease deadline"))?;
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        expire_tx(&tx,at)?;
        // Resource stays locked by uncertain work until explicit reconciliation.
        let candidate:Option<String>=tx.query_row("SELECT t.id FROM tasks t WHERE t.state='queued' AND t.kind=?1 AND t.attempt<t.max_attempts AND (t.resource IS NULL OR NOT EXISTS(SELECT 1 FROM tasks busy WHERE busy.resource=t.resource AND busy.state IN ('running','uncertain'))) ORDER BY t.created_ms,t.id LIMIT 1",[kind],|r|r.get(0)).optional()?;
        let Some(id)=candidate else {tx.commit()?;return Ok(None)};
        let token=uid();
        let changed=tx.execute("UPDATE tasks SET state='running',attempt=attempt+1,worker=?2,lease_token=?3,lease_until_ms=?4,updated_ms=?5 WHERE id=?1 AND state='queued'",params![id,worker,token,until,at])?;
        if changed!=1{bail!("claim conflict");}
        let t=get_task(&tx,&id)?;
        event(&tx,&id,"claimed",t.attempt,at,&json!({"worker":worker,"until_ms":until}))?;
        tx.commit()?;Ok(Some(Claim{task:t,lease_token:token}))
    }
    /// Targeted claim: other workers must never execute this remote job.
    pub fn claim_exact(&mut self,id:&str,worker:&str,at:i64)->Result<Option<Claim>> {
        validate_label("worker",worker)?;
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let t=get_task(&tx,id)?;
        if t.state!="queued" || t.kind!="remote" || t.attempt!=0 {tx.commit()?;return Ok(None);}
        let token=uid(); let until=at.checked_add(600_000).ok_or_else(||anyhow!("clock"))?;
        let changed=tx.execute("UPDATE tasks SET state='running',attempt=1,worker=?2,lease_token=?3,lease_until_ms=?4,updated_ms=?5 WHERE id=?1 AND state='queued' AND attempt=0",params![id,worker,token,until,at])?;
        if changed!=1{bail!("claim conflict");}
        event(&tx,id,"claimed",1,at,&json!({"worker":worker}))?;
        let task=get_task(&tx,id)?;tx.commit()?;Ok(Some(Claim{task,lease_token:token}))
    }
    pub fn saved_receipt(&self,id:&str)->Result<Option<Receipt>>{
        Ok(self.conn.query_row("SELECT receipt_id,task_id,attempt,outcome,result,digest,committed_ms,acknowledged_ms FROM receipts WHERE task_id=?1 ORDER BY attempt DESC LIMIT 1",[id],receipt).optional()?)
    }
    /// Used only while holding the OS lock for this exact remote task. If execution was
    /// interrupted, do not repeat a model call or claim that an external action succeeded.
    pub fn interrupt_remote(&mut self,id:&str,at:i64)->Result<Receipt>{
        if let Some(r)=self.saved_receipt(id)?{return Ok(r);}
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let t=get_task(&tx,id)?;
        if t.kind!="remote"||!matches!(t.state.as_str(),"queued"|"running"|"uncertain"){bail!("invalid interruption");}
        let result=json!({"outcome":"uncertain","provider":"none","text":"Execution interrupted or lease expired; not replayed."});
        tx.execute("UPDATE tasks SET state='uncertain',result=?2,worker=NULL,lease_token=NULL,lease_until_ms=NULL,updated_ms=?3 WHERE id=?1",params![id,serde_json::to_string(&result)?,at])?;
        let r=write_receipt(&tx,id,t.attempt,"remote-interrupted","failed",&result,at)?;
        event(&tx,id,"interrupted",t.attempt,at,&json!({"receipt_id":r.receipt_id}))?;
        tx.commit()?;Ok(r)
    }
    pub fn heartbeat(&mut self,id:&str,token:&str,lease_ms:i64,at:i64)->Result<i64>{
        if !(1_000..=3_600_000).contains(&lease_ms){bail!("invalid lease duration");}
        let until=at.checked_add(lease_ms).ok_or_else(||anyhow!("invalid lease deadline"))?;
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let changed=tx.execute("UPDATE tasks SET lease_until_ms=MAX(lease_until_ms,?3),updated_ms=?4 WHERE id=?1 AND state='running' AND lease_token=?2 AND lease_until_ms>?4",params![id,token,until,at])?;
        if changed!=1{bail!("lease lost or expired");}
        let deadline:i64=tx.query_row("SELECT lease_until_ms FROM tasks WHERE id=?1",[id],|r|r.get(0))?;
        tx.commit()?;Ok(deadline)
    }
    pub fn finish(&mut self,id:&str,token:&str,outcome:&str,result:&Value,at:i64)->Result<Receipt>{
        if !matches!(outcome,"completed"|"failed"){bail!("invalid completion outcome");}
        let encoded=serde_json::to_string(result)?; if encoded.len()>262144{bail!("result exceeds 256 KiB");}
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        // Lost response after commit: return the same receipt only for the original token and exact content.
        let saved:Option<Receipt>=tx.query_row("SELECT receipt_id,task_id,attempt,outcome,result,digest,committed_ms,acknowledged_ms FROM receipts WHERE task_id=?1 AND lease_token=?2",params![id,token],receipt).optional()?;
        if let Some(r)=saved {
            if r.digest!=receipt_digest(id,r.attempt,outcome,result)?{bail!("completion conflict");}
            tx.commit()?;return Ok(r);
        }
        let t=get_task(&tx,id)?;
        let changed=tx.execute("UPDATE tasks SET state=?3,result=?4,worker=NULL,lease_token=NULL,lease_until_ms=NULL,updated_ms=?5 WHERE id=?1 AND state='running' AND lease_token=?2 AND lease_until_ms>?5",params![id,token,outcome,encoded,at])?;
        if changed!=1{bail!("stale or expired completion; reconcile uncertain work instead");}
        let r=write_receipt(&tx,id,t.attempt,token,outcome,result,at)?;
        event(&tx,id,"finished",t.attempt,at,&json!({"outcome":outcome,"receipt_id":r.receipt_id}))?;
        tx.commit()?;Ok(r)
    }
    pub fn recover(&mut self,at:i64)->Result<Vec<Recovery>>{
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let out=expire_tx(&tx,at)?;tx.commit()?;Ok(out)
    }
    pub fn pending_receipts(&self)->Result<Vec<Receipt>>{
        let mut s=self.conn.prepare("SELECT receipt_id,task_id,attempt,outcome,result,digest,committed_ms,acknowledged_ms FROM receipts WHERE acknowledged_ms IS NULL ORDER BY committed_ms,receipt_id LIMIT 1000")?;
        let rows=s.query_map([],receipt)?; Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
    pub fn acknowledge_delivered(&mut self,receipt_id:&str,at:i64)->Result<()>{
        let saved:Option<String>=self.conn.query_row("SELECT r.digest FROM receipts r JOIN tasks t ON t.id=r.task_id WHERE r.receipt_id=?1 AND t.kind='remote'",[receipt_id],|r|r.get(0)).optional()?;
        if let Some(digest)=saved{self.acknowledge(receipt_id,&digest,at)?;}
        // An already delivered receipt may belong to a prior local installation. Never rerun.
        Ok(())
    }
    pub fn acknowledge(&mut self,receipt_id:&str,expected_digest:&str,at:i64)->Result<Receipt>{
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let r:Receipt=tx.query_row("SELECT receipt_id,task_id,attempt,outcome,result,digest,committed_ms,acknowledged_ms FROM receipts WHERE receipt_id=?1",[receipt_id],receipt).optional()?.ok_or_else(||anyhow!("unknown receipt"))?;
        if r.digest!=expected_digest{bail!("receipt digest mismatch");}
        tx.execute("UPDATE receipts SET acknowledged_ms=COALESCE(acknowledged_ms,?2) WHERE receipt_id=?1",params![receipt_id,at])?;
        let r=tx.query_row("SELECT receipt_id,task_id,attempt,outcome,result,digest,committed_ms,acknowledged_ms FROM receipts WHERE receipt_id=?1",[receipt_id],receipt)?;
        tx.commit()?;Ok(r)
    }
    pub fn cancel_queued(&mut self,id:&str,at:i64)->Result<Receipt>{
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let t=get_task(&tx,id)?;
        if t.state!="queued"{bail!("only queued tasks can be cancelled; do not assume running work stopped");}
        let result=json!({"reason":"cancelled_before_dispatch"});
        tx.execute("UPDATE tasks SET state='cancelled',result=?2,updated_ms=?3 WHERE id=?1",params![id,serde_json::to_string(&result)?,at])?;
        let r=write_receipt(&tx,id,t.attempt,"system-cancel","cancelled",&result,at)?;
        event(&tx,id,"cancelled",t.attempt,at,&json!({"receipt_id":r.receipt_id}))?;
        tx.commit()?;Ok(r)
    }
    pub fn reconcile(&mut self,id:&str,outcome:&str,evidence:&str,at:i64)->Result<Receipt>{
        if !matches!(outcome,"completed"|"failed"){bail!("invalid reconciliation outcome");}
        if evidence.trim().len()<12 || evidence.len()>16384 {bail!("provide concrete local verification evidence (12..16384 bytes)");}
        let tx=self.conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let t=get_task(&tx,id)?;
        if t.state!="uncertain"{bail!("task is not uncertain");}
        let result=json!({"reconciled":true,"evidence":evidence});
        tx.execute("UPDATE tasks SET state=?2,result=?3,updated_ms=?4 WHERE id=?1",params![id,outcome,serde_json::to_string(&result)?,at])?;
        let r=write_receipt(&tx,id,t.attempt,"operator-reconciled",outcome,&result,at)?;
        event(&tx,id,"reconciled",t.attempt,at,&json!({"receipt_id":r.receipt_id}))?;
        tx.commit()?;Ok(r)
    }
    pub fn counts(&self)->Result<Value>{
        let mut stmt=self.conn.prepare("SELECT state,COUNT(*) FROM tasks GROUP BY state")?;
        let mut out=serde_json::Map::new();
        let rows=stmt.query_map([],|r|Ok((r.get::<_,String>(0)?,r.get::<_,i64>(1)?)))?;
        for v in rows {let (k,n)=v?;out.insert(k,json!(n));}
        Ok(Value::Object(out))
    }
}
