//! Local, durable diagnostic schedules. Separate private review DB.
//! No legacy/OpenClaw ingress, no model inference, no arbitrary commands.
//! Local operator review. Only fixed read-only diagnostic tools may be scheduled.
use anyhow::{bail, Result};
use fs2::FileExt;
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use std::{fs::{self, File, OpenOptions}, path::Path};
#[cfg(unix)]
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt, MetadataExt};
use uuid::Uuid;
use serde::Serialize;

const MIN_INTERVAL: i64 = 60_000;
const MAX_INTERVAL: i64 = 31 * 86_400_000;
const MAX_SCHEDULES: i64 = 128;
const TOOLS: &[&str] = &[
    "system.health", "git.version", "github.version", "cloudflare.version",
    "xcode.version", "simulator.list", "mac.permissions", "browser.apps",
];

pub struct Scheduler {
    db: Connection,
    // The OS releases the exclusive lock when the process terminates.
    _exclusive: File,
}
#[derive(Debug, Clone)]
pub struct Occurrence {
    pub id: String,
    pub schedule_id: String,
    pub tool: String,
    pub due_ms: i64,
}
#[derive(Debug, Clone, Serialize)]
pub struct Completion {
    pub receipt_id: String,
    pub outcome: String,
}
fn private_file(path: &Path, create: bool) -> Result<File> {
    let mut opts = OpenOptions::new();
    opts.read(true).write(true).create(create);
    #[cfg(unix)]
    opts.mode(0o600).custom_flags(libc::O_NOFOLLOW);
    let f = opts.open(path)?;
    let m = f.metadata()?;
    if !m.is_file() { bail!("not a regular file"); }
    #[cfg(unix)]
    if m.permissions().mode() & 0o077 != 0 || m.uid() != unsafe { libc::geteuid() } { bail!("file must be private and owned by this user"); }
    Ok(f)
}
impl Scheduler {
    pub fn open(root: &Path) -> Result<Self> {
        let meta = fs::symlink_metadata(root)?;
        if !meta.is_dir() || meta.file_type().is_symlink() {
            bail!("create a private scheduler directory first");
        }
        #[cfg(unix)]
        if meta.permissions().mode() & 0o077 != 0 || meta.uid() != unsafe { libc::geteuid() } {
            bail!("directory must have mode 0700");
        }
        let canonical = fs::canonicalize(root)?;
        if canonical.components().any(|x| x.as_os_str() == ".openclaw") {
            bail!("legacy namespace is prohibited");
        }
        let lock = private_file(&root.join("scheduler.lock"), true)?;
        FileExt::try_lock_exclusive(&lock)?;
        let path = root.join("scheduler.sqlite");
        let _private = private_file(&path, true)?;
        let db = Connection::open(path)?;
        db.busy_timeout(std::time::Duration::from_secs(5))?;
        let identity: i64 = db.pragma_query_value(None, "application_id", |r| r.get(0))?;
        let count: i64 = db.query_row(
            "SELECT count(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'", [], |r| r.get(0))?;
        if !(identity == 0 && count == 0) && identity != 0x4b535331 {
            bail!("foreign scheduler database");
        }
        if identity == 0x4b535331 {
            let v: i64 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
            if v != 1 { bail!("unsupported scheduler schema"); }
        }
        db.pragma_update(None, "journal_mode", "WAL")?;
        db.pragma_update(None, "synchronous", "FULL")?;
        db.pragma_update(None, "foreign_keys", true)?;
        let tx = db.unchecked_transaction()?;
        if identity == 0 && count == 0 {
            tx.pragma_update(None, "application_id", 0x4b535331_i64)?;
            tx.pragma_update(None, "user_version", 1_i64)?;
            tx.execute_batch("
                CREATE TABLE schedules (
                    id TEXT PRIMARY KEY, tool TEXT NOT NULL,
                    interval_ms INTEGER NOT NULL CHECK(interval_ms >= 60000),
                    next_ms INTEGER NOT NULL, enabled INTEGER NOT NULL CHECK(enabled IN (0,1))
                );
                CREATE TABLE occurrences (
                    id TEXT PRIMARY KEY, schedule_id TEXT NOT NULL REFERENCES schedules(id),
                    due_ms INTEGER NOT NULL,
                    state TEXT NOT NULL CHECK(state IN ('pending','terminal')),
                    receipt_id TEXT UNIQUE, outcome TEXT,
                    failures INTEGER NOT NULL DEFAULT 0, retry_after_ms INTEGER NOT NULL DEFAULT 0,
                    UNIQUE(schedule_id,due_ms)
                );
                CREATE INDEX pending_occurrences ON occurrences(state,due_ms);
                CREATE UNIQUE INDEX one_pending_per_schedule
                  ON occurrences(schedule_id) WHERE state='pending';
            ")?;
        } else if identity != 0x4b535331 {
            bail!("foreign scheduler database");
        } else {
            let version: i64 = tx.pragma_query_value(None, "user_version", |r| r.get(0))?;
            if version != 1 { bail!("unsupported scheduler schema"); }
        }
        tx.commit()?;
        Ok(Self { db, _exclusive: lock })
    }

    pub fn add(&mut self, id: &str, tool: &str, interval_ms: i64, first_ms: i64) -> Result<()> {
        if id.is_empty() || id.len()>64 || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b)) {
            bail!("invalid schedule identifier");
        }
        if !TOOLS.contains(&tool) || !(MIN_INTERVAL..=MAX_INTERVAL).contains(&interval_ms) || first_ms < 0 {
            bail!("unsupported tool or schedule");
        }
        let tx = self.db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let count: i64 = tx.query_row("SELECT count(*) FROM schedules", [], |r| r.get(0))?;
        if count >= MAX_SCHEDULES { bail!("schedule limit"); }
        tx.execute("INSERT INTO schedules VALUES (?1,?2,?3,?4,1)",
                   params![id,tool,interval_ms,first_ms])?;
        tx.commit()?;
        Ok(())
    }

    pub fn set_enabled(&mut self, id: &str, enabled: bool) -> Result<()> {
        if self.db.execute("UPDATE schedules SET enabled=?2 WHERE id=?1",
            params![id, if enabled { 1 } else { 0 }])? != 1 { bail!("unknown schedule"); }
        Ok(())
    }

    pub fn status(&self) -> Result<serde_json::Value> {
        let mut stmt=self.db.prepare("SELECT id,tool,interval_ms,next_ms,enabled FROM schedules ORDER BY id")?;
        let schedules=stmt.query_map([],|r|Ok(serde_json::json!({
            "id":r.get::<_,String>(0)?,"tool":r.get::<_,String>(1)?,
            "interval_ms":r.get::<_,i64>(2)?,"next_ms":r.get::<_,i64>(3)?,
            "enabled":r.get::<_,i64>(4)?==1
        })))?.collect::<rusqlite::Result<Vec<_>>>()?;
        let mut stmt=self.db.prepare("SELECT id,schedule_id,due_ms,state,receipt_id,outcome,failures,retry_after_ms FROM occurrences ORDER BY due_ms DESC,id LIMIT 100")?;
        let runs=stmt.query_map([],|r|Ok(serde_json::json!({
            "id":r.get::<_,String>(0)?,"schedule":r.get::<_,String>(1)?,
            "due_ms":r.get::<_,i64>(2)?,"state":r.get::<_,String>(3)?,
            "receipt":r.get::<_,Option<String>>(4)?,"outcome":r.get::<_,Option<String>>(5)?,
            "failures":r.get::<_,i64>(6)?,"retry_after_ms":r.get::<_,i64>(7)?
        })))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(serde_json::json!({"mode":"local-diagnostics-review","schedules":schedules,"recent_occurrences":runs}))
    }

    // Persist the occurrence ID BEFORE dispatch; missed intervals coalesce into one.
    // Only one unfinished occurrence per schedule; no new ID on retry/restart.
    fn next(&mut self, now_ms: i64) -> Result<Option<Occurrence>> {
        if now_ms < 0 { bail!("invalid clock"); }
        let tx = self.db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let pending: Option<Occurrence> = tx.query_row(
            "SELECT o.id,s.id,s.tool,o.due_ms
             FROM occurrences o JOIN schedules s ON s.id=o.schedule_id
             WHERE o.state='pending' AND s.enabled=1 AND o.retry_after_ms<=?1 ORDER BY o.due_ms,o.id LIMIT 1",
            [now_ms], |r| Ok(Occurrence{id:r.get(0)?,schedule_id:r.get(1)?,tool:r.get(2)?,due_ms:r.get(3)?})
        ).optional()?;
        if pending.is_some() { tx.commit()?; return Ok(pending); }
        let due: Option<(String,String,i64,i64)> = tx.query_row(
            "SELECT s.id,s.tool,s.next_ms,s.interval_ms FROM schedules s
             WHERE s.enabled=1 AND s.next_ms<=?1 AND NOT EXISTS
                (SELECT 1 FROM occurrences o WHERE o.schedule_id=s.id AND o.state='pending')
             ORDER BY s.next_ms,s.id LIMIT 1",
            [now_ms], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))
        ).optional()?;
        let Some((schedule_id,tool,due_ms,interval)) = due else {
            tx.commit()?; return Ok(None);
        };
        let after = now_ms.checked_add(interval).ok_or_else(|| anyhow::anyhow!("clock overflow"))?;
        let id = Uuid::new_v4().to_string();
        tx.execute("INSERT INTO occurrences (id,schedule_id,due_ms,state) VALUES (?1,?2,?3,'pending')",
                   params![id,schedule_id,due_ms])?;
        tx.execute("UPDATE schedules SET next_ms=?2 WHERE id=?1", params![schedule_id,after])?;
        tx.commit()?;
        Ok(Some(Occurrence{id,schedule_id,tool,due_ms}))
    }

    // Dispatch contract: executor must deduplicate using occurrence.id exactly;
    // a transport failure preserves pending state and does NOT imply safe replay.
    pub fn tick<F>(&mut self, now_ms: i64, mut execute: F) -> Result<Option<Completion>>
    where F: FnMut(&Occurrence) -> Result<Completion> {
        let Some(o) = self.next(now_ms)? else { return Ok(None); };
        if !TOOLS.contains(&o.tool.as_str()) { bail!("invalid persisted tool"); }
        let c = match execute(&o) {
            Ok(c) => c,
            Err(e) => {
                // Preserve the same occurrence identity, delay retry and allow other
                // schedules through. This is transport retry, not effect replay.
                let failures: i64 = self.db.query_row("SELECT failures FROM occurrences WHERE id=?1",
                    [&o.id], |r| r.get(0))?;
                let delay = 5_000_i64 * (1_i64 << failures.clamp(0,6));
                self.db.execute("UPDATE occurrences SET failures=failures+1,retry_after_ms=?2 WHERE id=?1 AND state='pending'",
                    params![o.id,now_ms.saturating_add(delay)])?;
                return Err(e);
            }
        };
        Uuid::parse_str(&c.receipt_id)?;
        if !matches!(c.outcome.as_str(), "completed" | "failed" | "uncertain" | "cancelled") {
            bail!("unknown receipt outcome");
        }
        if self.db.execute(
            "UPDATE occurrences SET state='terminal',receipt_id=?2,outcome=?3
             WHERE id=?1 AND state='pending'",
             params![o.id,c.receipt_id,c.outcome])? != 1 { bail!("occurrence state changed"); }
        Ok(Some(c))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn root() -> tempfile::TempDir {
        let d=tempfile::tempdir().unwrap();
        #[cfg(unix)]
        fs::set_permissions(d.path(),fs::Permissions::from_mode(0o700)).unwrap();
        d
    }
    fn result(outcome:&str)->Completion {
        Completion{receipt_id:Uuid::new_v4().to_string(),outcome:outcome.into()}
    }
    #[test] fn coalesce_sleep_and_avoid_duplicate() {
        let d=root(); let mut s=Scheduler::open(d.path()).unwrap();
        s.add("health","system.health",60_000,0).unwrap();
        let now=1_000_000;
        assert!(s.tick(now, |_| Ok(result("completed"))).unwrap().is_some());
        assert!(s.tick(now, |_| panic!("duplicate")).unwrap().is_none());
        assert!(s.tick(now+59_999, |_| panic!("too early")).unwrap().is_none());
        assert!(s.tick(now+60_000, |_| Ok(result("completed"))).unwrap().is_some());
    }
    #[test] fn restart_reuses_id_and_holds_uncertain() {
        let d=root(); let mut s=Scheduler::open(d.path()).unwrap();
        s.add("health","system.health",60_000,0).unwrap();
        let mut saved=String::new();
        assert!(s.tick(0,|o|{saved=o.id.clone();bail!("simulated missing ACK")}).is_err());
        drop(s);
        let mut s=Scheduler::open(d.path()).unwrap();
        assert!(s.tick(4999, |_| panic!("backoff")).unwrap().is_none());
        assert!(s.tick(5000,|o|{assert_eq!(o.id,saved);Ok(result("uncertain"))}).unwrap().is_some());
        assert!(s.tick(5001, |_| panic!("uncertain occurrence repeated")).unwrap().is_none());
    }
    #[test] fn hold_disabled_and_reject_shell() {
        let d=root(); let mut s=Scheduler::open(d.path()).unwrap();
        assert!(s.add("bad","arbitrary.shell",60_000,0).is_err());
        s.add("health","system.health",60_000,0).unwrap();
        s.set_enabled("health",false).unwrap();
        assert!(s.tick(0, |_| panic!("disabled")).unwrap().is_none());
    }
    #[test] fn lock_single_instance() {
        let d=root(); let _s=Scheduler::open(d.path()).unwrap();
        assert!(Scheduler::open(d.path()).is_err());
    }
    #[test] fn reject_foreign_db() {
        let d=root();
        let path=d.path().join("scheduler.sqlite");
        let _=private_file(&path,true).unwrap();
        let c=Connection::open(path).unwrap();
        c.execute("CREATE TABLE unrelated(x)", []).unwrap();
        drop(c);
        assert!(Scheduler::open(d.path()).is_err());
    }
}
