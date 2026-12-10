// Kelvin adapter: mirrors the SVG layer order in upstream BloubBot.vue.
const {BotEngine}=require('./bot/engine'), {RAYON:R,DEMI_VIEWBOX:VB}=require('./bot/repere');
const {SHAPE_BY_ID,COLOR_BY_ID,mixHex}=require('./bot/skins');
const {EXPRESSION_BY_ID}=require('./bot/expressions');
const {STATE_BY_ID,POSES}=require('./bot/states');
const {NOTIF_BLUE}=require('./bot/decor');
const {lookTarget}=require('./ui/gaze');
const root=document.getElementById('forma-root');
const engine=new BotEngine(R,'idle',SHAPE_BY_ID.get('cercle').radii,EXPRESSION_BY_ID.get('neutre'));
const states={idle:'idle',thinking:'thinking',working:'orbit',listening:'wide',speaking:'play',done:'wink',alert:'exclaim'};
let payload={state:'idle',foreground:'#0a0a0c',background:'#ffffff',paused:true,reduced:false,interactive:false,shape:'cercle',expression:'neutre',skin:'encre',preview:''};
let clock=0,last=0,raf=0,state='idle',stateStart=0;
const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');svg.setAttribute('viewBox',`${-VB} ${-VB} ${2*VB} ${2*VB}`);root.append(svg);
function draw(){const f=engine.sample(payload.reduced?stateStart+POSES[state]:clock), ink=payload.skin==='encre'?payload.foreground:(COLOR_BY_ID.get(payload.skin)?.hex||payload.foreground), paper=payload.background;
const path=(d,extra='')=>`<path d="${d}" ${extra}/>`;
const circle=(d,extra='')=>`<circle cx="${d.x}" cy="${d.y}" r="${d.r}" ${extra}/>`;
const dots=f.dots.map(d=>{const fill=d.color??(d.depth===undefined?ink:mixHex(paper,ink,d.depth));const a=`fill="${fill}" opacity="${d.opacity}"`;return d.d?path(d.d,`${a} transform="translate(${d.x} ${d.y}) rotate(${d.rot??0}) scale(${R})"`):circle(d,a)}).join('');
const gradients=f.arcs.map(a=>`<linearGradient id="arc-${a.id}" gradientUnits="userSpaceOnUse" x1="${a.grad.x1}" y1="${a.grad.y1}" x2="${a.grad.x2}" y2="${a.grad.y2}">${a.grad.stops.map((c,i)=>`<stop offset="${i/(a.grad.stops.length-1)}" stop-color="${c}"/>`).join('')}</linearGradient>`).join('');
const arcs=side=>`<g fill="none" stroke-linecap="round">${f.arcs.map(a=>path(a[side],`stroke="url(#arc-${a.id})" stroke-width="${a.width}" opacity="${a.opacity}"`)).join('')}</g>`;
svg.innerHTML=`<defs><mask id="body-mask" maskUnits="userSpaceOnUse" x="${-VB}" y="${-VB}" width="${2*VB}" height="${2*VB}">${path(f.bodyPath,'fill="#fff"')}${f.eyes.map(e=>path(e.d,`transform="${e.matrix}" opacity="${e.alpha}" fill="#000"`)).join('')}${f.notch?circle(f.notch,'fill="#000"'):''}</mask>${gradients}</defs>${arcs('back')}${f.dotsBehind?dots:''}<g opacity="${f.bodyAlpha}">${path(f.bodyPath,`fill="${paper}"`)}<g mask="url(#body-mask)"><rect x="${-VB}" y="${-VB}" width="${2*VB}" height="${2*VB}" fill="${ink}"/></g></g>${f.dotsBehind?'':dots}${f.notif?circle(f.notif,`fill="${NOTIF_BLUE}"`):''}${arcs('front')}`;
svg.dataset.state=state;svg.dataset.animating=String(!payload.paused&&!payload.reduced);
}
function tick(ms){raf=0;if(payload.paused||payload.reduced)return;clock+=last?Math.min((ms-last)/1000,.064):0;last=ms;draw();raf=requestAnimationFrame(tick)}
function loop(){if(payload.paused||payload.reduced){if(raf)cancelAnimationFrame(raf);raf=0;last=0}else if(!raf){last=0;raf=requestAnimationFrame(tick)}}
window.kelvinFormaUpdate=function(p){if(!p||!Object.hasOwn(states,p.state)||!/^#[0-9a-f]{6}$/i.test(p.foreground)||!/^#[0-9a-f]{6}$/i.test(p.background))return false;
const next={...payload,...p};const target=STATE_BY_ID.has(next.preview)?next.preview:states[next.state];
if(!SHAPE_BY_ID.has(next.shape)||!EXPRESSION_BY_ID.has(next.expression)||!COLOR_BY_ID.has(next.skin))return false;
if(target!==state){state=target;stateStart=clock;engine.setState(state,clock)}
if(next.shape!==payload.shape)engine.setShape(SHAPE_BY_ID.get(next.shape).radii,clock);
if(next.expression!==payload.expression)engine.setExpression(EXPRESSION_BY_ID.get(next.expression),clock);
if(!next.interactive&&payload.interactive)engine.setLook(null,clock);
payload=next;draw();loop();return true};
function aim(e){if(!payload.interactive||payload.reduced||payload.paused||!STATE_BY_ID.get(state)?.baseFace)return;const b=root.getBoundingClientRect();if(!b.width||!b.height)return;const clamp=n=>Math.max(-1,Math.min(1,n));engine.setLook(lookTarget({nx:clamp((e.clientX-b.left-b.width/2)/(b.width/2)),ny:clamp((e.clientY-b.top-b.height/2)/(b.height/2)),tour:1,pointer:true}),clock)}
root.addEventListener('pointerdown',e=>{if(payload.interactive){try{root.setPointerCapture(e.pointerId)}catch{}aim(e)}});root.addEventListener('pointermove',aim);for(const event of ['pointerup','pointercancel','pointerleave'])root.addEventListener(event,()=>engine.setLook(null,clock));draw();
