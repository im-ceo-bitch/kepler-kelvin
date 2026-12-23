use kelvin_engine::{NewTask,Store};
use serde_json::json;
use tempfile::tempdir;

fn spec(key:&str,resource:Option<&str>,safe:bool)->NewTask{
    NewTask{idempotency_key:key.into(),agent:"kelvin".into(),kind:"noop".into(),resource:resource.map(str::to_owned),payload:json!({"test":true}),retry_safe:safe,max_attempts:if safe{2}else{1}}
}
#[test]
fn idempotent_submission_restart_and_conflict(){
    let d=tempdir().unwrap();let p=d.path().join("db");
    let s=spec("same",None,true);
    let id={let mut db=Store::open(&p).unwrap();db.submit(&s,0).unwrap().id};
    let mut db=Store::open(&p).unwrap();assert_eq!(db.submit(&s,1).unwrap().id,id);
    let mut different=s;different.payload=json!({"different":true});assert!(db.submit(&different,2).is_err());
}
#[test]
fn receipt_exact_repeat_and_ack_after_restart(){
    let d=tempdir().unwrap();let p=d.path().join("db");
    let (id,token,old)={let mut db=Store::open(&p).unwrap();
        let t=db.submit(&spec("a",None,true),0).unwrap();
        let c=db.claim("a","noop",1000,1).unwrap().unwrap();
        let r=db.finish(&t.id,&c.lease_token,"completed",&json!({"ok":true}),2).unwrap();
        (t.id,c.lease_token,r)};
    let mut db=Store::open(&p).unwrap();
    let r=db.finish(&id,&token,"completed",&json!({"ok":true}),9000).unwrap();
    assert_eq!(r.receipt_id,old.receipt_id);assert_eq!(r.digest,old.digest);
    assert!(db.finish(&id,&token,"completed",&json!({"ok":false}),9001).is_err());
    assert!(db.acknowledge(&r.receipt_id,"wrong",3).is_err());
    assert_eq!(db.pending_receipts().unwrap().len(),1);
    let a=db.acknowledge(&r.receipt_id,&r.digest,4).unwrap();assert_eq!(a.acknowledged_ms,Some(4));
    assert_eq!(db.acknowledge(&r.receipt_id,&r.digest,99).unwrap().acknowledged_ms,Some(4));
    assert_eq!(db.pending_receipts().unwrap().len(),0);
}
#[test]
fn safe_restart_fences_old_attempt(){
    let d=tempdir().unwrap();let p=d.path().join("db");let mut db=Store::open(&p).unwrap();
    let id=db.submit(&spec("a",None,true),0).unwrap().id;
    let first=db.claim("a","noop",1000,1).unwrap().unwrap();drop(db);
    let mut db=Store::open(&p).unwrap();
    let second=db.claim("b","noop",1000,1001).unwrap().unwrap();
    assert_eq!(second.task.id,id);assert_eq!(second.task.attempt,2);assert_ne!(second.lease_token,first.lease_token);
    assert!(db.finish(&id,&first.lease_token,"completed",&json!(1),1002).is_err());
    assert!(db.heartbeat(&id,&first.lease_token,1000,1002).is_err());
    assert!(db.finish(&id,&second.lease_token,"completed",&json!(1),1002).is_ok());
}
#[test]
fn uncertain_work_keeps_resource_locked(){
    let d=tempdir().unwrap();let p=d.path().join("db");let mut a=Store::open(&p).unwrap();let mut b=Store::open(&p).unwrap();
    let id=a.submit(&spec("a",Some("desktop/mac"),false),0).unwrap().id;
    let next=a.submit(&spec("b",Some("desktop/mac"),true),1).unwrap();
    let c=a.claim("a","noop",1000,2).unwrap().unwrap();assert_eq!(c.task.id,id);
    assert!(b.claim("b","noop",1000,3).unwrap().is_none());
    b.recover(1002).unwrap();assert_eq!(b.get(&id).unwrap().state,"uncertain");
    assert!(b.claim("b","noop",1000,1003).unwrap().is_none());
    assert!(b.finish(&id,&c.lease_token,"completed",&json!(true),1003).is_err());
    b.reconcile(&id,"failed","Verified no external side effect",1004).unwrap();
    assert_eq!(b.claim("b","noop",1000,1005).unwrap().unwrap().task.id,next.id);
}
#[test]
fn separate_resources_concurrent_and_heartbeat(){
    let d=tempdir().unwrap();let p=d.path().join("db");let mut a=Store::open(&p).unwrap();let mut b=Store::open(&p).unwrap();
    a.submit(&spec("a",Some("browser/sales"),true),0).unwrap();
    b.submit(&spec("b",Some("browser/engineer"),true),1).unwrap();
    let a1=a.claim("a","noop",1000,2).unwrap().unwrap();let b1=b.claim("b","noop",1000,3).unwrap().unwrap();
    assert_ne!(a1.task.id,b1.task.id);
    assert_eq!(a.heartbeat(&a1.task.id,&a1.lease_token,2000,4).unwrap(),2004);
    assert_eq!(b.recover(1003).unwrap().len(),1);
    assert_eq!(a.get(&a1.task.id).unwrap().state,"running");
}
#[test]
fn retry_budget_and_cancel(){
    let d=tempdir().unwrap();let mut db=Store::open(d.path().join("db")).unwrap();
    let id=db.submit(&spec("a",None,true),0).unwrap().id;
    db.claim("a","noop",1000,1).unwrap();db.claim("a","noop",1000,1001).unwrap();
    db.recover(2001).unwrap();assert_eq!(db.get(&id).unwrap().state,"failed");
    assert_eq!(db.pending_receipts().unwrap().len(),1);
    let id2=db.submit(&spec("b",None,true),2002).unwrap().id;db.cancel_queued(&id2,2003).unwrap();
    assert!(db.claim("a","noop",1000,2004).unwrap().is_none());
}
#[test]
fn racing_claims_one_owner(){
    use std::sync::{Arc,Barrier};
    let d=tempdir().unwrap();let p=d.path().join("db");
    {let mut s=Store::open(&p).unwrap();s.submit(&spec("one",None,true),0).unwrap();}
    let gate=Arc::new(Barrier::new(2));let mut handles=Vec::new();
    for i in 0..2 {
        let path=p.clone();let gate=gate.clone();
        handles.push(std::thread::spawn(move||{let mut s=Store::open(path).unwrap();gate.wait();s.claim(&format!("w{i}"),"noop",1000,1).unwrap().is_some()}));
    }
    assert_eq!(handles.into_iter().map(|h|h.join().unwrap() as usize).sum::<usize>(),1);
}

#[test]
fn unrelated_database_is_rejected(){
    let d=tempdir().unwrap();let p=d.path().join("unrelated.db");
    {let db=rusqlite::Connection::open(&p).unwrap();db.execute_batch("CREATE TABLE existing_project(x); INSERT INTO existing_project VALUES(17);").unwrap();}
    assert!(Store::open(&p).is_err());
    let db=rusqlite::Connection::open(&p).unwrap();
    assert_eq!(db.query_row("SELECT x FROM existing_project",[],|r|r.get::<_,i64>(0)).unwrap(),17);
    assert_eq!(db.query_row("PRAGMA application_id",[],|r|r.get::<_,i64>(0)).unwrap(),0);
}
