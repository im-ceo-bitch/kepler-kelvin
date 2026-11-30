import { pathToFileURL } from 'node:url';
import { readFile } from 'node:fs/promises';
export const registry = 'https://registry.npmjs.org';
export const packages = ['openclaw','@openclaw/gateway-client','@openclaw/gateway-protocol'];
export function stableVersion(value) { return typeof value === 'string' && /^\d+\.\d+\.\d+$/.test(value); }
export async function checkUpstream(fetcher=fetch) {
  const results = await Promise.all(packages.map(async name=>{
    const res=await fetcher(`${registry}/${encodeURIComponent(name)}/latest`,{redirect:'error',signal:AbortSignal.timeout(15000)});
    if(!res.ok) throw Error(`Registry HTTP ${res.status}`);
    const x=await res.json();
    if(x.name!==name || !stableVersion(x.version) || typeof x.dist?.integrity!=='string' || !x.dist.integrity.startsWith('sha512-')) throw Error(`Unverified metadata: ${name}`);
    return {name,version:x.version,integrity:x.dist.integrity};
  }));
  return results;
}
export async function checkOfficialRelease(fetcher=fetch) {
  const res=await fetcher('https://api.github.com/repos/openclaw/openclaw/releases/latest',{redirect:'error',signal:AbortSignal.timeout(15000),headers:{Accept:'application/vnd.github+json','User-Agent':'kelvin-upstream-monitor'}});
  if(!res.ok) throw Error(`GitHub HTTP ${res.status}`);
  const x=await res.json();
  const version=typeof x.tag_name==='string'?x.tag_name.replace(/^v/,''):null;
  if(x.draft!==false || x.prerelease!==false || !stableVersion(version)) throw Error('Unverified stable release metadata');
  return {version,tag:x.tag_name};
}
if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href){
  const baseline=JSON.parse(await readFile(new URL('./upstream-lock.json',import.meta.url),'utf8'));
  const [candidate,github]=await Promise.all([checkUpstream(),checkOfficialRelease()]);
  console.log(JSON.stringify({source:'official GitHub and npm',status:'candidate-only',approved:baseline.approved,github,candidate,versionsAgree:candidate.find(x=>x.name==='openclaw')?.version===github.version},null,2));
}
