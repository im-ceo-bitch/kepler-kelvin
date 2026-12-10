// Used by the transpiled upstream JSX. This is a narrow SVG element factory,
// not a general React runtime or a replacement for the avatar animations.
function svgNode(tag, props, ...children) {
  const node = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const [key,value] of Object.entries(props || {})) {
    if (value == null) continue;
    if (key === 'ref') { value.current = node; continue; }
    if (key === 'style') { for (const [k,v] of Object.entries(value)) node.style.setProperty(k,String(v)); continue; }
    if (key === 'xmlns') continue;
    const attr = ({className:'class',stopColor:'stop-color',stopOpacity:'stop-opacity'})[key] || key;
    node.setAttribute(attr,String(value));
  }
  for (const child of children.flat(Infinity)) {
    if (child instanceof Node) node.appendChild(child);
    else if (child != null && typeof child !== 'boolean') node.appendChild(document.createTextNode(String(child)));
  }
  return node;
}
function installForma(mount) {
  const root=document.getElementById('forma-root');
  const states=new Set(['idle','thinking','working','listening','speaking','done','alert']);
  const color=/^#[0-9a-fA-F]{6}$/;
  let current=null, touch=false, pointerId=null, cleanup=null, previousKey='';
  function paint() {
    if (!current) return false;
    const p=current;
    const props={shape:'circle', state:touch && p.state==='idle'?'listening':p.state,size:p.size,seed:41,foreground:p.foreground,background:p.background,paused:p.paused,motion:p.reduced?'reduced':'auto',followPointer:p.interactive && !p.paused};
    const key=JSON.stringify(props);
    if (key===previousKey && root.firstElementChild) return true;
    cleanup?.(); cleanup=null; previousKey='';
    const result=mount(props);
    root.replaceChildren(result.svg);
    cleanup=result.start(); previousKey=key;
    return result.svg.namespaceURI==='http://www.w3.org/2000/svg';
  }
  window.kelvinFormaUpdate = p => {
    if (!p || !states.has(p.state) || !Number.isInteger(p.size) || p.size<1 || p.size>512 || typeof p.foreground!=='string' || typeof p.background!=='string' || !color.test(p.foreground) || !color.test(p.background) || typeof p.paused!=='boolean' || typeof p.reduced!=='boolean' || typeof p.interactive!=='boolean') return false;
    current={state:p.state,size:p.size,foreground:p.foreground,background:p.background,paused:p.paused,reduced:p.reduced,interactive:p.interactive};
    if (p.paused || !p.interactive || p.state!=='idle') {touch=false;pointerId=null;}
    return paint();
  };
  root.addEventListener('pointerdown',e=>{
    if (!current?.interactive || current.paused || current.state!=='idle' || pointerId!==null) return;
    touch=true; pointerId=e.pointerId;
    try {root.setPointerCapture(e.pointerId);} catch {}
    paint();
  });
  function release(e){if(touch && (!e || e.pointerId===undefined || pointerId===e.pointerId)){touch=false;pointerId=null;paint();}}
  for(const event of ['pointerup','pointercancel','lostpointercapture'])root.addEventListener(event,release);
  window.addEventListener('blur',release);
  window.addEventListener('pagehide',()=>{cleanup?.();cleanup=null;previousKey='';});
  window.addEventListener('pageshow',()=>{if(current)paint();});
}
