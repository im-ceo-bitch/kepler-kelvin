"""Do not let a new deployment silently replace the snapshot encryption key."""
import base64, hashlib, json, os, urllib.request
cfg=json.load(open('wrangler.generated.json')); db=next(d['database_id'] for d in cfg['d1_databases'] if d['binding']=='DB')
key=base64.urlsafe_b64decode(os.environ['KELVIN_DATA_KEY']+'=')
if len(key)!=32: raise SystemExit('Invalid data key')
fingerprint=hashlib.sha256(key).hexdigest()
url=f"https://api.cloudflare.com/client/v4/accounts/{os.environ['CLOUDFLARE_ACCOUNT_ID']}/d1/database/{db}/query"
def query(sql,params):
    req=urllib.request.Request(url,data=json.dumps({'sql':sql,'params':params}).encode(),headers={'Authorization':'Bearer '+os.environ['CLOUDFLARE_API_TOKEN'],'Content-Type':'application/json'})
    with urllib.request.urlopen(req,timeout=30) as r: result=json.load(r)
    if not result.get('success') or not result['result'][0].get('success'): raise SystemExit('D1 key guard query failed')
    return result['result'][0]['results']
query('INSERT INTO kelvin_identity_key_guard(id,fingerprint) VALUES(1,?) ON CONFLICT(id) DO NOTHING',[fingerprint])
if query('SELECT fingerprint FROM kelvin_identity_key_guard WHERE id=1',[])[0]['fingerprint']!=fingerprint: raise SystemExit('KELVIN_DATA_KEY changed: restore the original key before deploying')
print('Encryption key fingerprint verified.')
