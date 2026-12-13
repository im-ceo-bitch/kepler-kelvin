import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {readFileSync,readdirSync} from 'node:fs';
import worker from '../src/index.mjs';

const migrations = new URL('../migrations/',import.meta.url);
const files = readdirSync(migrations).filter(x=>/^\d{4}_.+\.sql$/.test(x)).sort();
const migrate = (db,name)=>db.exec(readFileSync(new URL(name,migrations),'utf8'));
const now=()=>Math.floor(Date.now()/1000);
const digest=async token=>Buffer.from(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(token))).toString('base64url');
async function user(db,subject,expires){
 const id=crypto.randomUUID(), token=Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url');
 const hash=await digest(token);
 db.prepare('INSERT INTO kelvin_identity_users VALUES(?,?,?,?,?)').run(id,'google',subject,null,now());
 db.prepare('INSERT INTO kelvin_identity_sessions VALUES(?,?,?)').run(hash,id,expires);
 return {id,token,hash};
}
function envFor(db){
 const bind=(sql,args=[])=>({bind:(...a)=>bind(sql,a),async first(){return db.prepare(sql).get(...args)??null},async all(){return {results:db.prepare(sql).all(...args)}},async run(){return {meta:{changes:Number(db.prepare(sql).run(...args).changes)}}}});
 // Serialize D1 batches, including rollback, to model their atomic execution.
 let tail=Promise.resolve();
 return {KELVIN_DATA_KEY:Buffer.alloc(32,7).toString('base64url'),DB:{prepare:sql=>bind(sql),batch(stmts){const next=tail.then(async()=>{db.exec('BEGIN');try{const out=[];for(const s of stmts)out.push(await s.run());db.exec('COMMIT');return out}catch(e){db.exec('ROLLBACK');throw e}});tail=next.catch(()=>{});return next}}};
}
function req(path,token,method='GET',body){return new Request('https://api.kelvin.ac/v1/identity/'+path,{method,headers:{Authorization:'Bearer '+token,...(body?{'Content-Type':'application/json'}:{})},...(body?{body:JSON.stringify(body)}:{})})}
const snapshot=label=>({version:1,workspaces:[{id:'b1913815-6761-43a5-b81e-a205217d685e',name:label}],records:[],conversations:[],preferences:{language:'en',accent:'Black',appearance:'System',useMemory:false,useHistory:false}});

test('full ordered migrations: existing sessions retain safe expiry on upgrade',async()=>{
 const db=new DatabaseSync(':memory:');try{
 db.exec('PRAGMA foreign_keys=ON');assert.ok(files.length>=9);
 for(const name of files.filter(x=>Number(x.slice(0,4))<=7))migrate(db,name);
 const active=await user(db,'active',253402300799), expired=await user(db,'expired',now()-5), short=await user(db,'short',now()+600);
 for(const name of files.filter(x=>Number(x.slice(0,4))>7))migrate(db,name);
 const get=db.prepare('SELECT expires FROM kelvin_identity_sessions WHERE digest=?');
 assert.ok(get.get(active.hash).expires<=now()+7776000);
 assert.ok(get.get(active.hash).expires>now());
 assert.ok(get.get(expired.hash).expires<now());
 assert.ok(get.get(short.hash).expires<=now()+600);
 assert.deepEqual(db.prepare('PRAGMA foreign_key_check').all(),[]);
 assert.equal(db.prepare('PRAGMA integrity_check').get().integrity_check,'ok');
 }finally{db.close()}
});

test('local concurrent CAS smoke: only one of 24 same-revision writes wins',async()=>{
 const db=new DatabaseSync(':memory:');try{
 db.exec('PRAGMA foreign_keys=ON');for(const name of files)migrate(db,name);
 const a=await user(db,'a',now()+600),b=await user(db,'b',now()+600),env=envFor(db);
 const responses=await Promise.all(Array.from({length:24},(_,i)=>worker.fetch(req('snapshot',a.token,'PUT',{revision:'0',snapshot:snapshot('Fixture '+i)}),env)));
 const codes=responses.map(r=>r.status);assert.equal(codes.filter(x=>x===200).length,1);assert.equal(codes.filter(x=>x===409).length,23);
 const result=await (await worker.fetch(req('snapshot',a.token),env)).json();assert.equal(result.snapshot.workspaces[0].name,'Fixture '+codes.indexOf(200));
 const isolated=await Promise.all(Array.from({length:24},()=>worker.fetch(req('snapshot',b.token),env)));
 for(const response of isolated){assert.equal(response.status,200);assert.equal((await response.json()).snapshot,null)}
 assert.deepEqual(db.prepare('PRAGMA foreign_key_check').all(),[]);
 }finally{db.close()}
});
