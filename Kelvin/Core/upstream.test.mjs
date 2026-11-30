import {test} from 'node:test'; import assert from 'node:assert/strict'; import {checkUpstream,stableVersion,checkOfficialRelease} from './upstream.mjs';
const fixture=async url=>({ok:true,json:async()=>({name:decodeURIComponent(url.split('/').at(-2)),version:'2026.8.1',dist:{integrity:'sha512-test'}})});
test('returns all official npm candidates',async()=>assert.equal((await checkUpstream(fixture)).length,3));
test('rejects preview releases',()=>assert.equal(stableVersion('2026.8.1-beta.1'),false));
test('rejects bad registry response',async()=>assert.rejects(checkUpstream(async()=>({ok:false,status:429}))));
test('rejects incorrect package',async()=>assert.rejects(checkUpstream(async()=>({ok:true,json:async()=>({name:'other',version:'2026.8.1'})}))));

test('reads stable official GitHub tag',async()=>assert.deepEqual(await checkOfficialRelease(async url=>{assert.equal(url,'https://api.github.com/repos/openclaw/openclaw/releases/latest');return {ok:true,json:async()=>({tag_name:'v2026.8.1',draft:false,prerelease:false})}}),{version:'2026.8.1',tag:'v2026.8.1'}));
test('rejects GitHub prerelease',async()=>assert.rejects(checkOfficialRelease(async()=>({ok:true,json:async()=>({tag_name:'v2026.8.1',draft:false,prerelease:true})}))));
