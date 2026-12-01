"""Developer-only reproducible audit of the pinned upstream lock (requires packaging).
Does not resolve newer versions, download, build, install, or execute upstream.
"""
from __future__ import annotations
import argparse
import collections
import hashlib
import json
from pathlib import Path
import re
import tomllib
from urllib.parse import urlsplit
import zipfile

from packaging.markers import Marker
from packaging.tags import mac_platforms, cpython_tags, compatible_tags
from packaging.utils import parse_wheel_filename
from stage_upstream import MANIFEST, verify

# Deliberately limited to an import/DSP/transport candidate, not the upstream
# main server or Gemini SDK. No claims about dynamic imports or real voice.
CORE_ROOTS = frozenset('av backoff cachetools filelock httpx jmespath numpy openai orjson ormsgpack packaging pillow portalocker psutil pyzmq regex requests soxr toml tomli tomli-w tornado websocket-client websockets'.split())
DESKTOP_EXCLUSIONS = frozenset('aiotieba bilibili-api-dev pyncm-async pyautogui pyperclip translatepy'.split())
ENV = dict(implementation_name='cpython', implementation_version='3.11.18', os_name='posix', platform_machine='x86_64', platform_release='24.6.0', platform_system='Darwin', platform_version='', python_full_version='3.11.18', python_version='3.11', platform_python_implementation='CPython', sys_platform='darwin', extra='')
PLATFORMS = list(mac_platforms((15,8), 'x86_64'))
TAGS = list(dict.fromkeys([*cpython_tags((3,11), platforms=PLATFORMS), *compatible_tags((3,11), interpreter='cp311', platforms=PLATFORMS)]))
TAG_RANK = {tag:i for i,tag in enumerate(TAGS)}


def closure(lock, roots):
    by = collections.defaultdict(list)
    for p in lock['package']: by[p['name']].append(p)
    seen = {}; extras = set(); pending = collections.deque(roots)
    while pending:
        edge = pending.popleft()
        if edge.get('marker') and not Marker(edge['marker']).evaluate(ENV): continue
        name = edge['name']
        matches = [p for p in by[name] if (not edge.get('version') or p.get('version') == edge['version']) and (not edge.get('source') or p.get('source') == edge['source'])]
        if len(matches) != 1: raise ValueError(f'ambiguous locked dependency: {name}')
        p = matches[0]
        if name in seen and seen[name] != p: raise ValueError(f'conflicting locked dependency: {name}')
        if name not in seen:
            seen[name] = p; pending.extend(p.get('dependencies', []))
        for extra in edge.get('extra', []):
            if (name,extra) not in extras:
                extras.add((name,extra))
                if extra not in p.get('optional-dependencies', {}): raise ValueError(f'missing locked extra: {name}[{extra}]')
                pending.extend(p['optional-dependencies'][extra])
    return seen


def wheel_for(p):
    candidates=[]
    for w in p.get('wheels', []):
        url=w['url']; parts=urlsplit(url)
        if parts.scheme!='https' or parts.hostname!='files.pythonhosted.org' or parts.username or parts.password or parts.query or parts.fragment: raise ValueError('unexpected wheel origin')
        if not re.fullmatch(r'sha256:[0-9a-f]{64}', w['hash']): raise ValueError('invalid wheel hash')
        name,version,_,tags=parse_wheel_filename(parts.path.rsplit('/',1)[-1])
        if name!=p['name'] or str(version)!=p['version']: raise ValueError('wheel identity mismatch')
        ranks=[TAG_RANK[t] for t in tags if t in TAG_RANK]
        if ranks: candidates.append((min(ranks),url,w))
    return min(candidates, key=lambda a:(a[0],a[1]))[2] if candidates else None


def inventory(lock):
    roots=next(p['dependencies'] for p in lock['package'] if p['name']=='n-e-k-o' and p.get('source')=={'editable':'.'})
    if not CORE_ROOTS <= {d['name'] for d in roots}: raise ValueError('core root missing')
    profiles={}
    for name,edges in [('full-upstream',roots),('reduced-desktop',[d for d in roots if d['name'] not in DESKTOP_EXCLUSIONS]),('voice-core-probe',[d for d in roots if d['name'] in CORE_ROOTS])]:
        packages=[]
        for n,p in sorted(closure(lock,edges).items()):
            w=wheel_for(p) if 'registry' in p['source'] else None
            entry={'name':n,'version':p['version'],'status':'wheel' if w else ('local' if 'path' in p['source'] else 'blocked')}
            if w: entry.update(url=w['url'],hash=w['hash'],size=w.get('size'))
            elif 'path' in p['source']:entry['path']=p['source']['path']
            else: entry['sdist_exists']=bool(p.get('sdist'))
            packages.append(entry)
        profiles[name]={'roots':sorted(d['name'] for d in edges),'packages':packages}
    return {'archive_sha256':MANIFEST['archive_sha256'],'lock_sha256':MANIFEST['files']['uv.lock'],'target':'CPython 3.11.18 / macOS 15.8 / x86_64','profiles':profiles}


def main():
    p=argparse.ArgumentParser(description=__doc__); p.add_argument('archive',type=Path);p.add_argument('output',type=Path);a=p.parse_args()
    verify(a.archive)
    with zipfile.ZipFile(a.archive) as z: raw=z.read(MANIFEST['archive_root']+'uv.lock')
    if hashlib.sha256(raw).hexdigest()!=MANIFEST['files']['uv.lock']: raise ValueError('lock mismatch')
    data=inventory(tomllib.loads(raw.decode()))
    a.output.write_text(json.dumps(data,indent=2,sort_keys=True)+'\n')
    for n,profile in data['profiles'].items():
        entries=profile['packages']; print(n,len(entries),'non-wheel:', ', '.join(x['name'] for x in entries if x['status']!='wheel') or 'none')

if __name__=='__main__':main()
