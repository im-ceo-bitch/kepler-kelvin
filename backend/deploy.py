"""Resolve existing Worker D1 safely; never create/retarget automatically."""
import json, os, urllib.request, pathlib, re
account=os.environ['CLOUDFLARE_ACCOUNT_ID']; token=os.environ['CLOUDFLARE_API_TOKEN']; requested=os.getenv('KELVIN_D1_DATABASE_ID','').strip()
if not re.fullmatch('[a-fA-F0-9]{32}',account): raise SystemExit('Invalid Cloudflare account ID')
def api(path):
    req=urllib.request.Request('https://api.cloudflare.com/client/v4/accounts/'+account+path,headers={'Authorization':'Bearer '+token})
    with urllib.request.urlopen(req,timeout=30) as response: data=json.load(response)
    if not data.get('success'): raise SystemExit('Cloudflare API request failed')
    return data['result']
settings=api('/workers/scripts/kelvin-backend/settings'); bindings=settings.get('bindings',[])
d1={b['name']:b.get('id') or b.get('database_id') for b in bindings if b.get('type')=='d1'}
if requested:
    if d1 and requested not in d1.values(): raise SystemExit('Explicit database differs from existing Worker D1; refusing retarget')
    dbid=requested
elif 'DB' in d1: dbid=d1['DB']
elif len(d1)==1: dbid=next(iter(d1.values()))
else: raise SystemExit('No unambiguous D1 binding. Set KELVIN_D1_DATABASE_ID to the verified Kelvin database UUID.')
if not dbid or not re.fullmatch(r'[a-fA-F0-9-]{36}',dbid): raise SystemExit('Invalid D1 UUID')
db=api('/d1/database/'+dbid)
# Refuse removal of unrelated resource bindings. Existing plain vars/secrets preserved via keep_vars.
unsupported=[b['name'] for b in bindings if b.get('type') not in ('d1','plain_text','json','secret_text')]
if unsupported: raise SystemExit('Existing non-D1 bindings require reviewed migration: '+', '.join(unsupported))
all_d1=dict(d1); all_d1['DB']=dbid
if 'DB' in d1 and d1['DB']!=dbid: raise SystemExit('DB binding conflict')
config={'name':'kelvin-backend','main':'src/index.mjs','compatibility_date':'2025-12-01','keep_vars':True,'d1_databases':[{'binding':name,'database_id':ident,'database_name':api('/d1/database/'+ident)['name'] if ident!=dbid else db['name'],'migrations_dir':'migrations','migrations_table':'kelvin_identity_migrations'} for name,ident in all_d1.items()]}
pathlib.Path('wrangler.generated.json').write_text(json.dumps(config,indent=2))
print('Verified existing kelvin-backend and database:',db['name'])
