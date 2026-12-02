// Direct test of the original upstream module, with no mock of its authorization implementation.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, chmod, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
const { authorizeExternalRuntime, externalRuntimeIsActive } = await import(pathToFileURL(process.argv[2] + '/server/external-runtime.ts').href);
const bot={ id:'kelvin', tasks:[{threadId:'thread'}] };
const lookup=id=>id===bot.id?bot:null;
const token='a'.repeat(64);
test('original external capability: binding, wrong token, mode, rotation, archived thread', async()=>{
 const tmp=await mkdtemp(join(tmpdir(),'kelvin-omb-')); const file=join(tmp,'external-runtimes.json');
 try {
  await writeFile(file,JSON.stringify({kelvin:{token,threadId:'thread'}}),{mode:0o600});
  const grant=authorizeExternalRuntime(file,'Bearer '+token,lookup);
  assert.equal(grant.botId,'kelvin'); assert.equal(grant.threadId,'thread'); assert.equal(externalRuntimeIsActive(file,grant,lookup),true);
  assert.equal(authorizeExternalRuntime(file,'Bearer '+'b'.repeat(64),lookup),null);
  await chmod(file,0o644); assert.equal(authorizeExternalRuntime(file,'Bearer '+token,lookup),null);
  await chmod(file,0o600); bot.tasks[0].archivedAt=1; assert.equal(externalRuntimeIsActive(file,grant,lookup),false);
  delete bot.tasks[0].archivedAt; await writeFile(file,JSON.stringify({kelvin:{token:'b'.repeat(64),threadId:'thread'}}));
  assert.equal(externalRuntimeIsActive(file,grant,lookup),false);
 } finally { await rm(tmp,{recursive:true,force:true}); }
});
