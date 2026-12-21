import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import {fileURLToPath} from 'node:url';
import {SITE_PREFIX} from '../src/unified-hosts.mjs';
const allowed=new Set(['.html','.css','.js','.mjs','.json','.xml','.txt','.webmanifest','.ico','.svg','.png','.jpg','.jpeg','.gif','.webp','.avif','.woff','.woff2','.ttf','.otf','.mp4','.webm','.mp3','.wav','.pdf','.wasm']);
const sha=b=>crypto.createHash('sha256').update(b).digest('hex');
function scan(root,dir=root){
 const result=[];
 for(const e of fs.readdirSync(dir,{withFileTypes:true}).sort((a,b)=>a.name.localeCompare(b.name))){
  const f=path.join(dir,e.name),rel=path.relative(root,f).split(path.sep).join('/');
  assert(!e.isSymbolicLink(),'Symlink rejected: '+rel);
  assert(e.name!==SITE_PREFIX.slice(1,-1),'Reserved internal namespace: '+rel);
  assert(!e.name.startsWith('.')&&!['node_modules','src','private','secrets'].includes(e.name.toLowerCase()),'Non-public tree: '+rel);
  assert(!['_headers','_redirects','_routes.json'].includes(e.name),'Review and translate routing/header controls before staging: '+rel);
  assert(!/[?#%\\\x00-\x1f]/u.test(e.name),'Ambiguous asset path: '+rel);
  assert(!/(?:secret|credential|private.?key|password|\.env|\.pem)/i.test(e.name),'Potential private file: '+rel);
  if(e.isDirectory()) result.push(...scan(root,f));else{
   assert(e.isFile()&&allowed.has(path.extname(e.name).toLowerCase()),'Unsupported public asset: '+rel);
   result.push({file:f,rel});
  }
 }return result;
}
export function stage(site,legacy,out){
 site=path.resolve(site);legacy=path.resolve(legacy);out=path.resolve(out);
 for(const root of [site,legacy])assert(fs.statSync(root).isDirectory()&&!fs.lstatSync(root).isSymbolicLink(),'Expected genuine reviewed asset directory');
 assert(site!==legacy&&!site.startsWith(legacy+path.sep)&&!legacy.startsWith(site+path.sep),'Separate asset trees required');
 assert(!fs.existsSync(out)&&![site,legacy].some(root=>out===root||out.startsWith(root+path.sep)||root.startsWith(out+path.sep)),'Choose a new separate output directory');
 const publicFiles=scan(site), legacyFiles=scan(legacy);
 assert(publicFiles.some(f=>f.rel==='index.html'),'Actual public home page required');
 assert(legacyFiles.length>0,'Current backend asset tree is required; do not overwrite it with an empty placeholder');
 const routes=Object.create(null), inventory=[];
 const add=(key,val)=>{assert(!(key in routes)||routes[key]===val,'Ambiguous static route: '+key);routes[key]=val};
 for(const f of publicFiles){
  const rel='/'+f.rel,target=SITE_PREFIX+f.rel;
  assert(!/^\/(?:api|v1|oauth|admin|internal)(?:\/|$)/i.test(rel),'Protected public path '+rel);
  add(rel,target);
  if(f.rel==='index.html')add('/',target);
  else if(f.rel.endsWith('/index.html')){const dir=rel.slice(0,-'index.html'.length);add(dir,target);add(dir.slice(0,-1),target);}
  else if(f.rel.endsWith('.html'))add(rel.slice(0,-5),target);
 }
 fs.mkdirSync(out);
 for(const [group,files] of [['legacy',legacyFiles],['public',publicFiles]]){
  for(const f of files){
   const rel=group==='public'?SITE_PREFIX.slice(1)+f.rel:f.rel;
   const dest=path.join(out,'assets',rel),bytes=fs.readFileSync(f.file);
   fs.mkdirSync(path.dirname(dest),{recursive:true});fs.writeFileSync(dest,bytes,{flag:'wx'});
   inventory.push({group,rel,bytes:bytes.length,sha256:sha(bytes)});
  }
 }
 fs.writeFileSync(path.join(out,'site-manifest.mjs'),'export default '+JSON.stringify(routes,null,2)+';\n',{flag:'wx'});
 fs.writeFileSync(path.join(out,'inventory.json'),JSON.stringify({mode:'review-only',inventory,routes},null,2)+'\n',{flag:'wx'});
 console.log('Review assets staged: '+inventory.length+' files; '+Object.keys(routes).length+' public routes.');
 return {inventory,routes};
}
if(process.argv[1]&&path.resolve(process.argv[1])===fileURLToPath(import.meta.url)){
 if(process.argv.length!==5)throw new Error('Usage: node backend/tools/stage-unified-assets.mjs <public-build> <current-backend-assets> <new-output>');
 stage(...process.argv.slice(2));
}
