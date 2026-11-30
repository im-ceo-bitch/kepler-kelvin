// Guards against deploying a placeholder instead of the real kelvin.ac site.
import {test} from 'node:test'; import assert from 'node:assert/strict'; import {readFileSync, existsSync} from 'node:fs';
const built = new URL('../public/index.html', import.meta.url);
test('real site is built from backend/website', () => {
  assert.ok(existsSync(built), 'run: node website/build.mjs');
  const html = readFileSync(built, 'utf8');
  const css = readFileSync(new URL('../website/src/style.css', import.meta.url), 'utf8');
  const js = readFileSync(new URL('../website/src/engine.js', import.meta.url), 'utf8');
  assert.ok(html.length > 30000, 'site too small — placeholder?');
  assert.ok(html.includes(css) && html.includes(js), 'site must embed website/src style.css and engine.js');
  assert.equal((html.match(/data-scene/g) || []).length >= 7, true, 'expected the 7 scenes of the official site');
  assert.ok(!html.includes('Проверить API Health'), 'placeholder page detected');
});
