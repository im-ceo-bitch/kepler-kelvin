#!/usr/bin/env python3
"""Stage verified upstream files then add only integration hooks to a disposable build tree."""
import argparse, hashlib, json, os, shutil, subprocess, tarfile
from pathlib import Path,PurePosixPath
HERE=Path(__file__).resolve().parent

def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()
def replace(p,old,new):
    s=p.read_text(); assert s.count(old)==1,(p,old); p.write_text(s.replace(old,new))
def stage(out):
    assert not out.exists(),'Choose a new build directory; never overwrite source'
    manifest=json.loads((HERE/'ui-manifest.json').read_text()); bundle=HERE/'ui-upstream.tar.gz'; assert sha(bundle)==manifest['sha256']
    out.mkdir(mode=0o700,parents=True)
    originals=out/'originals'; originals.mkdir()
    with tarfile.open(bundle,'r:gz') as tar:
        seen=set()
        for m in tar:
            p=PurePosixPath(m.name); assert m.isfile() and not p.is_absolute() and all(x not in ('','.','..') for x in m.name.split('/')) and m.name not in seen and m.name in manifest['files']
            target=originals.joinpath(*p.parts); target.parent.mkdir(parents=True,exist_ok=True)
            with tar.extractfile(m) as f: target.write_bytes(f.read())
            assert sha(target)==manifest['files'][m.name]; seen.add(m.name)
        assert seen==set(manifest['files'])
    source=originals/'gbot-ui'; app=out/'app'; app.mkdir()
    for name in ['src','package.json','pnpm-lock.yaml','tsconfig.json','vite.config.ts','LICENSE']:
        p=source/name
        if p.is_dir(): shutil.copytree(p,app/name)
        else: shutil.copyfile(p,app/name)
    # Do not ship uncertain proprietary fonts/wallpapers. Keep untouched originals only for source audit.
    (app/'public').mkdir(); shutil.copyfile(originals/'characters/src/grokbot.js',app/'public/grokbot.js')
    shutil.copyfile(originals/'characters/LICENSE',app/'CHARACTERS-LICENSE.txt')
    shutil.copyfile(HERE/'App.tsx',app/'src/App.tsx'); shutil.copyfile(HERE/'kelvin.css',app/'src/kelvin.css'); shutil.copyfile(HERE/'index.html',app/'index.html')
    shutil.copyfile(HERE/'KelvinCharacter.tsx',app/'src/components/grok-bot/KelvinCharacter.tsx')
    css=app/'src/index.css'; s=css.read_text(); import re
    s=re.sub(r'@font-face\s*\{[^}]+\}', '', s); css.write_text(s.replace('"xVf", var(--font-system)','var(--font-system)').replace('"CursorGothic", var(--font-x-vf), var(--font-system)','var(--font-system)'))
    st=app/'src/lib/grok-bot/store.tsx'
    replace(st,'function createGrokBotStore(','export function createGrokBotStore(')
    replace(st,'interface InternalGrokBotStore extends','export interface InternalGrokBotStore extends')
    replace(st,'  setIntegrations(integrations: GrokBotIntegrations): void;','  setIntegrations(integrations: GrokBotIntegrations): void;\n  syncHost(content: GrokBotContent, activeId: string): void;')
    replace(st,'const GrokBotStoreContext =','export const GrokBotStoreContext =')
    replace(st,'const GrokBotIntegrationsContext =','export const GrokBotIntegrationsContext =')
    replace(st,'    setIntegrations(nextIntegrations) {','    syncHost(nextContent, activeId) {\n      const next = agentsFromContent(nextContent);\n      commit({ content: nextContent, agents: next, botProfiles: botProfilesFromConversations(next), transcripts: Object.fromEntries(nextContent.agents.map(({agent, transcript}) => [agent.id, transcript])), activeAgentId: next.some(a => a.id === activeId) ? activeId : (next[0]?.id ?? ""), hiddenAgentIds: new Set<string>() });\n    },\n    setIntegrations(nextIntegrations) {')
    # Original create workflow stays on list until the owner selects a real model and upstream confirms creation.
    mobile=app/'src/components/grok-bot/GrokBotMobileApp.tsx'
    replace(mobile,'      actions.createAgent(name);\n      setScreen("chat");','      actions.createAgent(name);')
    rows=app/'src/components/grok-bot/MobileChatList.tsx'
    replace(rows,'        <span className="mt-0.5 flex items-center gap-2">','        {agent.title ? <span className="block truncate text-[11px] leading-4 text-[color:var(--cursor-text-tertiary)]">{agent.title}</span> : null}\n        <span className="mt-0.5 flex items-center gap-2">')
    # Use unmodified external SDF/spring engine through a React lifecycle adapter in all standard avatars.
    avatar=app/'src/components/grok-bot/AgentAvatar.tsx'
    replace(avatar,'import { GrokBotAvatarMark } from "./GrokBotAvatarMark";','import { KelvinCharacter as GrokBotAvatarMark } from "./KelvinCharacter";')
    # Original library and demo sources remain available in originals; only production entry is built.
    return app

def main():
    p=argparse.ArgumentParser();p.add_argument('output',type=Path);p.add_argument('--stage-only',action='store_true');p.add_argument('--pnpm',default='pnpm');args=p.parse_args(); app=stage(args.output.resolve())
    if not args.stage_only:
        subprocess.run([args.pnpm,'install','--frozen-lockfile'],cwd=app,check=True)
        subprocess.run([args.pnpm,'exec','vite','build'],cwd=app,check=True)
        subprocess.run([args.pnpm,'exec','tsc','--noEmit'],cwd=app,check=True)
        shutil.copyfile(app/'LICENSE',app/'dist/GBOT-LICENSE.txt');shutil.copyfile(app/'CHARACTERS-LICENSE.txt',app/'dist/CHARACTERS-LICENSE.txt')
        print(app/'dist')
if __name__=='__main__':main()
