import { useEffect, useState, useRef } from "react";
import { createRoot } from "react-dom/client";
import { BabyGrokBot } from "./components/BabyGrokBot";
import { DesktopShell } from "./components/grok-bot/DesktopShell";
import { GrokBotMobileApp } from "./components/grok-bot/GrokBotMobileApp";
import { createGrokBotStore, GrokBotStoreContext, GrokBotIntegrationsContext, useActiveAgent, useGrokBotStore } from "./lib/grok-bot/store";
import type { GrokBotAgent, GrokBotContent, GrokBotOutgoingMessage, GrokBotTranscriptEntry } from "./lib/grok-bot/types";
import "./index.css";
import "./kelvin.css";

type Row = Record<string, any>;
const empty: GrokBotContent = {appName:"Kelvin · Agents",viewer:{name:"Owner",initials:"K"},agents:[],replies:[],settings:[],tools:[],computers:[]};
async function api(op:string,body:Row={}):Promise<Row> {
  const r=await fetch("/api/agents",{method:"POST",credentials:"same-origin",headers:{"Content-Type":"application/json"},body:JSON.stringify({op,body}),cache:"no-store"});
  const data=await r.json(); if(!r.ok) throw Error(data.error||`HTTP ${r.status}`); return data;
}
function messageId(){ return Array.from(crypto.getRandomValues(new Uint8Array(16)), n=>n.toString(16).padStart(2,"0")).join(""); }
function err(e:unknown){ return e instanceof Error?e.message:"Operation unavailable"; }
function thread(b:Row){return b.threadId||b.mainThreadId||b.tasks?.[0]?.threadId;}
function target(b:Row){return {id:b.id,thread:thread(b),group:!!b.group};}
function entries(rows:Row[],name:string):GrokBotTranscriptEntry[]{
  return rows.flatMap((r):GrokBotTranscriptEntry[]=>{
    if(typeof r.id!=="string")return [];
    const time=typeof r.at==="number"?r.at:typeof r.createdAt==="number"?r.createdAt:undefined;
    if(r.card?.requestId){const label=[r.card.title,r.card.subtitle,r.card.text,r.card.question,r.card.prompt,r.card.description].find(x=>typeof x==="string"&&x.trim());return [{id:r.id,kind:"message",role:"assistant",content:`${label||"Permission request"}\nOpen Manage → Requests to review.`,timestampMs:time}];}
    const text=typeof r.text==="string"?r.text:typeof r.content==="string"?r.content:"";
    if(!text.trim()||!['user','human','bot','assistant'].includes(r.role))return [];
    if(r.kind&&r.kind!=="text"&&r.kind!=="message"&&r.kind!=="activity")return [];
    return [{id:r.id,kind:"message",role:["user","human"].includes(r.role)?"user":"assistant",content:text,timestampMs:time,author:typeof r.author==="string"?r.author:typeof r.from?.name==="string"?r.from.name:typeof r.botName==="string"?r.botName:name}];
  });
}
function mapAgent(b:Row,people:Row[],history:Row[]):GrokBotAgent{
  const group=!!b.group, busy=!!(b.busy||b.working||b.tasks?.some((x:Row)=>x.busy));
  const sel=b.modelSelection||{}; const last=history.filter(x=>typeof x.text==="string"&&x.text.trim()).at(-1);
  const profile=b.appearance||{}; const colors=["#D68F59","#7195DF","#DC90AE","#8AB9A2","#9270CF"]; const seed=String(b.id).split("").reduce((a,c)=>a+c.charCodeAt(0),0);
  return {id:b.id,botId:group?undefined:b.id,name:b.manager?"Kelvin":b.name||"Agent",title:b.manager?"Chief of Staff":group?"Team conversation":[b.title,sel.model].filter(Boolean).join(" · "),description:b.manager?"External manager · use Kelvin's main chat":b.description||"",avatarModel:{shape:profile.shape||(b.manager?"circle":["circle","squircle","wedge","cloud","pebble"][seed%5] as any),color:profile.color||(b.manager?"#171717":b.mascotBodyColor||colors[seed%colors.length]),motion:busy?"working":"idle"},lastEntry:last?{kind:"text",text:last.text.slice(0,180)}:b.manager?{kind:"text",text:"Chief of Staff · main Kelvin chat"}:sel.model?{kind:"text",text:sel.model}:null,lastActivityAt:last?.at||0,hasUnread:!!b.unread,isPinned:!!b.manager,isRunning:busy,isComposingMessage:busy, status:busy?{icon:"loading",label:b.engineeringJob?.label||"Working"}:null,isGroup:group,memberIds:group?b.memberIds||[]:[],members:group?(b.memberIds||[]).map((id:string)=>({id,name:people.find(x=>x.id===id)?.name||id})):undefined,tools:[],settings:[],computerId:null};
}
const isKelvinDesktop = navigator.userAgent.includes("KelvinDesktop/1");
function DesktopAgents(){
  const agent=useActiveAgent(); const {state}=useGrokBotStore();
  return <div className="kelvin-desktop-surface"><BabyGrokBot agentName={agent?.name||"Kelvin"} theme={state.theme} inert={false} className="h-full min-h-0"><DesktopShell className="min-h-0"/></BabyGrokBot></div>;
}
export default function App(){
  const [store]=useState(()=>createGrokBotStore(empty,undefined,"auto",{}));
  const [backend,setBackend]=useState("");
  const [providers,setProviders]=useState<Row[]>([]);
  const [ready,setReady]=useState(false),[notice,setNotice]=useState(""),[busy,setBusy]=useState(false),[panel,setPanel]=useState<"create"|"manage"|"engineering"|null>(null);
  const [jobs,setJobs]=useState<Row[]>([]),[jobDetails,setJobDetails]=useState<Row|null>(null),[jobLoading,setJobLoading]=useState(false);
  const [archiveConfirm,setArchiveConfirm]=useState(false);
  const [shape,setShape]=useState("circle"),[color,setColor]=useState("#171717");
  const [name,setName]=useState(""),[title,setTitle]=useState(""),[soul,setSoul]=useState(""),[models,setModels]=useState<Row[]>([]),[choice,setChoice]=useState(""),[current,setCurrent]=useState<Row|null>(null),[skills,setSkills]=useState<Row[]>([]),[memory,setMemory]=useState<Row|null>(null),[memoryText,setMemoryText]=useState(""),[requests,setRequests]=useState<Row[]>([]);
  const rosterRef=useRef<Row[]>([]),hist=useRef<Record<string,Row[]>>({}),alive=useRef(true),mutating=useRef(false),refreshing=useRef(false);
  const targetFor=(id:string)=>rosterRef.current.find(x=>x.id===id);
  async function refresh(wanted?:string){
    if(refreshing.current)return; refreshing.current=true;
    try{
      const data=await api("roster"); if(!alive.current)return;
      setBackend(data.backend||"openmaus");
      const all=[...(data.bots||[]),...(data.groups||[]).map((g:Row)=>({...g,group:true}))] as Row[];
      all.sort((a,b)=>Number(!!b.manager)-Number(!!a.manager)); rosterRef.current=all;
      const active= all.some(x=>x.id===wanted)?wanted!:all.some(x=>x.id===store.state.activeAgentId)?store.state.activeAgentId:all[0]?.id||""; const row=targetFor(active);
      if(row&&!row.manager&&row.state!=="pending"&&thread(row)) { const result=await api("history",target(row)); hist.current[row.id]=result.messages||[]; if(alive.current)setRequests((result.messages||[]).filter((r:Row)=>r.card?.requestId&&!r.card.resolved&&!r.card.answered&&!r.card.dismissed&&!r.card.expired&&!r.card.stopped)); }
      else if(alive.current)setRequests([]);
      if(!alive.current)return;
      const agents=all.map(b=>({agent:mapAgent(b,all,hist.current[b.id]||[]),transcript:b.manager?[]:entries(hist.current[b.id]||[],b.name)}));
      store.syncHost({...empty,agents},store.state.activeAgentId && !wanted ? store.state.activeAgentId : active); setReady(true);
    }catch(e){if(alive.current)setNotice(err(e));}finally{refreshing.current=false;}
  }
  async function mutate(op:string,body:Row,after?:(r:Row)=>void){
    if(mutating.current){setNotice("Another operation is active");return;}
    mutating.current=true;setBusy(true);setNotice("");
    try{const result=await api(op,body);after?.(result);await refresh(result.bot?.id||result.group?.id);}
    catch(e){setNotice(err(e)+". Check current state before repeating.");}
    finally{mutating.current=false;setBusy(false);}
  }
  async function loadModels(){try{const data=await api("models");setModels(data.models||[]);setProviders(data.providers||[]);if(data.notice)setNotice(data.notice);}catch(e){setNotice(err(e));}}
  function create(nameValue:string){setName(nameValue);setTitle("");setSoul("");setChoice("");setShape("circle");setColor("#171717");setCurrent(null);setPanel("create");void loadModels();}
  function manage(id:string){const b=targetFor(id);if(!b||b.manager){setNotice("Kelvin is managed in the main application.");return;}setArchiveConfirm(false);if(b.state==="pending"){setNotice("This specialist needs reconciliation on Mac. Do not create it again.");return;}setCurrent(b);setName(b.name||"");setShape(b.appearance?.shape||"circle");setColor(b.appearance?.color||b.mascotBodyColor||"#171717");setTitle(b.title||"");setSoul(b.soul||"");setChoice(b.modelSelection?JSON.stringify([b.modelSelection.instanceId,b.modelSelection.model]):"");setSkills([]);setMemory(null);setPanel("manage");if(!b.group)void loadModels();}
  // Keep upstream navigation, components, and local visual interactions. Only host-owned mutations are replaced.
  useEffect(()=>{
    alive.current=true;store.activate();const a=store.actions;
    const open=a.openAgent,closeCompose=a.closeCompose,closeGroup=a.closeCreateGroup;
    a.openAgent=(id)=>{open(id);void refresh(id);};
    a.createAgent=(n)=>{closeCompose();create(n);};
    // Reuse the real existing specialist session; never create an upstream demo conversation.
    if(isKelvinDesktop) a.createConversation=(id)=>{const b=targetFor(id);if(!b||b.manager||b.state==="pending"){setNotice("Select a ready specialist.");return null;}closeCompose();open(b.id);void refresh(b.id);return b.id;};
    a.createGroup=(n)=>{const members=store.state.groupDraftMemberIds.filter(id=>!targetFor(id)?.manager);if(members.length!==store.state.groupDraftMemberIds.length){setNotice("Kelvin is an external manager; choose specialists only.");return null;}if(members.length<1||members.length>4){setNotice("Choose 1–4 specialists.");return null;}closeGroup();void mutate("group-create",{name:n||"Team",members});return null;};
    a.setGroupMembers=(id,members)=>{void mutate("group-members",{id,members});};
    a.addGroupMember=(id,member)=>{const b=targetFor(id);if(b)void mutate("group-members",{id,members:[...new Set([...(b.memberIds||[]),member])]});};
    a.removeGroupMember=(id,member)=>{const b=targetFor(id);if(b)void mutate("group-members",{id,members:(b.memberIds||[]).filter((x:string)=>x!==member)});};
    a.sendMessage=(value:string|GrokBotOutgoingMessage)=>{const b=targetFor(store.state.activeAgentId);if(!b||b.manager){setNotice("Open Kelvin's main chat to speak to the manager.");return;}if(b.state==="pending"){setNotice("Agent pending; inspect on Mac.");return;}const out=typeof value==="string"?{text:value,attachments:[]}:value;if(out.attachments.length){setNotice("Attachments are not connected; send text only.");return;}if(!thread(b)||!out.text.trim()){setNotice("No active upstream conversation.");return;}let mentions:string[]=[];if(b.group){mentions=(b.memberIds||[]).filter((id:string)=>{const person=targetFor(id);return person&&out.text.toLowerCase().includes('@'+String(person.name).toLowerCase());});if(!mentions.length){setNotice("Mention a specialist by @name in the message.");return;}}void mutate("send",{...target(b),text:out.text,sendId:messageId(),mentions});};
    a.stopGenerating=(id)=>{const b=targetFor(id||store.state.activeAgentId);if(b?.engineeringJob?.id){void mutate("engineering-stop",{id:b.engineeringJob.id});return;}if(b&&!b.manager&&thread(b))void mutate("stop",target(b));};
    a.hideAgent=(id)=>{const b=targetFor(id);if(b&&!b.group&&!b.manager){setNotice("Use Manage to review and archive this specialist.");manage(id);}else setNotice("This conversation cannot be archived here.");};
    a.deleteAgent=a.hideAgent;
    a.openSettings=(id)=>{const b=targetFor(id||store.state.activeAgentId);if(b)manage(b.id);};
    const unavailable=()=>setNotice("This operation has no verified backend adapter yet.");
    if(isKelvinDesktop) a.setDesktopPaneOpen=()=>setNotice("Live computer preview is not connected. Use Engineering for real workflow status.");
    a.renameConversation=unavailable;a.setAgentPinned=unavailable;a.setAgentUnread=unavailable;a.updateAgentProfile=unavailable;a.setAgentToolEnabled=unavailable;a.setAgentSettingEnabled=unavailable;a.assignAgentComputer=unavailable;a.openScreen=unavailable;a.openComputerScreen=unavailable;a.takeOverComputer=unavailable;a.handOverComputer=unavailable;a.finishComputerTakeOver=unavailable;a.handBackComputer=unavailable;a.sendOutboundMessage=unavailable;a.discardOutboundMessage=unavailable;a.startAsr=unavailable;a.startScript=unavailable;a.answerChoice=unavailable;a.dismissChoice=unavailable;
    void refresh();const timer=window.setInterval(()=>{if(!mutating.current&&!document.hidden)void refresh();},8000);
    return()=>{alive.current=false;clearInterval(timer);store.deactivate();store.disposeIfInactive();};
  },[store]);
  const selection=()=>{try{const [instance,model]=JSON.parse(choice);return {instance,model};}catch{return null;}};
  const options=models.flatMap(m=>{const ids=new Set<string>([m.models?.default,...(m.models?.options||[]).map((x:Row)=>x.id)].filter(Boolean));return [...ids].map(model=>({value:JSON.stringify([m.instanceId,model]),label:`${m.displayName||m.instanceId} · ${model}`,disabled:m.snapshot?.state!=="available"||m.snapshot?.authenticated===false}));});
  async function refreshJobs(id?:string){
    setJobLoading(true);try{const result=await api("engineering-list");setJobs(result.jobs||[]);if(id)setJobDetails(await api("engineering-details",{id}));}catch(e){setNotice(err(e));}finally{setJobLoading(false);}
  }
  async function jobControl(op:string,id:string){setJobLoading(true);try{await api("engineering-"+op,{id});await refreshJobs(id);}catch(e){setNotice(err(e));}finally{setJobLoading(false);}}
  useEffect(()=>{if(panel!=="engineering")return;void refreshJobs();const timer=window.setInterval(()=>{if(!document.hidden)void refreshJobs();},8000);return()=>clearInterval(timer);},[panel]);
  async function fetchSkills(){if(!current)return;try{const r=await api("skills",{id:current.id});setSkills(Array.isArray(r.skills)?r.skills:[]);}catch(e){setNotice(err(e));}}
  async function fetchMemory(){if(!current)return;try{const r=await api("memory",{id:current.id});setMemory(r);setMemoryText(typeof r.text==="string"?r.text:"");}catch(e){setNotice(err(e));}}
  return <GrokBotStoreContext.Provider value={store}><GrokBotIntegrationsContext.Provider value={{asr:{getCapability:()=>({supported:false,partialResults:false,finalResults:false}),start:()=>{},stop:()=>{}}}}>
    {ready?(isKelvinDesktop?<DesktopAgents/>:<GrokBotMobileApp/>):<main className="kelvin-loading"><h2>Kelvin · Agents</h2><p>{notice||"Connecting to your private Mac runtime…"}</p><button onClick={()=>void refresh()}>Retry connection</button></main>}
    {ready&&backend==="openclaw"&&<button className={isKelvinDesktop?"kelvin-engineering kelvin-desktop-action":"kelvin-engineering"} onClick={()=>{setJobDetails(null);setPanel("engineering");}}>Engineering</button>}
    {ready&&backend==="openclaw"&&<button className={isKelvinDesktop?"kelvin-create kelvin-desktop-action":"kelvin-create"} onClick={()=>create("")}>+ Agent</button>}
    {ready&&<button className={isKelvinDesktop?"kelvin-manage kelvin-desktop-action":"kelvin-manage"} onClick={()=>{const id=store.state.activeAgentId;if(id&&!targetFor(id)?.manager)manage(id);else create("");}}>Manage</button>}
    {notice&&ready&&<aside className="kelvin-notice" role="status"><span>{notice}</span><button onClick={()=>setNotice("")}>×</button></aside>}
    {panel==="engineering"&&<div className="kelvin-overlay"><section className="kelvin-panel" role="dialog" aria-modal="true"><header><h2>Engineering</h2><button onClick={()=>setPanel(null)}>Close</button></header>
      <p>Workflows prepared and authorized on your Mac. The local worker must be running. No arbitrary remote terminal access.</p>
      <button disabled={jobLoading} onClick={()=>void refreshJobs(jobDetails?.job?.id)}>Refresh</button>
      {!jobs.length&&<p>No engineering jobs yet. Create a workflow on the Mac first.</p>}
      {jobs.map(j=><article key={j.id} className="kelvin-job"><strong>{j.goal}</strong><p>{targetFor(j.designer)?.name||"Designer"} → {targetFor(j.developer)?.name||"Developer"}</p><p>{j.stage} · {j.status} · round {j.iteration}{j.queued?" · queued":""}{j.paused?" · pause requested":""}{j.stopRequested?" · stop requested":""}</p>{j.note&&<p>{j.note}</p>}{j.unresolvedRun&&<p>Model run needs local reconciliation.</p>}
        <div className="kelvin-job-actions"><button disabled={jobLoading} onClick={()=>void refreshJobs(j.id)}>Report</button>{j.status==="ready"&&!j.queued&&!j.paused&&!j.stopRequested&&<button disabled={jobLoading} onClick={()=>void jobControl("start",j.id)}>Start</button>}{["ready","running","awaiting-approval"].includes(j.status)&&!j.stopRequested&&<><button disabled={jobLoading||j.paused} onClick={()=>void jobControl("pause",j.id)}>Pause</button><button disabled={jobLoading} onClick={()=>void jobControl("stop",j.id)}>Stop</button></>}</div>{j.reviewRequired&&<p>Review the exact patch and approve on Mac before rebuilding.</p>}{j.paused&&<p>Resume from Mac after inspection.</p>}</article>)}
      {jobDetails&&<section><h3>Visual reports</h3>{(jobDetails.reports||[]).map((r:Row)=><div key={r.iteration}><h4>Round {r.iteration}</h4>{(r.checkpoints||[]).map((c:Row)=><div key={c.checkpoint}><strong>{c.checkpoint}</strong><p>{c.summary}</p>{(c.issues||[]).map((issue:Row,i:number)=><p key={i}>{issue.severity}: {issue.observation} → {issue.expected}</p>)}</div>)}</div>)}{jobDetails.plan&&<><h3>Proposed changes</h3><p>{jobDetails.plan.summary}</p>{jobDetails.plan.files.map((f:string)=><p key={f}>{f}</p>)}</>}<p>Original screenshots, code and build logs remain on Mac.</p></section>}
      {notice&&<p role="alert">{notice}</p>}
    </section></div>}
    {panel&&panel!=="engineering"&&<div className="kelvin-overlay"><section className="kelvin-panel" role="dialog" aria-modal="true"><header><h2>{panel==="create"?"New agent":current?.name}</h2><button disabled={busy} onClick={()=>setPanel(null)}>Close</button></header>
      {(panel==="create"||backend==="openclaw")&&<label>Name<input value={name} onChange={e=>setName(e.target.value)} maxLength={100}/></label>}
      {!current?.group&&<><label>Specialization<input value={title} onChange={e=>setTitle(e.target.value)} maxLength={200}/></label><label>Instructions<textarea value={soul} onChange={e=>setSoul(e.target.value)} placeholder={panel==="manage"?"Enter replacement instructions explicitly":"Describe the specialist's work"}/></label>{backend==="openclaw"&&providers.length>0&&<p>Existing provider OAuth status: {providers.map(p=>`${p.provider} · ${p.status||"unknown"}`).join("; ")}. Status is not a generation test.</p>}<label>Intelligence<select value={choice} onChange={e=>setChoice(e.target.value)}><option value="">Choose an available model</option>{options.map(x=><option key={x.value} value={x.value} disabled={x.disabled}>{x.label}</option>)}</select></label></>}
      {panel==="create"&&backend==="openclaw"&&<><label>Avatar shape<select value={shape} onChange={e=>setShape(e.target.value)}>{["circle","blob","pebble","squircle","tablet","wedge","hex","cloud","teardrop"].map(x=><option key={x}>{x}</option>)}</select></label><label>Avatar color<input type="color" value={color} onChange={e=>setColor(e.target.value)}/></label><p>ChatGPT only. Engineering tools run in the separately authorized Mac workflow.</p></>}
      {panel==="create"?<button disabled={busy||!name.trim()||!title.trim()||!soul.trim()||!selection()} onClick={()=>{const sel=selection();if(sel)void mutate("create",{name,title,soul,shape,color,...sel},()=>setPanel(null));}}>{backend==="openclaw"?"Create agent":"Create agent · Ask first"}</button>:current&&<>
        {!current.group&&<><button disabled={busy||!selection()} onClick={()=>{const sel=selection();if(sel)void mutate("model",{id:current.id,...sel});}}>Save model</button><button disabled={busy||!title.trim()||!soul.trim()} onClick={()=>void mutate("profile",{id:current.id,name,title,soul})}>Save role & instructions</button><label>Avatar shape<select value={shape} onChange={e=>setShape(e.target.value)}>{["circle","blob","pebble","squircle","tablet","wedge","hex","cloud","teardrop"].map(x=><option key={x}>{x}</option>)}</select></label><label>Avatar color<input type="color" value={color} onChange={e=>setColor(e.target.value)}/></label><button disabled={busy} onClick={()=>void mutate("appearance",{id:current.id,shape,color})}>Save appearance</button>{backend!=="openclaw"&&<><button onClick={()=>void fetchSkills()}>Load skills</button>{skills.map(s=><label key={s.name||s.id}>{s.name||s.id}<input type="checkbox" checked={s.enabled===true} onChange={e=>void mutate("skill-toggle",{id:current.id,name:s.name||s.id,enabled:e.target.checked},()=>void fetchSkills())}/></label>)}<button onClick={()=>void fetchMemory()}>Load memory</button>{memory&&<><textarea value={memoryText} onChange={e=>setMemoryText(e.target.value)}/><button disabled={busy||!memory.hash} onClick={()=>void mutate("memory-write",{id:current.id,expected:memory.hash,text:memoryText},()=>void fetchMemory())}>Save memory</button></>}</>}</> }
        <h3>Requests</h3>{requests.length?requests.map(r=><div key={r.id}><p>{r.card.title||r.card.subtitle||r.card.question||r.card.text||"Review original request on Mac"}</p><button disabled={busy||!thread(current)} onClick={()=>void mutate("respond",{thread:thread(current),request:r.card.requestId,behavior:"deny"})}>Deny request</button><p>Review on Mac for full context.</p></div>):<p>No visible pending requests in the loaded conversation.</p>}
        {!current.group&&<button disabled={busy} onClick={()=>{if(!archiveConfirm){setArchiveConfirm(true);return;}void mutate("archive",{id:current.id},()=>setPanel(null));}}>{archiveConfirm?"Confirm archive":"Archive agent"}</button>}
        <p>{backend==="openclaw"?"Chat tools stay locked. Use Engineering for authorized Mac workflows. Changing model or instructions starts a new session; old history stays on Mac.":"Permissions remain Ask first. Computer, attachments and live voice are not connected in this build."}</p>
      </>}
      {notice&&<p role="alert">{notice}</p>}
    </section></div>}
  </GrokBotIntegrationsContext.Provider></GrokBotStoreContext.Provider>;
}
createRoot(document.getElementById("root")!).render(<App/>);
