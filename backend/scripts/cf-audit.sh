#!/usr/bin/env bash
# Read-only Cloudflare audit for Kelvin. Prints only names, IDs and HTTP statuses — never credentials.
set -uo pipefail
A="$CLOUDFLARE_ACCOUNT_ID"; API=https://api.cloudflare.com/client/v4
get() { curl -sS -o "$RUNNER_TEMP/cf.json" -w '%{http_code}' -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" "$API$1"; }
py() { python3 -I -c "import json,sys; d=json.load(open('$RUNNER_TEMP/cf.json')); $1" 2>/dev/null || echo "  (unparseable response)"; }
echo "## Cloudflare audit (read-only)"
s=$(get "/accounts/$A/tokens/verify"); echo "account token verify: HTTP $s"; py "r=d.get('result') or {}; print('  status:', r.get('status'), '| errors:', [e.get('code') for e in d.get('errors',[])])"
if [[ "$s" != 200 ]]; then s=$(get "/user/tokens/verify"); echo "user token verify: HTTP $s"; py "r=d.get('result') or {}; print('  status:', r.get('status'), '| errors:', [e.get('code') for e in d.get('errors',[])])"; fi
s=$(get "/accounts/$A/d1/database?per_page=100"); echo "D1 list: HTTP $s"; py "rs=d.get('result') or []; print('  total:', len(rs)); [print('  kelvin db:', x['name'], x['uuid']) for x in rs if 'kelvin' in x['name']]; print('  errors:', [(e.get('code'),e.get('message')) for e in d.get('errors',[])])"
s=$(get "/accounts/$A/workers/scripts"); echo "Workers list: HTTP $s"; py "rs=d.get('result') or []; print('  total:', len(rs)); [print('  kelvin worker:', x['id'], x.get('modified_on','')) for x in rs if 'kelvin' in x['id']]"
s=$(get "/accounts/$A/workers/domains"); echo "Workers custom domains: HTTP $s"; py "[print('  domain:', x['hostname'], '->', x['service'], x.get('environment','')) for x in (d.get('result') or []) if x['hostname'].endswith('kelvin.ac')]"
s=$(get "/accounts/$A/workers/subdomain"); echo "workers.dev subdomain: HTTP $s"; py "print('  subdomain:', (d.get('result') or {}).get('subdomain'))"
s=$(get "/accounts/$A/workers/scripts/kepler-kelvin-web/deployments"); echo "kepler-kelvin-web deployments: HTTP $s"; py "ds=(d.get('result') or {}).get('deployments') or []; [print('  deployment:', x['id'], x.get('created_on'), [v.get('version_id') for v in x.get('versions',[])]) for x in ds[:3]]"
s=$(get "/accounts/$A/workers/scripts/kelvin-backend/deployments"); echo "kelvin-backend deployments: HTTP $s"; py "ds=(d.get('result') or {}).get('deployments') or []; [print('  deployment:', x['id'], x.get('created_on')) for x in ds[:3]]"
s=$(get "/zones?name=kelvin.ac"); echo "zone kelvin.ac: HTTP $s"; Z=$(python3 -I -c "import json; r=json.load(open('$RUNNER_TEMP/cf.json')).get('result') or []; print(r[0]['id'] if r else '')" 2>/dev/null); py "[print('  zone:', x['name'], x['id'], x['status']) for x in (d.get('result') or [])]"
if [[ -n "$Z" ]]; then s=$(get "/zones/$Z/dns_records?per_page=100"); echo "DNS kelvin.ac: HTTP $s"; py "[print('  dns:', x['type'], x['name'], x.get('proxied'), x['content'] if x['type']=='CNAME' else '') for x in (d.get('result') or [])]"; fi
