// Host adapter only. The actual shape, expressions and animation are imported unchanged.
import React from 'react';
import {createRoot} from 'react-dom/client';
import {flushSync} from 'react-dom';
import {GrokBotAvatarMark} from './src/components/grok-bot/GrokBotAvatarMark';
import './src/styles/avatar.css';
import type {AvatarState} from './src/components/grok-bot/GrokBotAvatarMark';

type Payload = {state: AvatarState; size: number; foreground: string; background: string; paused: boolean; reduced: boolean; interactive: boolean};
const states = new Set<AvatarState>(['idle','thinking','working','listening','speaking','done','alert']);
const root = createRoot(document.getElementById('forma-root')!);
const color = /^#[0-9a-fA-F]{6}$/;
let current: Payload | undefined;
let touch = false;
function paint() {
  if (!current) return false;
  const p = current;
  flushSync(() => root.render(<GrokBotAvatarMark shape="circle" state={touch && p.state === 'idle' ? 'listening' : p.state}
    size={p.size} seed={41} foreground={p.foreground} background={p.background}
    paused={p.paused} motion={p.reduced ? 'reduced' : 'auto'} followPointer={p.interactive}/>));
  return !!document.querySelector('#forma-root svg');
}
const api = window as Window & {kelvinFormaUpdate?: (p: Payload) => boolean};
api.kelvinFormaUpdate = (p) => {
  if (!p || !states.has(p.state) || !Number.isInteger(p.size) || p.size < 1 || p.size > 512 || !color.test(p.foreground) || !color.test(p.background) ||
      typeof p.paused !== 'boolean' || typeof p.reduced !== 'boolean' || typeof p.interactive !== 'boolean') return false;
  current = p;
  if (p.paused || !p.interactive || p.state !== 'idle') touch = false;
  return paint();
};
const element = document.getElementById('forma-root')!;
element.addEventListener('pointerdown', e => {
  if (!current?.interactive || current.paused || current.state !== 'idle') return;
  touch = true;
  try { element.setPointerCapture(e.pointerId); } catch { /* native scroll may cancel the pointer */ }
  paint();
});
function release() { if (touch) { touch = false; paint(); } }
for (const event of ['pointerup','pointercancel','lostpointercapture']) element.addEventListener(event, release);
window.addEventListener('blur', release);
