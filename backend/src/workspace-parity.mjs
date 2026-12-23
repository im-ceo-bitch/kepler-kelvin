// Protocol 2 is an opt-in, typed extension, never an arbitrary command channel.
export const agents = new Set(['kelvin','kelvin-engineer','sales-agency','sales-freelance','sales-linkedin']);
export const providerPreferences = new Set(['auto','codex','claude']);
const projectTools = new Set(['project.status','project.diff','project.files']);
const parityTools = new Set(['agents.list','skills.list','projects.list','mac.frontmost']);
export function paritySubmission(b,mode,text,legacyTools,fail) {
 const protocol=b.engineProtocol??1,agent=b.agent??'kelvin',provider=b.providerPreference??'auto',operator=b.operatorVersion??0;
 if(![0,1].includes(operator))fail(400,'INVALID_OPERATOR_VERSION');
 if(operator===1){
  if(protocol!==2||mode!=='tool'||provider!=='auto'||!agents.has(agent))fail(400,'INVALID_OPERATOR_ROUTE');
  let v;try{v=JSON.parse(text)}catch{fail(400,'INVALID_OPERATOR_REQUEST')}
  if(!v||typeof v!=='object'||Array.isArray(v))fail(400,'INVALID_OPERATOR_REQUEST');
  const keys=Object.keys(v).sort().join(',');
  if(v.operation==='operator.catalog'&&keys==='operation')return {protocol,agent,provider,operator,text:JSON.stringify(v)};
  if(v.operation==='operator.status'&&keys==='id,operation'&&typeof v.id==='string'&&/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(v.id))return {protocol,agent,provider,operator,text:JSON.stringify(v)};
  if(v.operation==='operator.request'&&keys==='operation,plan'&&v.plan&&typeof v.plan==='object'&&!Array.isArray(v.plan)&&Object.keys(v.plan).join(',')==='steps'&&Array.isArray(v.plan.steps)&&v.plan.steps.length>=1&&v.plan.steps.length<=8&&v.plan.steps.every(s=>s&&typeof s==='object'&&!Array.isArray(s)&&typeof s.operation==='string'))return {protocol,agent,provider,operator,text:JSON.stringify(v)};
  fail(400,'INVALID_OPERATOR_REQUEST');
 }
 if(![1,2].includes(protocol)||!agents.has(agent)||!providerPreferences.has(provider))fail(400,'INVALID_ENGINE_ROUTE');
 if(protocol===1) {
  if(agent!=='kelvin'||provider!=='auto'||(mode==='tool'&&!legacyTools.has(text)))fail(400,'INVALID_EXECUTION_MODE');
  return {protocol,agent,provider,operator};
 }
 if(!['answer','tool'].includes(mode))fail(400,'INVALID_EXECUTION_MODE');
 if(mode==='answer')return {protocol,agent,provider,operator};
 if(provider!=='auto')fail(400,'INVALID_ENGINE_ROUTE');
 if(legacyTools.has(text)){
  if(!['kelvin','kelvin-engineer'].includes(agent))fail(400,'TOOL_ROLE_DENIED');
  return {protocol,agent,provider,operator};
 }
 if(parityTools.has(text)){
  if((['projects.list','mac.frontmost'].includes(text)&&!['kelvin','kelvin-engineer'].includes(agent))||
     (text==='projects.list'&&agent!=='kelvin-engineer'))fail(400,'TOOL_ROLE_DENIED');
  return {protocol,agent,provider,operator};
 }
 let v;try{v=JSON.parse(text)}catch{fail(400,'INVALID_EXECUTION_MODE')}
 if(!v||typeof v!=='object'||Array.isArray(v)||Object.keys(v).length!==2||
    !projectTools.has(v.operation)||typeof v.project!=='string'||!/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,39}$/.test(v.project))fail(400,'INVALID_PROJECT_TOOL');
 if(agent!=='kelvin-engineer')fail(400,'TOOL_ROLE_DENIED');
 // Re-encode after validation so the durable payload has one unambiguous schema.
 return {protocol,agent,provider,operator,text:JSON.stringify({operation:v.operation,project:v.project})};
}
