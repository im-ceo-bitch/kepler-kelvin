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
if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href){
  const baseline=JSON.parse(await readFile(new URL('./upstream-lock.json',import.meta.url),'utf8'));
  const candidate=await checkUpstream();
  console.log(JSON.stringify({source:'official npm registry',status:'candidate-only',approved:baseline.approved,candidate},null,2));
}
