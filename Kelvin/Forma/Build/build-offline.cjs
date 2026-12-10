/* Kelvin's small, dependency-free SVG host. Original geometry, frame functions,
 * effect body and JSX are compiled from the checked-in upstream source. */
'use strict';
const fs = require('node:fs'), path = require('node:path'), crypto = require('node:crypto');
const cp = require('node:child_process');
let ts;
try { ts = require('typescript'); } catch { ts = require(path.join(cp.execFileSync('npm',['root','-g'],{encoding:'utf8'}).trim(),'typescript')); }
const root = path.resolve(__dirname,'..'), upstream = path.join(root,'Upstream');
const source = n => fs.readFileSync(path.join(upstream,n),'utf8');
const names = ['src/lib/grok-bot/avatarShapes.ts','src/components/grok-bot/avatarShapeData.ts','src/components/grok-bot/GrokBotAvatarMark.tsx','src/styles/avatar.css','LICENSE'];
const digest = v => crypto.createHash('sha256').update(v).digest('hex');
const hashes = Object.fromEntries(names.map(n=>[n,digest(fs.readFileSync(path.join(upstream,n)))]));
const lock=JSON.parse(source('source-lock.json'));
if(JSON.stringify(hashes)!==JSON.stringify(lock.source_sha256)) throw Error('Upstream files changed: review source lock');
function compile(s,name) {
  const out=ts.transpileModule(s,{fileName:name,reportDiagnostics:true,compilerOptions:{target:ts.ScriptTarget.ES2020,module:ts.ModuleKind.CommonJS,jsx:ts.JsxEmit.React,jsxFactory:'svgNode',removeComments:false}});
  if(out.diagnostics.some(d=>d.category===ts.DiagnosticCategory.Error)) throw Error(ts.formatDiagnosticsWithColorAndContext(out.diagnostics,{getCanonicalFileName:n=>n,getCurrentDirectory:()=>process.cwd(),getNewLine:()=> '\n'}));
  return out.outputText;
}
let avatar=source(names[2]);
// Only replace React-specific lifecycle plumbing. Keep original code for frame math,
// pointer smoothing, blink, geometry, visibility, SVG tree and CSS. Fail on source drift.
function once(before,after){if(avatar.split(before).length!==2)throw Error('Unexpected upstream structure: '+before);avatar=avatar.replace(before,after);}
once('import { useEffect, useId, useRef } from "react";','');
once('  const svgRef = useRef<SVGSVGElement>(null);',`  let effect: (() => (() => void) | undefined) | undefined;
  const useRef = <T,>(initial: T | null) => ({ current: initial });
  const useId = () => "kelvin-forma";
  const useEffect = (setup: () => (() => void) | undefined, _deps: unknown[]) => { effect = setup; };
  const svgRef = useRef<SVGSVGElement>(null);`);
once('  return (\n    <svg','  const svg = (\n    <svg');
once('    </svg>\n  );\n}', '    </svg>\n  );\n  return { svg, start: () => effect?.() };\n}');
// Touch devices can use upstream pointer math within the local interactive avatar.
// The original desktop-only check is deliberately removed; the host bounds pointer
// events and clears the gaze on pointer release/cancel.
once('      && !coarsePointer?.matches;', '      ;');
once('      window.addEventListener("pointermove", handlePointerMove, { passive: true });', '      window.addEventListener("pointermove", handlePointerMove, { passive: true });\n      window.addEventListener("pointerup", handlePointerLeave);\n      window.addEventListener("pointercancel", handlePointerLeave);');
once('        window.removeEventListener("pointermove", handlePointerMove);','        window.removeEventListener("pointermove", handlePointerMove);\n        window.removeEventListener("pointerup", handlePointerLeave);\n        window.removeEventListener("pointercancel", handlePointerLeave);');
const modules = [compile(source(names[0]),names[0]),compile(source(names[1]),names[1]),compile(avatar,names[2])];
const runtime=fs.readFileSync(path.join(__dirname,'offline-host.js'),'utf8');
const js = `(()=>{\n'use strict';\n${runtime}\nconst modules = {};\nfunction define(id,f){const exports={};f(exports, name=>{if(!Object.hasOwn(modules,name))throw Error('Unknown local module');return modules[name];});modules[id]=exports;}\n`+modules.map((code,i)=>`define(${JSON.stringify(['../../lib/grok-bot/avatarShapes','./avatarShapeData','avatar'][i])},(exports,require)=>{\n${code}\n});`).join('\n')+`\ninstallForma(modules.avatar.GrokBotAvatarMark);\n})();`;
const css=source(names[3]);
const safeJS=js.replace(/<\/script/gi,'<\\/script'), safeCSS=css.replace(/<\/style/gi,'<\\/style');
const cspHash=crypto.createHash('sha256').update(safeJS).digest('base64');
const csp=`default-src 'none'; script-src 'sha256-${cspHash}'; style-src 'unsafe-inline'; connect-src 'none'; img-src 'none'; object-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'`;
const html=`<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="kelvin-forma-bundle-v1" content="${lock.commit}"><meta http-equiv="Content-Security-Policy" content="${csp}"><style>html,body,#forma-root{width:100%;height:100%;margin:0;background:transparent;overflow:hidden}#forma-root{display:grid;place-items:center;touch-action:manipulation}#forma-root svg{width:100%;height:100%;pointer-events:none}</style><style>${safeCSS}</style></head><body><div id="forma-root"></div><script>${safeJS}</script></body></html>`;
const dest=path.join(root,'KelvinFormaResources');fs.mkdirSync(dest,{recursive:true});
fs.writeFileSync(path.join(dest,'forma.html'),html);
fs.writeFileSync(path.join(dest,'THIRD-PARTY-NOTICES.txt'),'gbot-ui — lenML (MIT)\n\n'+source('LICENSE'));
fs.writeFileSync(path.join(dest,'provenance.json'),JSON.stringify({...lock,renderer:'upstream SVG / frame functions with Kelvin DOM lifecycle adapter',typescript:ts.version,html_sha256:digest(html)},null,2)+'\n');
console.log('Offline Forma generated:',Buffer.byteLength(html),'bytes');
