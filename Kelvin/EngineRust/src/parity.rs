//! Protocol 2 agent roles and explicitly enrolled project scopes.
//! Only read-only typed remote tools. No Vault, auth, browser-session or token import.
use anyhow::{anyhow,bail,Result};
use fs2::FileExt;
use serde::{Deserialize,Serialize};
use serde_json::{json,Value};
use std::{collections::BTreeMap,fs::{self,File,OpenOptions},io::{Read,Write},path::{Path,PathBuf}};
#[cfg(unix)] use std::os::unix::fs::{MetadataExt,OpenOptionsExt,PermissionsExt};

pub const AGENTS:&[&str]=&["kelvin","kelvin-engineer","sales-agency","sales-freelance","sales-linkedin"];
pub const PREFERENCES:&[&str]=&["auto","codex","claude"];
pub const SIMPLE_TOOLS:&[&str]=&["agents.list","skills.list","projects.list","mac.frontmost"];
pub const PROJECT_TOOLS:&[&str]=&["project.status","project.diff","project.files"];
pub const MAX_SCOPES:usize=32;

#[derive(Debug,Clone,Deserialize,Serialize)]
#[serde(rename_all="camelCase",deny_unknown_fields)]
pub struct RoutedRequest{
    pub id:String,pub mode:String,pub text:String,pub may_execute:bool,
    pub protocol_version:u8,pub agent:String,pub provider_preference:String,
}
#[derive(Debug,Clone,Deserialize,Serialize,PartialEq,Eq)]
#[serde(deny_unknown_fields)]
pub struct ProjectRequest {pub operation:String,pub project:String}
fn valid_id(s:&str)->bool {
    let b=s.as_bytes();
    !b.is_empty()&&b.len()<=40&&b[0].is_ascii_alphanumeric()&&b.iter().all(|b|b.is_ascii_alphanumeric()||b"-_".contains(b))
}
pub fn role(agent:&str)->Result<&'static str>{
    Ok(match agent {
        "kelvin"=>"General private assistant. Organize requests, explain constraints, and identify next actions.",
        "kelvin-engineer"=>"Engineering planning and review. Prefer reproducible tests, minimal changes, explicit verification and rollback.",
        "sales-agency"=>"Agency sales planning and drafting. Separate facts from assumptions; do not contact anyone.",
        "sales-freelance"=>"Freelance project proposal planning and drafting. Do not send proposals or make commitments.",
        "sales-linkedin"=>"Professional outreach planning; draft only. No account access or external messaging.",
        _=>bail!("unknown agent")
    })
}
pub fn is_project(s:&str)->Option<ProjectRequest>{
    let p:ProjectRequest=serde_json::from_str(s).ok()?;
    (PROJECT_TOOLS.contains(&p.operation.as_str())&&valid_id(&p.project)).then_some(p)
}
pub fn validate(r:&RoutedRequest,legacy:&[&str])->Result<()>{
    if r.protocol_version!=2||!AGENTS.contains(&r.agent.as_str())||!PREFERENCES.contains(&r.provider_preference.as_str())||
       r.text.trim().is_empty()||r.text.len()>12000||!matches!(r.mode.as_str(),"answer"|"tool"){bail!("invalid routed request");}
    if r.mode=="answer"{return Ok(())}
    if r.provider_preference!="auto"{bail!("local tool cannot select a model")}
    let core=matches!(r.agent.as_str(),"kelvin"|"kelvin-engineer");
    if legacy.contains(&r.text.as_str()){
        if !core{bail!("tool denied for role")}return Ok(())
    }
    match r.text.as_str(){
        "agents.list"|"skills.list"=>Ok(()),
        "projects.list" if r.agent=="kelvin-engineer"=>Ok(()),
        "mac.frontmost" if core=>Ok(()),
        _ if r.agent=="kelvin-engineer"&&is_project(&r.text).is_some()=>Ok(()),
        _=>bail!("unknown or role-denied typed tool")
    }
}
pub fn agent_catalog()->Value {
    json!({"agents":AGENTS.iter().map(|id|json!({"id":id,"role":role(id).unwrap_or(""),"answer_mode":true,
      "mutation_enabled":false})).collect::<Vec<_>>(),"provider_preferences":PREFERENCES,"gemini":"not configured"})
}
pub fn skill_catalog()->Value {
    json!({"skills":[
      {"id":"mac-health-report","state":"typed_diagnostic","tool":"system.health"},
      {"id":"kelvin-eng","state":"role_scoped_diagnostics_and_reviewed_operator_workflows","agent":"kelvin-engineer"},
      {"id":"mac-computer-control","state":"reviewed_mac_and_browser_operator","tool":"mac.frontmost"},
      {"id":"build-and-launch-ios","state":"reviewed_xcode_build_test_simulator_install_launch","tool":"xcode.version"},
      {"id":"sales-bridge","state":"draft_roles_and_reviewed_mcp_script_telegram_adapters","agent":"sales-agency"}
    ],"complete_parity":false})
}
#[derive(Debug,Serialize,Deserialize,Default)]
#[serde(deny_unknown_fields)]
struct Registry{version:u8,projects:BTreeMap<String,PathBuf>}
fn checked_root(root:&Path)->Result<()>{
    let m=fs::symlink_metadata(root)?;
    if !m.is_dir()||m.file_type().is_symlink()||root.canonicalize()?.components().any(|c|c.as_os_str()==".openclaw"){bail!("invalid private registry root");}
    #[cfg(unix)] if m.permissions().mode()&0o077!=0||m.uid()!=unsafe{libc::geteuid()}{bail!("registry root must be private and owned by current user")}
    Ok(())
}
fn checked_project(path:&Path)->Result<PathBuf>{
    let p=path.canonicalize()?;
    let home=PathBuf::from(std::env::var_os("HOME").ok_or_else(||anyhow!("HOME missing"))?).canonicalize()?;
    if p==home||!p.starts_with(&home)||p.starts_with(home.join("Library"))||p.components().any(|c|c.as_os_str()==".openclaw")||
       !p.is_dir()||!p.join(".git").exists(){bail!("choose an explicit Git checkout inside your home directory, outside Library and legacy storage")}
    let m=fs::metadata(&p)?;
    #[cfg(unix)] if m.uid()!=unsafe{libc::geteuid()}||m.permissions().mode()&0o022!=0{bail!("project must be owned by current user and not group/world writable")}
    Ok(p)
}
fn load(root:&Path)->Result<Registry>{
    checked_root(root)?;
    let path=root.join("project-scopes-v2.json");
    let mut opts=OpenOptions::new();opts.read(true);
    #[cfg(unix)] opts.custom_flags(libc::O_NOFOLLOW);
    let mut f=match opts.open(path){Ok(f)=>f,Err(e) if e.kind()==std::io::ErrorKind::NotFound=>return Ok(Registry{version:1,projects:BTreeMap::new()}),Err(e)=>return Err(e.into())};
    let m=f.metadata()?;
    if !m.is_file()||m.len()>64*1024{bail!("invalid registry")}
    #[cfg(unix)] if m.permissions().mode()&0o077!=0||m.uid()!=unsafe{libc::geteuid()}{bail!("registry must be private")}
    let mut bytes=Vec::new();Read::by_ref(&mut f).take(64*1024+1).read_to_end(&mut bytes)?;
    if bytes.len()>64*1024{bail!("registry exceeds limit")}
    let r:Registry=serde_json::from_slice(&bytes)?;
    if r.version!=1||r.projects.len()>MAX_SCOPES||r.projects.keys().any(|x|!valid_id(x)){bail!("invalid registry")}
    Ok(r)
}
fn lock(root:&Path)->Result<File>{
    checked_root(root)?;
    let mut o=OpenOptions::new();o.create(true).read(true).write(true);
    #[cfg(unix)] o.mode(0o600).custom_flags(libc::O_NOFOLLOW);
    let f=o.open(root.join("project-scopes.lock"))?;
    let m=f.metadata()?;
    if !m.is_file(){bail!("invalid registry lock")}
    #[cfg(unix)] if m.permissions().mode()&0o077!=0||m.uid()!=unsafe{libc::geteuid()}{bail!("invalid registry lock")}
    FileExt::try_lock_exclusive(&f)?;
    Ok(f)
}
fn save(root:&Path,r:&Registry)->Result<()>{
    let mut f=tempfile::NamedTempFile::new_in(root)?;
    #[cfg(unix)] f.as_file().set_permissions(fs::Permissions::from_mode(0o600))?;
    serde_json::to_writer(f.as_file_mut(),r)?;f.as_file_mut().flush()?;f.as_file().sync_all()?;
    f.persist(root.join("project-scopes-v2.json"))?;
    File::open(root)?.sync_all()?;
    Ok(())
}
pub fn register(root:&Path,id:&str,path:&Path)->Result<()>{
    if !valid_id(id){bail!("invalid scope id")}
    let _guard=lock(root)?;
    let mut r=load(root)?;
    if r.projects.len()>=MAX_SCOPES||r.projects.contains_key(id){bail!("scope exists or maximum reached; remove explicitly before replacing")}
    r.projects.insert(id.into(),checked_project(path)?);
    save(root,&r)
}
pub fn remove(root:&Path,id:&str)->Result<()>{
    let _guard=lock(root)?;let mut r=load(root)?;
    if r.projects.remove(id).is_none(){bail!("unknown scope")}
    save(root,&r)
}
pub fn catalog(root:&Path)->Result<Value>{
    let _guard=lock(root)?;let r=load(root)?;
    Ok(json!({"projects":r.projects.keys().collect::<Vec<_>>(),"operations":PROJECT_TOOLS,"paths_disclosed":false}))
}
// Keep registry lock held through the read-only operation; removing a scope waits
// until an in-flight action completes. No arbitrary remote path is ever accepted.
pub fn with_project<T>(root:&Path,id:&str,run:impl FnOnce(&Path)->Result<T>)->Result<T>{
    let _guard=lock(root)?;let r=load(root)?;
    let saved=r.projects.get(id).ok_or_else(||anyhow!("project not enrolled locally"))?;
    let p=checked_project(saved)?;
    if &p!=saved{bail!("project resolved path changed; confirm enrollment again")}
    run(&p)
}
#[cfg(test)] mod tests{
 use super::*;
 fn r(agent:&str,text:&str)->RoutedRequest{RoutedRequest{id:uuid::Uuid::new_v4().to_string(),mode:"tool".into(),text:text.into(),may_execute:true,protocol_version:2,agent:agent.into(),provider_preference:"auto".into()}}
 #[test] fn role_and_typed_validation(){
  assert!(validate(&r("kelvin-engineer",r#"{"operation":"project.status","project":"repo"}"#),&[]).is_ok());
  assert!(validate(&r("sales-agency",r#"{"operation":"project.status","project":"repo"}"#),&[]).is_err());
  assert!(validate(&r("kelvin-engineer",r#"{"operation":"project.status","project":"../repo"}"#),&[]).is_err());
  assert!(validate(&r("kelvin-engineer",r#"{"operation":"project.status","project":"repo","path":"/"}"#),&[]).is_err());
 }
 #[test] fn safe_metadata_and_provider(){
  assert!(validate(&r("kelvin","agents.list"),&[]).is_ok());
  assert!(validate(&r("sales-freelance","mac.frontmost"),&[]).is_err());
  let mut q=r("kelvin","text");q.mode="answer".into();q.provider_preference="gemini".into();
  assert!(validate(&q,&[]).is_err());
 }
}
