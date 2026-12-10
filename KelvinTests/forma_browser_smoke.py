from playwright.sync_api import sync_playwright
from pathlib import Path
r=Path(__file__).resolve().parents[1]/'Kelvin/Forma/KelvinFormaResources/forma.html'
with sync_playwright() as p:
 browser=p.chromium.launch(executable_path='/usr/bin/chromium',headless=True,args=['--no-sandbox'])
 page=browser.new_page(viewport={'width':240,'height':240},has_touch=True,is_mobile=True)
 errors=[]; requests=[]
 page.on('pageerror',lambda e: errors.append(str(e)));page.on('request',lambda r:requests.append(r.url))
 page.set_content(r.read_text()); page.wait_for_function('typeof window.kelvinFormaUpdate === "function"')
 payload=dict(state='idle',size=240,foreground='#0a0a0c',background='#FFFFFF',paused=False,reduced=False,interactive=True,shape='cercle',expression='neutre',skin='encre',preview='')
 def update(**kwargs):
  payload.update(kwargs); assert page.evaluate('(p)=>window.kelvinFormaUpdate(p)',payload)
 svg=page.locator('svg')
 for state in ['idle','thinking','wink','wide','alert','notify','exclaim','sleep','egg','hexagon','play','orbit','burst','comet']:
  update(preview=state);page.wait_for_timeout(120);assert svg.get_attribute('data-state')==state;assert svg.get_attribute('data-animating')=='true';assert svg.locator('mask path').count()>=1
  assert 'NaN' not in svg.inner_html();assert 'Infinity' not in svg.inner_html()
  print(state,'OK')
 update(preview='idle');page.wait_for_timeout(600);a=svg.inner_html();page.wait_for_timeout(250);assert a!=svg.inner_html()
 update(paused=True);a=svg.inner_html();page.wait_for_timeout(150);assert a==svg.inner_html()
 update(paused=False,reduced=True);a=svg.inner_html();page.wait_for_timeout(150);assert a==svg.inner_html()
 update(reduced=False,preview='idle',skin='ambre');assert svg.locator('g[mask] rect').get_attribute('fill')=='#f0b429'
 for shape in ['cercle','galet','squircle','capsule','triangle','hexagone','nuage','goutte']: update(shape=shape)
 for expression in ['neutre','attentif','surpris','excite','heureux','hilare','colere','triste','effraye','mefiant','confus','curieux','fier','timide','blase','somnolent']:update(expression=expression)
 assert not page.evaluate('(p)=>window.kelvinFormaUpdate({...p,shape:"invalid"})',payload)
 assert not page.evaluate('(p)=>window.kelvinFormaUpdate({...p,foreground:"url(https://example.com)"})',payload)
 update(shape='cercle',expression='neutre',skin='encre',preview='idle');page.wait_for_timeout(500)
 page.dispatch_event('#forma-root','pointerdown',{'pointerId':1,'pointerType':'touch','clientX':190,'clientY':40});page.wait_for_timeout(300);page.dispatch_event('#forma-root','pointerup',{'pointerId':1,'pointerType':'touch'})
 assert svg.count()==1;assert not errors,errors;assert not requests,requests
 print('PASS: 14 states, 8 shapes, 16 expressions, palette, pause, reduced motion, touch, no network or browser errors')
 browser.close()
