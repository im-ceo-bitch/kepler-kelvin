#!/usr/bin/env python3
"""Compile unchanged Bloub math to a self-contained, network-denied SVG host."""
import base64, hashlib, json, re, subprocess, tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
SOURCE=ROOT/'Upstream/Bloub'
REV='b4bb3c1b5f93c7b87a2e8d620f667c4093d97749'
def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()
def compose(js,css,revision):
    js=re.sub(r'</script',r'<\\/script',js,flags=re.I)
    digest=base64.b64encode(hashlib.sha256(js.encode()).digest()).decode()
    policy=f"default-src 'none'; script-src 'sha256-{digest}'; style-src 'unsafe-inline'; connect-src 'none'; img-src 'none'; object-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'"
    return f'<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="kelvin-forma-bundle-v1" content="{revision}"><meta http-equiv="Content-Security-Policy" content="{policy}"><style>html,body,#forma-root{{width:100%;height:100%;margin:0;background:transparent;overflow:hidden}}#forma-root{{touch-action:manipulation}}svg{{width:100%;height:100%;display:block;pointer-events:none}}{css}</style></head><body><div id="forma-root"></div><script>{js}</script></body></html>'
def main():
    with tempfile.TemporaryDirectory() as d:
        work=Path(d); out=work/'out'; src=SOURCE/'src'
        files=sorted(p for p in (src/'bot').glob('*.ts') if not p.name.endswith('.test.ts'))+[src/'ui/gaze.ts']
        cfg={'compilerOptions':{'target':'ES2020','module':'CommonJS','strict':True,'skipLibCheck':True,'rootDir':str(src),'outDir':str(out),'baseUrl':str(src),'paths':{'@/*':['*']}},'files':[str(p) for p in files]}
        (work/'tsconfig.json').write_text(json.dumps(cfg));subprocess.run(['tsc','-p',str(work/'tsconfig.json')],check=True)
        mods=[]
        for p in sorted(out.rglob('*.js')):
            name=p.relative_to(out).with_suffix('').as_posix();mods.append(json.dumps(name)+':function(require,module,exports){\n'+p.read_text()+'\n}')
        mods.append('"host":function(require,module,exports){\n'+(ROOT/'Build/host.js').read_text()+'\n}')
        js='(function(){const modules={'+','.join(mods)+'};const cache={};function load(id){if(cache[id])return cache[id].exports;const m={exports:{}};cache[id]=m;modules[id](name=>{let parts=name.startsWith("@/")?name.slice(2).split("/"):id.split("/").slice(0,-1).concat(name.split("/"));let out=[];for(const p of parts){if(p==="..")out.pop();else if(p!=="."&&p)out.push(p)}return load(out.join("/"))},m,m.exports);return m.exports}load("host")})();'
        res=ROOT/'KelvinFormaResources';res.mkdir(exist_ok=True);html=res/'forma.html';html.write_text(compose(js,'',REV));(res/'THIRD-PARTY-NOTICES.txt').write_text((SOURCE/'LICENSE').read_text());(res/'provenance.json').write_text(json.dumps({'revision':REV,'html_sha256':sha(html),'source_sha256':{p.relative_to(ROOT/'Upstream').as_posix():sha(p) for p in sorted(SOURCE.rglob('*')) if p.is_file()}},indent=2)+'\n')
if __name__=='__main__':main()
