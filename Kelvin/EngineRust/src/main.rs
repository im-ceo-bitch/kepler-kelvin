use anyhow::{bail, Context, Result};
use clap::{Parser, Subcommand};
use kelvin_engine::{now_ms, NewTask, Store};
use serde::Serialize;
use serde_json::{json,Value};
use std::{fs, io::{self,Read}, path::{Path,PathBuf}};
#[cfg(unix)]
use std::os::unix::fs::{OpenOptionsExt,PermissionsExt};

#[derive(Parser)]
#[command(version, about="Kelvin Engine review candidate: durable task execution")]
struct Cli {
    /// Private local SQLite DB. Never point at OpenClaw databases.
    #[arg(long, global=true)] db: PathBuf,
    #[command(subcommand)] command: Command,
}
#[derive(Subcommand)]
enum Command {
    Init,
    Status,
    Submit {
        /// JSON file containing NewTask. No provider credentials.
        #[arg(long)] spec: PathBuf,
    },
    Get { id:String },
    List { #[arg(long,default_value_t=50)] limit:u32 },
    /// Execute one synthetic no-op task only; cannot operate a browser or shell.
    WorkerOnce { #[arg(long,default_value="staging-noop")] worker:String },
    /// Native transport passes only a typed task on stdin, never an auth token.
    RemoteTask,
    Capabilities,
    AckDelivered { receipt_id:String },
    /// Local operator only; never reachable through the remote transport.
    LocalWorkflow { #[arg(long)] workspace:PathBuf, #[arg(long)] operation:String, #[arg(long)] scheme:Option<String>, #[arg(long)] allow_build:bool },
    /// Add an allowlisted local diagnostic schedule (dedicated private review database).
    ScheduleAdd { id:String, tool:String, #[arg(long)] interval_ms:i64, #[arg(long)] first_ms:Option<i64> },
    ScheduleEnable { id:String },
    ScheduleDisable { id:String },
    ScheduleList,
    ScheduleTick,
    /// Continuous local diagnostic scheduling; stop before editing schedules.
    ScheduleServe,
    /// Local operator only. Enroll an explicitly selected Git checkout in this device scope.
    ProjectRegister { id:String, #[arg(long)] path:PathBuf },
    ProjectList,
    ProjectRemove { id:String },
    Recover,
    PendingReceipts,
    Ack { receipt_id:String, digest:String },
    CancelQueued { id:String },
    Reconcile { id:String, outcome:String, #[arg(long)] evidence_file:PathBuf },
}
fn print<T:Serialize>(x:&T)->Result<()>{println!("{}",serde_json::to_string_pretty(x)?);Ok(())}
fn read_limited(path:&Path,max:u64)->Result<String>{
    let meta=fs::metadata(path)?;
    if !meta.is_file()||meta.len()>max{bail!("input must be a regular file within size limit");}
    Ok(fs::read_to_string(path)?)
}
fn check_private_db(path:&Path)->Result<()>{
    #[cfg(unix)]
    {
        let parent=path.parent().filter(|x|!x.as_os_str().is_empty()).unwrap_or(Path::new("."));
        let canonical_parent=fs::canonicalize(parent).context("create a private staging directory first")?;
        if canonical_parent.components().any(|c|c.as_os_str()==".openclaw"){bail!("refusing to open OpenClaw storage");}
        let pm=fs::symlink_metadata(parent).context("create a private staging directory first")?;
        if !pm.is_dir()||pm.permissions().mode()&0o077!=0{bail!("database directory must be private (chmod 700)");}
        match fs::symlink_metadata(path){
            Ok(m)=>{if !m.is_file()||m.permissions().mode()&0o077!=0{bail!("database must be a private regular file (0600)");}}
            Err(e) if e.kind()==std::io::ErrorKind::NotFound=>{
                match fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(path){
                    Ok(_)=>{},
                    Err(e) if e.kind()==std::io::ErrorKind::AlreadyExists=>{return check_private_db(path);},
                    Err(e)=>return Err(e.into()),
                }
            },
            Err(e)=>return Err(e.into()),
        }
        // This tool is intended for a newly created private staging directory; it never opens OpenClaw storage.
        let canonical=fs::canonicalize(path)?;
        if canonical.components().any(|c|c.as_os_str()==".openclaw"){bail!("refusing to open OpenClaw storage");}
    }
    Ok(())
}
fn local_schedule_root(path:&Path)->Result<&Path>{
    if path.file_name().and_then(|x|x.to_str())!=Some("schedule-engine.sqlite"){
        bail!("scheduler requires a dedicated private schedule-engine.sqlite database");
    }
    Ok(path.parent().filter(|p|!p.as_os_str().is_empty()).unwrap_or(Path::new(".")))
}
fn schedule_once(s:&mut kelvin_engine::scheduler::Scheduler,store:&mut Store,db:&Path)
 ->Result<Option<kelvin_engine::scheduler::Completion>>{
    s.tick(now_ms(),|o|{
        let receipt=kelvin_engine::runtime::run_remote(store,db,kelvin_engine::runtime::RemoteRequest{
            id:o.id.clone(),mode:"tool".into(),text:o.tool.clone(),may_execute:true
        })?;
        Ok(kelvin_engine::scheduler::Completion{receipt_id:receipt.receipt,outcome:receipt.outcome})
    })
}
fn main()->Result<()>{
    let cli=Cli::parse();
    // Reject the obvious legacy namespace BEFORE creating files.
    if cli.db.components().any(|c|c.as_os_str()==".openclaw"){bail!("refusing to open OpenClaw storage");}
    if matches!(&cli.command,Command::ScheduleAdd{..}|Command::ScheduleEnable{..}|Command::ScheduleDisable{..}|Command::ScheduleList|Command::ScheduleTick|Command::ScheduleServe){
        let root=local_schedule_root(&cli.db)?;
        if root.join("scheduler.sqlite").exists() &&
           fs::metadata(&cli.db).map(|m|m.len()==0).unwrap_or(true) {
            bail!("scheduler state exists but its execution database is missing or empty; recover original state");
        }
    }
    check_private_db(&cli.db)?;
    let mut store=Store::open(&cli.db)?;
    match cli.command {
        Command::Init=>print(&json!({"engine":"kelvin-engine","version":env!("CARGO_PKG_VERSION"),"mode":"isolated-staging","schema":1,"counts":store.counts()?}))?,
        Command::Status=>print(&json!({"mode":"isolated-staging","counts":store.counts()?,"pending_receipts":store.pending_receipts()?.len()}))?,
        Command::Submit{spec}=>{let t:NewTask=serde_json::from_str(&read_limited(&spec,300000)?)?;print(&store.submit(&t,now_ms())?)?;}
        Command::Get{id}=>print(&store.get(&id)?)?,
        Command::List{limit}=>print(&store.list(limit)?)?,
        Command::WorkerOnce{worker}=>{
            let Some(c)=store.claim(&worker,"noop",30_000,now_ms())? else {print(&json!({"status":"idle"}))?;return Ok(())};
            let result:Value=json!({"executor":"noop","side_effects":false,"payload":c.task.payload});
            print(&store.finish(&c.task.id,&c.lease_token,"completed",&result,now_ms())?)?;
        },
        Command::RemoteTask=>{
            let mut input=Vec::new();io::stdin().take(32769).read_to_end(&mut input)?;
            if input.len()>32768{bail!("remote input too large");}
            let mut request:Value=serde_json::from_slice(&input)?;
            if request.get("protocolVersion").is_some(){
                let operator=request.as_object_mut().and_then(|v|v.remove("operatorVersion"));
                let request:kelvin_engine::parity::RoutedRequest=serde_json::from_value(request)?;
                if operator==Some(json!(1)){print(&kelvin_engine::runtime::run_operator_remote(&mut store,&cli.db,request)?)?;}
                else if operator.is_none(){print(&kelvin_engine::runtime::run_routed_remote(&mut store,&cli.db,request)?)?;}
                else{bail!("unsupported operator extension");}
            }else{
                let request:kelvin_engine::runtime::RemoteRequest=serde_json::from_value(request)?;
                print(&kelvin_engine::runtime::run_remote(&mut store,&cli.db,request)?)?;
            }
        },
        Command::LocalWorkflow{workspace,operation,scheme,allow_build}=>print(&kelvin_engine::runtime::local_workflow(&workspace,&operation,scheme.as_deref(),allow_build)?)?,
        Command::AckDelivered{receipt_id}=>{store.acknowledge_delivered(&receipt_id,now_ms())?;print(&json!({"ok":true}))?;},
        Command::Capabilities=>print(&json!({"engine":env!("CARGO_PKG_VERSION"),"tools":kelvin_engine::runtime::tools(),"providers":["codex","claude"],"parallel_slots":2,"subagent_slots":2,"operator_extension":1,"protocol":2,"agents":kelvin_engine::parity::AGENTS,"openclaw_required":false}))?,
        Command::ScheduleAdd{id,tool,interval_ms,first_ms}=>{
            let mut s=kelvin_engine::scheduler::Scheduler::open(local_schedule_root(&cli.db)?)?;
            s.add(&id,&tool,interval_ms,first_ms.unwrap_or_else(now_ms))?;print(&s.status()?)?;
        }
        Command::ScheduleEnable{id}=>{
            let mut s=kelvin_engine::scheduler::Scheduler::open(local_schedule_root(&cli.db)?)?;
            s.set_enabled(&id,true)?;print(&s.status()?)?;
        }
        Command::ScheduleDisable{id}=>{
            let mut s=kelvin_engine::scheduler::Scheduler::open(local_schedule_root(&cli.db)?)?;
            s.set_enabled(&id,false)?;print(&s.status()?)?;
        }
        Command::ScheduleList=>print(&kelvin_engine::scheduler::Scheduler::open(local_schedule_root(&cli.db)?)?.status()?)?,
        Command::ScheduleTick=>{
            let mut s=kelvin_engine::scheduler::Scheduler::open(local_schedule_root(&cli.db)?)?;
            print(&schedule_once(&mut s,&mut store,&cli.db)?)?;
        }
        Command::ScheduleServe=>{
            let mut s=kelvin_engine::scheduler::Scheduler::open(local_schedule_root(&cli.db)?)?;
            loop {
                let delay=match schedule_once(&mut s,&mut store,&cli.db){
                    Ok(Some(c))=>{print(&c)?;1000},Ok(None)=>5000,
                    Err(_)=>{eprintln!("Scheduler observation failed; occurrence retained for review/retry.");15000}
                };
                std::thread::sleep(std::time::Duration::from_millis(delay));
            }
        }
        Command::ProjectRegister{id,path}=>{
            let root=cli.db.parent().filter(|p|!p.as_os_str().is_empty()).unwrap_or(Path::new("."));
            kelvin_engine::parity::register(root,&id,&path)?;print(&kelvin_engine::parity::catalog(root)?)?;
        }
        Command::ProjectList=>{
            let root=cli.db.parent().filter(|p|!p.as_os_str().is_empty()).unwrap_or(Path::new("."));
            print(&kelvin_engine::parity::catalog(root)?)?;
        }
        Command::ProjectRemove{id}=>{
            let root=cli.db.parent().filter(|p|!p.as_os_str().is_empty()).unwrap_or(Path::new("."));
            kelvin_engine::parity::remove(root,&id)?;print(&kelvin_engine::parity::catalog(root)?)?;
        }
        Command::Recover=>print(&store.recover(now_ms())?)?,
        Command::PendingReceipts=>print(&store.pending_receipts()?)?,
        Command::Ack{receipt_id,digest}=>print(&store.acknowledge(&receipt_id,&digest,now_ms())?)?,
        Command::CancelQueued{id}=>print(&store.cancel_queued(&id,now_ms())?)?,
        Command::Reconcile{id,outcome,evidence_file}=>print(&store.reconcile(&id,&outcome,&read_limited(&evidence_file,16384)?,now_ms())?)?,
    }
    Ok(())
}
