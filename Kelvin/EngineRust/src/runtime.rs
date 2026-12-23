//! Stage 03: typed execution, provider routing and durable receipt replay.
//! The native transport owns device authentication. No provider tokens are read or exported.
use crate::{Store,NewTask,Receipt,now_ms};
use anyhow::{anyhow,bail,Result};
use serde::{Deserialize,Serialize};
use serde_json::{json,Value};
use fs2::FileExt;
use std::{fs,io::{Read,Write},path::{Path,PathBuf},process::{Command,Stdio},thread,time::{Duration,Instant}};
#[cfg(unix)] use std::os::unix::{fs::{OpenOptionsExt,PermissionsExt,DirBuilderExt,MetadataExt},process::CommandExt};

#[derive(Debug,Deserialize,Serialize,Clone)]
#[serde(rename_all="camelCase",deny_unknown_fields)]
pub struct RemoteRequest { pub id:String,pub mode:String,pub text:String,pub may_execute:bool }
#[derive(Debug,Serialize,Deserialize,Clone)]
pub struct Execution { pub outcome:String,pub provider:String,pub text:String }
#[derive(Debug,Serialize)]
pub struct RemoteReceipt {pub id:String,pub receipt:String,pub outcome:String,pub provider:String,pub text:String}
fn output(outcome:&str,provider:&str,text:&str)->Execution {
    // Bound UTF-8 regardless of character width. Never attach raw CLI stderr or auth status.
    let mut n=text.len().min(12000); while !text.is_char_boundary(n){n-=1;}
    Execution{outcome:outcome.into(),provider:provider.into(),text:text[..n].into()}
}
fn fail(message:&str)->Execution {output("failed","none",message)}
fn home()->Result<PathBuf>{Ok(PathBuf::from(std::env::var_os("HOME").ok_or_else(||anyhow!("HOME unavailable"))?))}
fn find(name:&str)->Option<PathBuf>{
    let mut dirs=vec![PathBuf::from("/opt/homebrew/bin"),PathBuf::from("/usr/local/bin"),PathBuf::from("/usr/bin"),PathBuf::from("/bin")];
    if let Ok(h)=home(){dirs.push(h.join(".local/bin"));dirs.push(h.join(".local/node/bin"));dirs.push(h.join(".npm-global/bin"));dirs.push(h.join(".cargo/bin"));}
    // The path is fixed to locally installed programs. Remote input never selects an executable.
    dirs.into_iter().map(|d|d.join(name)).find(|p|p.is_file())
}
struct CommandResult { success:bool, stdout:String, status_only_stderr:String }
fn drain<R:Read+Send+'static>(mut r:R,limit:usize)->std::sync::mpsc::Receiver<(Vec<u8>,bool)>{
    let (tx,rx)=std::sync::mpsc::sync_channel(1);
    thread::spawn(move||{
        let mut kept=Vec::new();let mut chunk=[0u8;8192];let mut overflow=false;
        loop{match r.read(&mut chunk){Ok(0)=>break,Ok(n)=>{let remaining=limit.saturating_sub(kept.len());kept.extend_from_slice(&chunk[..remaining.min(n)]);overflow|=n>remaining;},Err(_)=>{overflow=true;break;}}}
        let _=tx.send((kept,overflow));
    });rx
}
fn command(path:&Path,args:&[&str],stdin:Option<&str>,cwd:&Path,timeout:Duration)->Result<CommandResult>{
    let mut c=Command::new(path);c.args(args).current_dir(cwd).env_clear()
        .env("HOME",home()?).env("PATH",format!("/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:{}:{}:{}:{}",home()?.join(".local/bin").display(),home()?.join(".local/node/bin").display(),home()?.join(".npm-global/bin").display(),home()?.join(".cargo/bin").display()))
        .env("LANG","en_US.UTF-8").env("TMPDIR",cwd)
        .stdin(if stdin.is_some(){Stdio::piped()}else{Stdio::null()})
        .stdout(Stdio::piped()).stderr(Stdio::piped());
    #[cfg(unix)] c.process_group(0);
    let mut child=c.spawn()?;
    let stdout=drain(child.stdout.take().ok_or_else(||anyhow!("stdout"))?,2*1024*1024);
    let stderr=drain(child.stderr.take().ok_or_else(||anyhow!("stderr"))?,64*1024);
    if let Some(input)=stdin{
        let mut pipe=child.stdin.take().ok_or_else(||anyhow!("stdin"))?;
        let bytes=input.as_bytes().to_vec();thread::spawn(move||{let _=pipe.write_all(&bytes);});
    }
    let started=Instant::now(); let status=loop{
        if let Some(s)=child.try_wait()?{break s;}
        if started.elapsed()>=timeout{
            #[cfg(unix)] unsafe {libc::kill(-(child.id() as i32),libc::SIGKILL);}
            let _=child.kill();let _=child.wait();
            bail!("command timed out");
        }
        thread::sleep(Duration::from_millis(50));
    };
    // Terminate any surviving descendants in our dedicated group rather than waiting
    // indefinitely on inherited output pipes. Provider credentials never enter these pipes.
    #[cfg(unix)] unsafe {libc::kill(-(child.id() as i32),libc::SIGKILL);}
    let (out,overflow)=stdout.recv_timeout(Duration::from_secs(3)).map_err(|_|anyhow!("output reader"))?;
    let (err,_)=stderr.recv_timeout(Duration::from_secs(3)).map_err(|_|anyhow!("error reader"))?;
    if overflow{bail!("output limit exceeded");}
    Ok(CommandResult{success:status.success(),stdout:String::from_utf8_lossy(&out).into_owned(),status_only_stderr:String::from_utf8_lossy(&err).into_owned()})
}
#[derive(Clone,Copy,Debug,PartialEq,Eq)]
enum Provider {Codex,Claude}
impl Provider {
 fn name(self)->&'static str {match self{Self::Codex=>"codex",Self::Claude=>"claude"}}
 fn ready(self,path:&Path,dir:&Path)->bool{
    let args=match self{Self::Codex=>["login","status"],Self::Claude=>["auth","status"]};
    let Ok(r)=command(path,&args,None,dir,Duration::from_secs(15)) else{return false};
    if !r.success{return false;}
    match self{
      Self::Codex=>{let s=format!("{} {}",r.stdout,r.status_only_stderr).to_lowercase();s.contains("chatgpt")&&!s.contains("api key")},
      Self::Claude=>serde_json::from_str::<Value>(&r.stdout).ok().is_some_and(|v|v["authMethod"]=="claude.ai"&&v["loggedIn"]==true)
    }
 }
}
pub fn parse_codex(raw:&str)->Result<String>{
 let mut answer=None;let mut completed=false;
 for line in raw.lines().filter(|s|!s.trim().is_empty()){
  let v:Value=serde_json::from_str(line)?;
  match v["type"].as_str(){
   Some("turn.completed")=>completed=true,
   Some("turn.failed"|"error")=>bail!("provider failed"),
   Some("item.started"|"item.updated"|"item.completed")=>{
    match v["item"]["type"].as_str(){
     Some("agent_message") if v["type"]=="item.completed"=>answer=v["item"]["text"].as_str().map(str::to_owned),
     Some("agent_message"|"reasoning")=>{},
     _=>bail!("unexpected tool or item"),
    }
   },
   Some("thread.started"|"turn.started")=>{},
   _=>bail!("unexpected provider event"),
  }
 }
 if !completed{bail!("missing terminal turn");}
 answer.filter(|s|!s.trim().is_empty()).ok_or_else(||anyhow!("empty answer"))
}
pub fn parse_claude(raw:&str)->Result<String>{
 let v:Value=serde_json::from_str(raw)?;
 if v["is_error"]!=false||v["type"]!="result"||v["subtype"]!="success"{bail!("provider failed");}
 v["result"].as_str().filter(|s|!s.trim().is_empty()).map(str::to_owned).ok_or_else(||anyhow!("empty answer"))
}
fn model_slot(subagent:bool)->Result<fs::File>{
 let root=home()?.join("Library/Application Support/Kelvin/Engine/model-slots");
 let mut builder=fs::DirBuilder::new();builder.recursive(true);
 #[cfg(unix)] builder.mode(0o700);
 builder.create(&root)?;
 let m=fs::symlink_metadata(&root)?;
 if !m.is_dir()||m.file_type().is_symlink(){bail!("private model slots required")}
 #[cfg(unix)] if m.uid()!=unsafe{libc::geteuid()}||m.permissions().mode()&0o077!=0{bail!("private model slots required")}
 let kind=if subagent{"subagent"}else{"main"};
 let until=Instant::now()+Duration::from_secs(35);
 loop{
  for slot in 0..2{
   let mut o=fs::OpenOptions::new();o.read(true).write(true).create(true);
   #[cfg(unix)] o.mode(0o600).custom_flags(libc::O_NOFOLLOW);
   let f=o.open(root.join(format!("{kind}-{slot}.lock")))?;
   let m=f.metadata()?;if !m.is_file(){bail!("invalid model slot")}
   #[cfg(unix)] if m.uid()!=unsafe{libc::geteuid()}||m.permissions().mode()&0o077!=0{bail!("invalid model slot")}
   if f.try_lock_exclusive().is_ok(){return Ok(f)}
  }
  if Instant::now()>=until{bail!("model concurrency quota busy")}
  thread::sleep(Duration::from_millis(150))
 }
}
fn answer(text:&str,dir:&Path,route:Option<(&str,&str)>)->Execution{
 // Only preflight failures cause fallback. Once inference starts, a lost/error response
 // may have consumed quota; do not silently issue the same prompt to another model.
 let role_text=route.and_then(|(agent,_)|crate::parity::role(agent).ok()).unwrap_or("");
 let prefix=if role_text.is_empty(){String::new()}else{format!("{role_text}\n")};
 let prompt=format!("{prefix}Return an answer or a plan only. No commands, tools, file access, account access, publication, purchases, or external actions. Never claim that an action was executed.\n\nUser request:\n{text}");
 for provider in [Provider::Codex,Provider::Claude]{
  if let Some((_,preference))=route {if preference!="auto"&&preference!=provider.name(){continue;}}
  let Some(path)=find(provider.name()) else{continue;};
  if !provider.ready(&path,dir){continue;}
  let config=r#"{"mcpServers":{}}"#;
  let args:Vec<&str>=match provider{
   Provider::Codex=>vec!["-a","never","-c","features.shell_tool=false","-c","features.view_image=false","-c","web_search=\"disabled\"","-c","mcp_servers={}","exec","--ignore-user-config","--ephemeral","--skip-git-repo-check","--sandbox","read-only","--json","-"],
   Provider::Claude=>vec!["--restricted","--tools","","--disallowedTools","mcp__*","--strict-mcp-config","--mcp-config",config,"--disable-slash-commands","--no-chrome","--no-session-persistence","--permission-prompts","none","--max-turns","1","--output-format","json","-p"],
  };
  let run=command(&path,&args,Some(&prompt),dir,Duration::from_secs(240));
  let response=match run{
   Ok(r) if r.success=>match provider{Provider::Codex=>parse_codex(&r.stdout),Provider::Claude=>parse_claude(&r.stdout)},
   _=>Err(anyhow!("provider execution failed or interrupted")),
  };
  return match response{Ok(text)=>output("completed",provider.name(),&text),Err(_)=>output("failed",provider.name(),"Provider call did not produce a verified answer. Check CLI login, quota, supported version and connectivity; no automatic retry.")};
 }
 fail("No eligible subscription CLI is signed in. Install Codex CLI or use the existing Claude Code login; check subscription availability.")
}
pub fn tools()->&'static [&'static str]{&["system.health","git.version","github.version","cloudflare.version","xcode.version","simulator.list","mac.permissions","browser.apps","provider.status"]}
fn native_helper()->Option<PathBuf>{std::env::current_exe().ok()?.parent().map(|p|p.join("kelvin-mac-tools")).filter(|p|p.is_file())}
fn tool(name:&str,dir:&Path)->Execution{
 let cmd:Option<(PathBuf,Vec<&str>)>=match name {
  "system.health"=>return output("completed","local",&json!({"os":std::env::consts::OS,"architecture":std::env::consts::ARCH,"engine":env!("CARGO_PKG_VERSION")}).to_string()),
  "provider.status"=>{
   let states:Vec<_>=[Provider::Codex,Provider::Claude].into_iter().map(|p|{let path=find(p.name());json!({"provider":p.name(),"installed":path.is_some(),"subscription_login_present":path.as_ref().is_some_and(|path|p.ready(path,dir)),"inference_verified":false})}).collect();
   return output("completed","local",&json!(states).to_string());
  },
  "git.version"=>find("git").map(|p|(p,vec!["--version"])),
  "github.version"=>find("gh").map(|p|(p,vec!["--version"])),
  "cloudflare.version"=>find("wrangler").map(|p|(p,vec!["--version"])),
  "xcode.version"=>find("xcodebuild").map(|p|(p,vec!["-version"])),
  "simulator.list"=>find("xcrun").map(|p|(p,vec!["simctl","list","devices","booted","--json"])),
  "mac.permissions"=>native_helper().map(|p|(p,vec!["permissions"])),
  "browser.apps"=>native_helper().map(|p|(p,vec!["browsers"])),
  _=>return fail("Unknown tool; not executed."),
 };
 let Some((path,args))=cmd else{return fail("Required local tool is unavailable.");};
 match command(&path,&args,None,dir,Duration::from_secs(30)){
  Ok(r) if r.success&&!r.stdout.trim().is_empty()=>output("completed","local",&r.stdout),
  _=>fail("Local tool failed or did not provide evidence."),
 }
}
fn parity_tool(text:&str,parent:&Path,run_dir:&Path)->Execution {
 use crate::parity;
 let result:Result<Value>=(||{
  match text{
    "agents.list"=>Ok(parity::agent_catalog()),
    "skills.list"=>Ok(parity::skill_catalog()),
    "projects.list"=>parity::catalog(parent),
    "mac.frontmost"=>{
      let p=native_helper().ok_or_else(||anyhow!("helper unavailable"))?;
      let r=command(&p,&["frontmost"],None,run_dir,Duration::from_secs(10))?;
      if !r.success{bail!("native tool failed")}
      let v:Value=serde_json::from_str(&r.stdout)?;
      let bundle=v["bundleID"].as_str().filter(|x|x.len()<=200).ok_or_else(||anyhow!("bundle not available"))?;
      Ok(json!({"bundleID":bundle}))
    },
    _=>{
      let r=parity::is_project(text).ok_or_else(||anyhow!("invalid project tool"))?;
      parity::with_project(parent,&r.project,|cwd|{
        let p=find("git").ok_or_else(||anyhow!("git unavailable"))?;
        let mut args=vec!["--no-pager","--no-optional-locks","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null"];
        match r.operation.as_str(){
          "project.status"=>args.extend(["diff","--cached","--name-status","-z","--no-ext-diff","--no-textconv","--ignore-submodules=all","HEAD","--"]),
          "project.diff"=>args.extend(["diff","--cached","--numstat","-z","--no-ext-diff","--no-textconv","--ignore-submodules=all","HEAD","--"]),
          "project.files"=>args.extend(["ls-files","-z","--"]),
          _=>bail!("unsupported project action")
        }
        let out=command(&p,&args,None,cwd,Duration::from_secs(30))?;
        if !out.success{bail!("git observation failed")}
        let count=out.stdout.split('\0').filter(|x|!x.is_empty()).count();
        // Raw paths, file contents and git config are never returned.
        Ok(json!({"project":r.project,"operation":r.operation,"record_count":count,
          "detail":if r.operation=="project.files"{"tracked entries"}else{"staged changes only; raw NUL-delimited metadata records, renames may contribute extra records"},
          "raw_paths_disclosed":false}))
      })
    }
  }
 })();
 match result{Ok(v)=>output("completed","local",&v.to_string()),Err(_)=>fail("Typed local operation denied, not enrolled, or unavailable. No raw local error exported.")}
}
fn return_receipt(id:&str,r:Receipt)->Result<RemoteReceipt>{
 let e:Execution=serde_json::from_value(r.result)?;
 Ok(RemoteReceipt{id:id.into(),receipt:r.receipt_id,outcome:e.outcome,provider:e.provider,text:e.text})
}
pub fn run_remote(store:&mut Store,db:&Path,request:RemoteRequest)->Result<RemoteReceipt>{
 run_common(store,db,request,None,false)
}
pub fn run_routed_remote(store:&mut Store,db:&Path,r:crate::parity::RoutedRequest)->Result<RemoteReceipt>{
 crate::parity::validate(&r,tools())?;
 let request=RemoteRequest{id:r.id,mode:r.mode,text:r.text,may_execute:r.may_execute};
 run_common(store,db,request,Some((r.agent.as_str(),r.provider_preference.as_str())),false)
}
pub fn run_operator_remote(store:&mut Store,db:&Path,r:crate::parity::RoutedRequest)->Result<RemoteReceipt>{
 if r.protocol_version!=2||r.mode!="tool"||r.provider_preference!="auto"||!crate::parity::AGENTS.contains(&r.agent.as_str()){bail!("invalid operator route")}
 let v:Value=serde_json::from_str(&r.text)?;
 let obj=v.as_object().ok_or_else(||anyhow!("invalid operator request"))?;
 match v["operation"].as_str(){
  Some("operator.catalog") if obj.len()==1=>{},
  Some("operator.status") if obj.len()==2&&v["id"].as_str().and_then(|id|uuid::Uuid::parse_str(id).ok()).is_some()=>{},
  Some("operator.request") if obj.len()==2&&v["plan"].is_object()=>{},
  _=>bail!("invalid operator request")
 }
 let request=RemoteRequest{id:r.id,mode:r.mode,text:r.text,may_execute:r.may_execute};
 run_common(store,db,request,Some((r.agent.as_str(),r.provider_preference.as_str())),true)
}
fn operator_request(text:&str,id:&str,agent:&str,parent:&Path,run_dir:&Path)->Execution{
 let attempt:Result<Value>=(||{
  let mut v:Value=serde_json::from_str(text)?;
  if v["operation"]=="operator.request"{v["id"]=json!(id);v["agent"]=json!(agent);}
  let engine_parent=std::env::current_exe()?.parent().ok_or_else(||anyhow!("engine location"))?.to_path_buf();
  let bundled=engine_parent.join("python/bin/python3");
  let python=if bundled.is_file(){bundled}else{find("python3").ok_or_else(||anyhow!("python3 missing"))?};
  let script=std::env::current_exe()?.parent().ok_or_else(||anyhow!("engine location"))?.join("operator/kelvin_operator.py");
  if !script.is_file(){bail!("operator adapter missing")}
  let root=parent.join("operator");
  let r=command(&python,&["-B","-E","-s",script.to_str().ok_or_else(||anyhow!("path"))?,"--root",root.to_str().ok_or_else(||anyhow!("path"))?,"remote"],Some(&v.to_string()),run_dir,Duration::from_secs(20))?;
  if !r.success{bail!("operator request denied")}
  Ok(serde_json::from_str(&r.stdout)?)
 })();
 match attempt{Ok(v)=>output("completed","local",&v.to_string()),Err(_)=>fail("Operator request unavailable or denied. No external operation was executed.")}
}
fn run_common(store:&mut Store,db:&Path,request:RemoteRequest,route:Option<(&str,&str)>,operator:bool)->Result<RemoteReceipt>{
 let id=uuid::Uuid::parse_str(&request.id)?.to_string();
 if !matches!(request.mode.as_str(),"answer"|"tool")||request.text.trim().is_empty()||request.text.len()>12000 {bail!("invalid request");}
 if route.is_none()&&request.mode=="tool"&&!tools().contains(&request.text.as_str()){bail!("unknown tool");}
 let parent=db.parent().ok_or_else(||anyhow!("private db directory required"))?;
 // The lock spans external execution and receipt commit; a second process can only
 // obtain the same receipt, never duplicate the call. OS releases lock on process exit.
 let mut options=fs::OpenOptions::new();options.read(true).write(true).create(true);
 #[cfg(unix)] options.mode(0o600).custom_flags(libc::O_NOFOLLOW);
 let lock=options.open(parent.join(format!("remote-{id}.lock")))?;
 lock.try_lock_exclusive().map_err(|_|anyhow!("job already executing"))?;
 let payload=if let Some((agent,provider))=route{let mut v=json!({"mode":request.mode,"text":request.text,"protocolVersion":2,"agent":agent,"providerPreference":provider});if operator{v["operatorVersion"]=json!(1);}v}
 else{json!({"mode":request.mode,"text":request.text})};
 let spec=NewTask{idempotency_key:format!("remote:{id}"),agent:route.map(|x|x.0).unwrap_or("kelvin").into(),kind:"remote".into(),resource:None,payload,retry_safe:false,max_attempts:1};
 let task=store.submit(&spec,now_ms())?;
 if let Some(saved)=store.saved_receipt(&task.id)?{return return_receipt(&id,saved);}
 if !request.may_execute||task.state!="queued"{return return_receipt(&id,store.interrupt_remote(&task.id,now_ms())?);}
 let claim=store.claim_exact(&task.id,"native-transport",now_ms())?.ok_or_else(||anyhow!("claim unavailable"))?;
 let dir=tempfile::Builder::new().prefix("kelvin-run-").tempdir_in(parent)?;
 #[cfg(unix)] fs::set_permissions(dir.path(),fs::Permissions::from_mode(0o700))?;
 let result=if operator{operator_request(&request.text,&id,route.map(|x|x.0).unwrap_or("kelvin"),parent,dir.path())}
 else if request.mode=="answer"{
    let subagent=parent.file_name().is_some_and(|n|n=="subagents");
    match model_slot(subagent){Ok(_slot)=>answer(&request.text,dir.path(),route),Err(_)=>fail("Kelvin model slots busy or unavailable. No provider call was made.")}
 }
 else if route.is_some()&&!tools().contains(&request.text.as_str()){parity_tool(&request.text,parent,dir.path())}
 else{tool(&request.text,dir.path())};
 // If local clock jumped or the machine slept, record interruption rather than retry.
 let receipt=match store.finish(&task.id,&claim.lease_token,if result.outcome=="completed"{"completed"}else{"failed"},&serde_json::to_value(&result)?,now_ms()){
  Ok(r)=>r,Err(_)=>store.interrupt_remote(&task.id,now_ms())?
 };
 return_receipt(&id,receipt)
}

