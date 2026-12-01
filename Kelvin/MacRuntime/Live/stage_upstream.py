"""Verify the exact supplied N.E.K.O. snapshot and stage it without executing code.

Does not install dependencies, start services, change OpenClaw, or modify existing
Kelvin files. A separate reviewed runtime configuration is still required.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import tempfile
import zipfile

HERE=Path(__file__).resolve().parent
MANIFEST=json.loads((HERE/'upstream-source.json').read_text())

def verify(archive):
    with Path(archive).open('rb') as stream:
        h=hashlib.sha256()
        for block in iter(lambda:stream.read(1024*1024),b''):h.update(block)
        if h.hexdigest()!=MANIFEST['archive_sha256']:raise ValueError('Upstream archive digest mismatch')
    with zipfile.ZipFile(archive) as z:
        root=MANIFEST['archive_root']
        for path,digest in MANIFEST['files'].items():
            if hashlib.sha256(z.read(root+path)).hexdigest()!=digest:raise ValueError('Upstream file digest mismatch')
        seen=set();entries=z.infolist()
        if len(entries)>10_000 or sum(e.file_size for e in entries)>800_000_000:raise ValueError('Archive limit exceeded')
        for e in entries:
            n=e.filename
            if not n.startswith(root) or '\\' in n or '\x00' in n:raise ValueError('Invalid archive path')
            if n==root:continue
            rel=n[len(root):].rstrip('/');parts=rel.split('/')
            if not rel or any(p in ('','.','..') for p in parts):raise ValueError('Invalid archive path')
            if stat.S_IFMT(e.external_attr>>16) not in (0,stat.S_IFREG,stat.S_IFDIR):raise ValueError('Unsupported archive type')
            folded=rel.casefold()
            if folded in seen:raise ValueError('Duplicate archive path')
            seen.add(folded)
    return len(entries)

KELVIN_PROMPT = (
    "Ты Kelvin, персональный интеллектуальный помощник. Ты не персонаж игры, не животное "
    "и не изображаешь человеческую биографию. Общайся естественно, спокойно, кратко и точно. "
    "Отвечай на языке пользователя, по умолчанию по-русски. Не перебивай намеренно, учитывай "
    "поправки, не утверждай, что действие выполнено, если нет проверенного результата. "
    "Не проси секреты, не предлагай включать собственные инструменты N.E.K.O. или доступ к файлам. "
    "Поручения выполняются только отдельным подтвержденным механизмом Kelvin/OpenClaw. "
    "Зрение доступно только в явно разрешенной сессии. Не выдавай наблюдения за память Kelvin. "
    "Не утверждай, что помнишь личные данные, которых тебе не предоставили."
)

def seed_kelvin(storage):
    # Schema from upstream config/character_defaults.py and testbench fixture.
    # Not a security boundary. Upstream may augment the prompt or retain messages.
    config=storage/'config';config.mkdir(mode=0o700)
    payload={
        '主人': {'档案名':'User','昵称':'User','性别':'无'},
        '猫娘': {'Kelvin': {'昵称':'Kelvin','性别':'无','_reserved': {
            'voice_id':'','system_prompt':KELVIN_PROMPT,
            'avatar':{'model_type':'live2d','asset_source':'local','asset_source_id':'',
                      'live2d':{'model_path':'yui-lolita/yui-lolita.model3.json'},
                      'vrm':{'model_path':'','animation':None,'idle_animation':[],'lighting':None},
                      'mmd':{'model_path':'','animation':None,'idle_animation':[],'lighting':None}}
        }}},
        '当前猫娘':'Kelvin'
    }
    with (config/'characters.json').open('x',encoding='utf-8') as out:
        json.dump(payload,out,ensure_ascii=False,indent=2)

def stage(archive,destination):
    destination=Path(destination).absolute()
    if destination.exists() or destination.is_symlink():raise ValueError('Destination already exists; nothing overwritten')
    if not destination.parent.is_dir():raise ValueError('Create the isolated parent first')
    verify(archive)
    os.umask(0o077)
    # Same filesystem, atomic rename; no symlink extraction, executable scripts not run.
    with tempfile.TemporaryDirectory(prefix='.kelvin-neko-stage-',dir=destination.parent) as temp:
        target=Path(temp)/'runtime';target.mkdir(mode=0o700)
        code=target/'source';code.mkdir(mode=0o700)
        with zipfile.ZipFile(archive) as z:
            for e in z.infolist():
                rel=e.filename[len(MANIFEST['archive_root']):].rstrip('/')
                if not rel:continue
                dest=code.joinpath(*PurePosixPath(rel).parts)
                if e.is_dir():dest.mkdir(parents=True,exist_ok=True);continue
                dest.parent.mkdir(parents=True,exist_ok=True)
                with z.open(e) as inp,dest.open('xb') as out:shutil.copyfileobj(inp,out)
        for name in ('selected-storage','anchor-storage','isolated-home'):(target/name).mkdir(mode=0o700)
        seed_kelvin(target/'selected-storage')
        (target/'source-pin.json').write_text(json.dumps(MANIFEST,indent=2)+'\n')
        if destination.exists() or destination.is_symlink():raise ValueError('Destination appeared while staging')
        target.rename(destination)
    return destination

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('archive');p.add_argument('--destination');a=p.parse_args()
    if a.destination:print(stage(a.archive,a.destination))
    else:print(f'Verified {verify(a.archive)} upstream archive entries; no files installed.')
