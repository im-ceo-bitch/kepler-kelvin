// Builds the official kelvin.ac site (imported unchanged from im-ceo-bitch/kepler-kelvin-web)
// into backend/public/index.html, which the kelvin-backend Worker serves as static assets.
import {readFile,writeFile,mkdir} from 'node:fs/promises';
const root=new URL('./',import.meta.url),get=p=>readFile(new URL(p,root),'utf8');
const [html,css,js]=await Promise.all([get('src/index.html'),get('src/style.css'),get('src/engine.js')]);
const out=new URL('../public/',root);
await mkdir(out,{recursive:true});
await writeFile(new URL('index.html',out),html.replace('/*__CSS__*/',()=>css).replace('/*__JS__*/',()=>js));
console.log('Built backend/public/index.html');