/// Explicit local operator workflow. No task text is interpreted as executable or shell.
pub fn local_workflow(workspace:&Path,operation:&str,scheme:Option<&str>,allow_build:bool)->Result<Execution>{
 let dir=fs::canonicalize(workspace)?;
 let h=home()?;
 if !dir.is_dir()||dir==h||dir==Path::new("/")||dir.components().any(|c|c.as_os_str()==".openclaw"){bail!("select an explicit project directory");}
 let (program,args,timeout)=match operation {
  "git-status"=>("git",vec!["--no-optional-locks","status","--short"],30),
  "git-diff"=>("git",vec!["--no-pager","diff","--stat","--no-ext-diff"],30),
  "github-repo"=>("gh",vec!["repo","view","--json","nameWithOwner,isPrivate,defaultBranchRef"],35),
  "cloudflare-status"=>("wrangler",vec!["whoami"],35),
  "xcode-list"=>("xcodebuild",vec!["-list","-json"],90),
  "xcode-build"=>{
   if !allow_build{bail!("explicit --allow-build required; project scripts may run");}
   let name=scheme.filter(|s|!s.is_empty()&&s.len()<=80&&s.bytes().all(|b|b.is_ascii_alphanumeric()||b" ._-".contains(&b))).ok_or_else(||anyhow!("invalid scheme"))?;
   ("xcodebuild",vec!["-scheme",name,"-configuration","Debug","-destination","generic/platform=iOS Simulator","CODE_SIGNING_ALLOWED=NO","build"],300)
  },
  "simulator-list"=>("xcrun",vec!["simctl","list","devices","booted","--json"],30),
  _=>bail!("unknown local workflow")
 };
 let path=find(program).ok_or_else(||anyhow!("required local executable missing"))?;
 let r=command(&path,&args,None,&dir,Duration::from_secs(timeout))?;
 // Only a local CLI caller receives the result; not passed into the cloud queue.
 Ok(if r.success{output("completed","local",if r.stdout.trim().is_empty(){"Succeeded; no stdout."}else{&r.stdout})}else{fail("Local workflow did not succeed.")})
}
