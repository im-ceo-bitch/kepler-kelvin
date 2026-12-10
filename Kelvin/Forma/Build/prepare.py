#!/usr/bin/env python3
"""Bundle only the reviewed upstream avatar into a local, network-denied HTML resource.
Run on a development machine or in the separate preparation workflow, never in a signing build.
"""
import argparse, base64, hashlib, json, pathlib, re, shutil, subprocess, tempfile
ROOT = pathlib.Path(__file__).resolve().parents[1]
UPSTREAM = 'https://github.com/lenML/gbot-ui.git'
FILES = ('src/components/grok-bot/GrokBotAvatarMark.tsx', 'src/components/grok-bot/avatarShapeData.ts', 'src/lib/grok-bot/avatarShapes.ts', 'src/lib/grok-bot/types.ts', 'src/lib/types.ts', 'src/styles/avatar.css', 'LICENSE')

def run(*args, cwd=None):
    subprocess.run(args, cwd=cwd, check=True, timeout=300)

def capture(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True, timeout=60).strip()

def compose(js, css, revision):
    # Escape literal closing tags before computing the CSP hash (HTML parser semantics).
    js = re.sub(r'</script', r'<\\/script', js, flags=re.I)
    css = re.sub(r'</style', r'<\\/style', css, flags=re.I)
    digest = base64.b64encode(hashlib.sha256(js.encode()).digest()).decode()
    policy = f"default-src 'none'; script-src 'sha256-{digest}'; style-src 'unsafe-inline'; connect-src 'none'; img-src 'none'; object-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'"
    return (f'<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">'
            f'<meta name="kelvin-forma-bundle-v1" content="{revision}"><meta http-equiv="Content-Security-Policy" content="{policy}">'
            '<style>html,body,#forma-root{width:100%;height:100%;margin:0;background:transparent;overflow:hidden}'
            '#forma-root{display:grid;place-items:center;touch-action:manipulation}#forma-root svg{width:100%;height:100%;pointer-events:none}</style>'
            f'<style>{css}</style></head><body><div id="forma-root"></div><script>{js}</script></body></html>')

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    group=parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--revision', help='Exact reviewed 40-character upstream Git commit')
    group.add_argument('--source', type=pathlib.Path, help='Clean local Git checkout of the upstream')
    args=parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='kelvin-forma-') as directory:
        work=pathlib.Path(directory)/'upstream'
        if args.revision:
            if not re.fullmatch('[0-9a-fA-F]{40}', args.revision): parser.error('Pass an exact 40-character commit SHA')
            work.mkdir(); run('git','init','-q',cwd=work); run('git','remote','add','origin',UPSTREAM,cwd=work)
            run('git','fetch','--depth=1','origin',args.revision,cwd=work); run('git','checkout','--detach','FETCH_HEAD',cwd=work)
        else:
            source=args.source.resolve()
            if capture('git','status','--porcelain',cwd=source): parser.error('Source checkout must be clean')
            run('git','clone','--no-local','--no-hardlinks',str(source),str(work))
            commit=capture('git','rev-parse','HEAD',cwd=source);run('git','checkout','--detach',commit,cwd=work)
        revision=capture('git','rev-parse','HEAD',cwd=work)
        if not re.fullmatch('[0-9a-f]{40}', revision) or (args.revision and revision != args.revision.lower()): raise SystemExit('Unexpected upstream revision')
        for name in FILES:
            if not (work/name).is_file(): raise SystemExit('Missing upstream avatar file: '+name)
        if 'MIT License' not in (work/'LICENSE').read_text(): raise SystemExit('Review upstream license before bundling')
        package=json.loads((work/'package.json').read_text()); manager=package.get('packageManager','')
        if not re.fullmatch(r'pnpm@\d+\.\d+\.\d+', manager): raise SystemExit('Unsupported upstream package manager')
        # Install the upstream locked versions, skip dependency lifecycle scripts. Use only our build config.
        pnpm=['corepack','pnpm'] if shutil.which('corepack') else ['pnpm']
        run(*pnpm,'install','--frozen-lockfile','--ignore-scripts',cwd=work)
        shutil.copyfile(ROOT/'Build/entry.tsx',work/'kelvin-forma-entry.tsx')
        (work/'kelvin-forma.html').write_text('<!doctype html><div id="forma-root"></div><script type="module" src="/kelvin-forma-entry.tsx"></script>')
        (work/'kelvin-forma-vite.config.mjs').write_text('''import {defineConfig} from 'vite';
export default defineConfig({publicDir:false,esbuild:{jsx:'automatic'},build:{target:'safari16.4',outDir:'kelvin-forma-dist',emptyOutDir:true,cssCodeSplit:false,assetsInlineLimit:0,rollupOptions:{input:'kelvin-forma.html',output:{inlineDynamicImports:true,entryFileNames:'forma.js',assetFileNames:'forma.[ext]'}}}});''')
        run(*pnpm,'exec','vite','build','--config','kelvin-forma-vite.config.mjs',cwd=work)
        dist=work/'kelvin-forma-dist'; js=(dist/'forma.js').read_text(); css=(dist/'forma.css').read_text()
        if 'kelvinFormaUpdate' not in js or 'grok-bot-avatar-mark' not in js or 'grok-bot-avatar-mark' not in css: raise SystemExit('Avatar missing from bundle')
        html=compose(js,css,revision)
        if len(html.encode())>4_000_000: raise SystemExit('Avatar bundle exceeds resource limit')
        output=ROOT/'KelvinFormaResources'; output.mkdir(exist_ok=True)
        notices=[('gbot-ui',work/'LICENSE'),('React',work/'node_modules/react/LICENSE'),('React DOM',work/'node_modules/react-dom/LICENSE')]
        # react-dom also bundles scheduler; preserve its MIT notice if present.
        for scheduler in (work/'node_modules/.pnpm').glob('scheduler@*/node_modules/scheduler/LICENSE'):
            notices.append(('Scheduler',scheduler))
        license_text='\n\n'.join(name+'\n'+path.read_text() for name,path in notices)
        provenance={'repository':UPSTREAM,'commit':revision,'source_sha256':{name:hashlib.sha256((work/name).read_bytes()).hexdigest() for name in FILES},'lock_sha256':hashlib.sha256((work/'pnpm-lock.yaml').read_bytes()).hexdigest(),'html_sha256':hashlib.sha256(html.encode()).hexdigest()}
        for name,value in [('forma.html',html),('THIRD-PARTY-NOTICES.txt',license_text),('provenance.json',json.dumps(provenance,indent=2)+'\n')]:
            temp=output/(name+'.tmp'); temp.write_text(value,encoding='utf-8');temp.replace(output/name)
        print(f'Forma bundle ready: {revision}, {len(html.encode())} bytes')

if __name__=='__main__': main()
