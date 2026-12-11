"""Capture gallery tiles from the shipped original Bloub renderer, no drawing or external assets."""
from pathlib import Path
from playwright.sync_api import sync_playwright
root = Path(__file__).resolve().parents[1] / 'KelvinFormaResources'
shapes = 'cercle galet squircle capsule triangle hexagone nuage goutte'.split()
colors = 'encre brun rouge orange ambre vert turquoise bleu violet rose gris creme'.split()
expressions = 'neutre attentif surpris excite heureux hilare colere triste effraye mefiant confus curieux fier timide blase somnolent'.split()
out = root / 'Thumbnails'
out.mkdir(exist_ok=True)
with sync_playwright() as p:
    browser = p.chromium.launch(executable_path='/usr/bin/chromium', args=['--no-sandbox'])
    page = browser.new_page(viewport={'width': 144, 'height': 144}, device_scale_factor=1)
    page.set_content((root / 'forma.html').read_text())
    for mode, ink, paper in [('light', '#0a0a0c', '#ffffff'), ('dark', '#f1efe9', '#000000')]:
        base = dict(state='idle', size=144, foreground=ink, background=paper, paused=True, reduced=True, interactive=False, shape='cercle', skin='encre', expression='neutre', preview='idle')
        def capture(key, **kwargs):
            assert page.evaluate('(p)=>window.kelvinFormaUpdate(p)', {**base, **kwargs})
            page.screenshot(path=str(out / f'{key}-{mode}.png'), omit_background=True, animations='disabled')
        for shape in shapes:
            for skin in colors:
                capture(f'shape-{shape}-{skin}', shape=shape, skin=skin)
        for expr in expressions:
            capture(f'expression-{expr}', expression=expr)
    browser.close()
print(f'{len(list(out.glob("*.png")))} original engine snapshots')
