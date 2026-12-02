import {useEffect,useRef} from "react";
import type {GrokBotAvatarMarkProps} from "./GrokBotAvatarMark";
type Bot={destroy():void;setState(s:string):void;setShape(s:string):void;setColor(s:string):void};
const shapes:Record<string,string>={grok:"circle",blob:"blob",pebble:"pebble",squircle:"squircle",tablet:"pill",wedge:"triangle",hex:"hexagon",cloud:"cloud",teardrop:"drop",circle:"circle",square:"squircle",triangle:"triangle",hexagon:"hexagon"};
export function KelvinCharacter({shape="circle",state="idle",size=36,foreground="#171717",className,motion="auto",paused=false,followPointer=true}:GrokBotAvatarMarkProps){
 const ref=useRef<HTMLSpanElement>(null),bot=useRef<Bot|null>(null);const mode=motion==="off"||paused;
 useEffect(()=>{const el=ref.current;const ctor=(window as unknown as {GrokBot?:new(el:HTMLElement,opts:object)=>Bot}).GrokBot;if(!el||!ctor)return;const color=foreground.startsWith("#")?foreground:"#171717";const instance=new ctor(el,{shape:shapes[shape]||"circle",color,size,followPointer:followPointer&&!mode,state:"idle",still:mode});bot.current=instance;return()=>{instance.destroy();bot.current=null;};},[size,mode,followPointer]);
 useEffect(()=>{bot.current?.setShape(shapes[shape]||"circle");bot.current?.setColor(foreground.startsWith("#")?foreground:"#171717");bot.current?.setState(mode?"sleeping":({thinking:"typing",speaking:"done",working:"working",listening:"listening",done:"done",alert:"alert",idle:"idle"}[state]||"idle"));},[shape,state,foreground,mode]);
 return <span ref={ref} className={className} style={{display:"inline-block",width:size,height:size}} aria-hidden="true"/>;
}
