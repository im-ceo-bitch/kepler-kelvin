from pathlib import Path
from playwright.sync_api import sync_playwright
import json
p=Path(__file__).resolve().parents[1]/'public/index.html'
results=[]
with sync_playwright() as w:
 browser=w.chromium.launch(executable_path='/usr/bin/chromium',headless=True,args=['--no-sandbox','--enable-unsafe-swiftshader','--use-gl=angle','--use-angle=swiftshader'])
 for label,width,height in [('desktop',1440,900),('iphone11-size',414,896),('iphone13mini-size',375,812)]:
  page=browser.new_page(viewport={'width':width,'height':height},color_scheme='dark',device_scale_factor=1)
  errors=[];page.on('pageerror',lambda e: errors.append(str(e)))
  page.set_content(p.read_text(),wait_until="load");page.wait_for_timeout(1300)
  assert page.locator('.hero h1').is_visible();assert page.locator('section[data-scene]').count()==7
  assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
  webgl=page.locator('.ambient').evaluate("e=>e.classList.contains('webgl')")
  page.screenshot(path=f'/mnt/data/kelvin-{label}.png')
  page.locator('#hero-forma').click(force=True);assert page.locator('#hero-forma').get_attribute('data-emotion')=='happy'
  page.locator('#play').click();assert page.locator('#tour-stop').is_visible();page.keyboard.press('Escape');assert page.locator('#tour-stop').count()==0
  page.locator('#theme').click();page.locator('#theme').click();assert page.locator('html').get_attribute('data-theme')=='light'
  page.locator('#theme').click();assert page.locator('html').get_attribute('data-theme')=='dark'
  page.locator('#task-run').scroll_into_view_if_needed();page.locator('#task-run').click();page.wait_for_function("document.querySelector('#task-percent').textContent==='100%'");assert page.locator('#task-steps .done').count()==4
  page.locator('.emotion-controls [data-emotion=thinking]').click();assert page.locator('#lab-forma').get_attribute('data-emotion')=='thinking'
  page.locator('#motion-toggle').click();assert page.locator('html').evaluate("e=>e.classList.contains('reduce-motion')")
  page.evaluate('window.scrollTo(0,0)');page.wait_for_timeout(400)
  if label=='desktop':page.screenshot(path='/mnt/data/kelvin-fullpage.png',full_page=True)
  assert not errors,errors
  results.append({'viewport':label,'width':width,'height':height,'webgl':webgl,'interaction_tests':'passed','page_errors':errors})
  page.close()
 browser.close()
print(json.dumps(results,indent=2))
