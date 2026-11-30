// Writes wrangler.ci.jsonc for CI. Refuses anything that is not the Kelvin production target.
import {readFileSync, writeFileSync} from 'node:fs';
const [dbId, attachSite] = [process.env.KELVIN_D1_DATABASE_ID || '', process.env.ATTACH_SITE_DOMAIN === 'true'];
const strip = s => s.replace(/^\s*\/\/.*$/gm, '');
const c = JSON.parse(strip(readFileSync(new URL('../wrangler.jsonc', import.meta.url), 'utf8')));
if (c.name !== 'kelvin-backend') throw Error('Refusing: worker name must be kelvin-backend');
if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(dbId) || /^[0-]+$/.test(dbId)) throw Error('Refusing: KELVIN_D1_DATABASE_ID is missing, malformed or a zero placeholder');
const db = c.d1_databases.find(d => d.binding === 'DB');
if (!db || db.database_name !== 'kelvin-control-plane') throw Error('Refusing: DB binding must target kelvin-control-plane');
db.database_id = dbId;
const allowed = new Set(['api.kelvin.ac', 'kelvin.ac']);
c.routes = [{pattern: 'api.kelvin.ac', custom_domain: true}, ...(attachSite ? [{pattern: 'kelvin.ac', custom_domain: true}] : [])];
if (c.routes.some(r => !allowed.has(r.pattern) || r.custom_domain !== true)) throw Error('Refusing: unexpected route');
writeFileSync(new URL('../wrangler.ci.jsonc', import.meta.url), JSON.stringify(c, null, 2));
console.log(`Config ready: worker=${c.name} db=kelvin-control-plane routes=${c.routes.map(r => r.pattern).join(',')}`);
