// Reviewed composition layer. Do not activate without the genuine Kelvin web
// build and the current backend's static asset collection.
export const SITE_HOST='kelvin.ac';
export const SITE_PREFIX='/__kelvin_public_site/';
const failure=(status,error)=>Response.json({error},{status,headers:{'cache-control':'no-store','x-content-type-options':'nosniff'}});
const rejectPath = path => path.startsWith('//')||/%(?:2f|5c|00)/i.test(path);
function canonical(p){
 if(rejectPath(p))return null;
 try{
  const decoded=decodeURIComponent(p);
  if(rejectPath(decoded)||decoded.includes('\\')||decoded.includes('\0'))return null;
  return decoded;
 }catch{return null}
}
function isProtected(p){return /^\/(?:api|v1|oauth|admin|internal)(?:\/|$)/i.test(p);}
export function createKelvinUnifiedWorker({legacy,manifest,assetBinding='ASSETS'}){
 if(typeof legacy?.fetch!=='function'||!manifest||typeof manifest!=='object'||Array.isArray(manifest))throw new Error('Verified legacy handler and reviewed site manifest required');
 const routes=new Map(Object.entries(manifest));
 if(!routes.has('/'))throw new Error('Kelvin site index missing');
 for(const [p,target] of routes){
  if(canonical(p)!==p||isProtected(p)||p.toLowerCase().startsWith(SITE_PREFIX)||
     typeof target!=='string'||!target.startsWith(SITE_PREFIX)||canonical(target)!==target||
     target.split('/').some(x=>x==='..'||x==='.')||p.split('/').some(x=>x==='..'||x==='.'))throw new Error('Unsafe public route or asset target');
 }
 return {async fetch(request,env,ctx){
  const url=new URL(request.url), path=canonical(url.pathname);
  // Never serve the internal namespace from either host; no bypass via
  // percent-encoding or path normalization.
  if(path===null)return failure(400,'INVALID_PATH');
  if(path.toLowerCase().startsWith(SITE_PREFIX)||path.toLowerCase()===SITE_PREFIX.slice(0,-1))return failure(404,'NOT_FOUND');
  if(url.hostname!==SITE_HOST)return legacy.fetch(request,env,ctx);
  // Website and API remain separate at the host boundary even inside one Worker.
  if(!['GET','HEAD'].includes(request.method))return new Response(null,{status:405,headers:{allow:'GET, HEAD','cache-control':'no-store'}});
  if(isProtected(path))return failure(404,'NOT_FOUND');
  const mapped=routes.get(path);if(!mapped)return failure(404,'NOT_FOUND');
  const assets=env[assetBinding];if(!assets?.fetch)return failure(503,'SITE_ASSETS_UNAVAILABLE');
  // Only safe cache/range headers reach public hosting. No identity/cookie state.
  const headers=new Headers();
  for(const name of ['if-none-match','if-modified-since','if-range','range','accept-encoding'])if(request.headers.has(name))headers.set(name,request.headers.get(name));
  const target=new URL(mapped.split('/').map((x,i)=>i===0?'':encodeURIComponent(x)).join('/'),url.origin);
  let result;
  try{result=await assets.fetch(new Request(target,{method:request.method,headers,redirect:'manual'}))}
  catch{return failure(502,'SITE_ASSET_FETCH_FAILED')}
  if(result.status>=300&&result.status<400&&result.status!==304)return failure(502,'SITE_ASSET_REDIRECT_REQUIRES_REVIEW');
  if(!result.ok&&result.status!==304)return failure(result.status===404?404:502,'SITE_ASSET_UNAVAILABLE');
  const out=new Headers(result.headers);out.delete('set-cookie');out.delete('location');out.set('x-content-type-options','nosniff');
  return new Response(request.method==='HEAD'||result.status===304?null:result.body,{status:result.status,statusText:result.statusText,headers:out});
 }};
}
