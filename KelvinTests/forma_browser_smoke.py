from playwright.sync_api import sync_playwright
from pathlib import Path
r=Path(__file__).resolve().parents[1]/'Kelvin/Forma/KelvinFormaResources/forma.html'
with sync_playwright() as p:
 browser=p.chromium.launch(executable_path='/usr/bin/chromium',headless=True,args=['--no-sandbox'])
 page=browser.new_page(viewport={'width':128,'height':128},has_touch=True,is_mobile=True)
 errors=[]; requests=[]
 page.on('pageerror',lambda e: errors.append(str(e)));page.on('request',lambda r:requests.append(r.url))
 page.set_content(r.read_text()); page.wait_for_function('typeof window.kelvinFormaUpdate === "function"')
 payload=dict(state='idle',size=128,foreground='#242424',background='#FFFFFF',paused=False,reduced=False,interactive=True)
 def update(**kwargs):
  payload.update(kwargs); assert page.evaluate('(p)=>window.kelvinFormaUpdate(p)',payload)
 def attr(selector,attr):return page.locator(selector).get_attribute(attr)
 body='.grok-bot-avatar-mark__body'; svg='svg.grok-bot-avatar-mark'; eye='.grok-bot-avatar-mark__eye'
 for state in ['idle','thinking','working','listening','speaking','done','alert']:
  update(state=state); page.wait_for_timeout(200); assert attr(svg,'data-state')==state
  assert attr(svg,'data-animating')=='true';a=attr(body,'transform');page.wait_for_timeout(150);b=attr(body,'transform');assert a!=b,(state,a,b)
  assert page.locator(svg).count()==1
  print(state,'original motion OK')
 update(state='idle',paused=True);a=attr(body,'transform');page.wait_for_timeout(200);assert a==attr(body,'transform');assert attr(svg,'data-animating')=='false'
 update(paused=False,reduced=True);a=attr(body,'transform');page.wait_for_timeout(200);assert a==attr(body,'transform');assert attr(svg,'data-animating')=='false'
 update(reduced=False,foreground='#CF63CE',background='#111111');assert page.locator('.grok-bot-avatar-mark__head').evaluate('(e)=>getComputedStyle(e).fill')=='rgb(207, 99, 206)'
 page.dispatch_event('#forma-root','pointerdown',{'pointerId':1,'pointerType':'touch','clientX':100,'clientY':50});assert attr(svg,'data-state')=='listening'
 page.dispatch_event('#forma-root','pointermove',{'pointerId':1,'pointerType':'touch','clientX':110,'clientY':20});page.wait_for_timeout(400)
 print('touch gaze',page.locator(eye).first.get_attribute('transform'))
 page.dispatch_event('#forma-root','pointerup',{'pointerId':1,'pointerType':'touch'});assert attr(svg,'data-state')=='idle'
 assert not page.evaluate('(p)=>window.kelvinFormaUpdate({...p,state:"invalid"})',payload)
 assert not page.evaluate('(p)=>window.kelvinFormaUpdate({...p,foreground:"url(https://example.com)"})',payload)
 update(interactive=False);page.dispatch_event('#forma-root','pointerdown',{'pointerId':2});assert attr(svg,'data-state')=='idle'
 for i in range(30):update(state=['idle','thinking','done'][i%3]);assert page.locator(svg).count()==1
 update(state='idle',size=128,foreground='#242424',background='#FFFFFF');page.wait_for_timeout(200)
 update(size=38);page.set_viewport_size({'width':38,'height':38});assert page.locator(svg).bounding_box()['width']==38
 assert not errors, errors;assert not requests,requests
 print('PASS: 7 states, pause/resume, reduced motion, accent, touch, input validation, 30 transitions, zero requests/errors')
 browser.close()
