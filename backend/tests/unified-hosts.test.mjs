import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {createKelvinUnifiedWorker,SITE_PREFIX} from '../src/unified-hosts.mjs';
import {stage} from '../tools/stage-unified-assets.mjs';
import identity from '../src/index.mjs';

const req=(host,p='/',init)=>new Request('https://'+host+p,init);
test('website and native API separated, public requests do not send cookies or secrets',async()=>{
 let api=0,assets=0;
 const legacy={fetch(r,e,c){api++;return identity.fetch(r,e,c)}};
 const w=createKelvinUnifiedWorker({legacy,manifest:{'/':SITE_PREFIX+'index.html','/style.css':SITE_PREFIX+'style.css'}});
 const env={DB:{},ASSETS:{fetch(r){assets++;assert(!r.headers.has('cookie'));assert(!r.headers.has('authorization'));assert.equal(new URL(r.url).pathname,SITE_PREFIX+'index.html');return new Response('site',{headers:{'content-type':'text/html','set-cookie':'unwanted=1'}})}}};
 const home=await w.fetch(req('kelvin.ac','/',{headers:{cookie:'secret',authorization:'Bearer secret'}}),env,{});
 assert.equal(await home.text(),'site');assert.equal(home.headers.has('set-cookie'),false);
 assert.equal((await w.fetch(req('kelvin.ac','/v1/identity/snapshot'),env,{})).status,404);
 assert.equal((await w.fetch(req('kelvin.ac','/',{method:'POST',body:'x'}),env,{})).status,405);
 assert.equal((await w.fetch(req('api.kelvin.ac','/v1/identity/snapshot'),env,{})).status,401);
 assert.equal((await w.fetch(req('kelvin-backend.helloiumrah.workers.dev','/v1/identity/snapshot'),env,{})).status,401);
 assert.equal(api,2);assert.equal(assets,1);
});
test('reserved asset namespace, encoded delimiters, missing routes, and redirects denied',async()=>{
 const w=createKelvinUnifiedWorker({legacy:{fetch(){throw Error('must not reach API')}},manifest:{'/':SITE_PREFIX+'index.html'}});
 const env={ASSETS:{fetch(){return Response.redirect('https://kelvin.ac'+SITE_PREFIX+'index.html')}}};
 for(const host of ['kelvin.ac','api.kelvin.ac'])assert.equal((await w.fetch(req(host,SITE_PREFIX+'index.html'),env,{})).status,404);
 assert.equal((await w.fetch(req('kelvin.ac','/%252fapi'),env,{})).status,400);
 assert.equal((await w.fetch(req('kelvin.ac','/missing'),env,{})).status,404);
 assert.equal((await w.fetch(req('kelvin.ac','/'),env,{})).status,502);
});
test('real files copied byte for byte with separate roots; unsafe and missing sources fail closed',t=>{
 const base=fs.mkdtempSync(path.join(os.tmpdir(),'kelvin-stage-'));t.after(()=>fs.rmSync(base,{recursive:true,force:true}));
 const site=path.join(base,'site'),leg=path.join(base,'legacy'),out=path.join(base,'out');fs.mkdirSync(site);fs.mkdirSync(leg);
 fs.writeFileSync(path.join(site,'index.html'),'public site');fs.mkdirSync(path.join(site,'about'));fs.writeFileSync(path.join(site,'about/index.html'),'about page');fs.writeFileSync(path.join(leg,'index.html'),'legacy asset');
 const r=stage(site,leg,out);assert.equal(r.routes['/about/'],SITE_PREFIX+'about/index.html');assert.equal(fs.readFileSync(path.join(out,'assets/index.html'),'utf8'),'legacy asset');assert.equal(fs.readFileSync(path.join(out,'assets'+SITE_PREFIX+'index.html'),'utf8'),'public site');assert.equal(r.inventory.length,3);
 fs.writeFileSync(path.join(site,'_redirects'),'/ /other 301');assert.throws(()=>stage(site,leg,path.join(base,'bad')),/routing\/header controls/);
});
test('HEAD returns no body, ETag retained, 304 remains a 304',async()=>{
 const w=createKelvinUnifiedWorker({legacy:{fetch(){throw Error('not native')}},manifest:{'/':SITE_PREFIX+'index.html'}});
 const e={ASSETS:{fetch(r){return r.headers.has('if-none-match')?new Response(null,{status:304,headers:{etag:'"v1"'}}):new Response('site',{headers:{etag:'"v1"'}})}}};
 const h=await w.fetch(req('kelvin.ac','/',{method:'HEAD'}),e,{});assert.equal(h.body,null);assert.equal(h.headers.get('etag'),'"v1"');
 const not=await w.fetch(req('kelvin.ac','/',{headers:{'if-none-match':'"v1"'}}),e,{});assert.equal(not.status,304);assert.equal(not.body,null);
});
