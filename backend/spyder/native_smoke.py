"""Use actual signed repository fixture to test the compiled executable, not mock data."""
import json, subprocess, sys
from pathlib import Path
base=Path(__file__).resolve().parents[2]
f=json.loads((base/'Kelvin/SpyderIdentityKit/LightNode/chain/test-vectors/messenger-light-v1.json').read_text())
host=dict(anchor=f['anchor'],validators=f['validators'],local_checkpoint=None,now_ms=12,max_age_ms=5,max_future_ms=1,min_height=2,query=None)
def run(evidence):
    req=dict(trusted=host,proof=dict(evidence=evidence,snapshot=None))
    p=subprocess.run([sys.argv[1]],input=json.dumps(req).encode(),capture_output=True,check=True,timeout=20)
    return json.loads(p.stdout)
valid=run(f['evidence']); assert valid['ok'] is True and valid['checkpoint']['height']==2
invalid=run(list(reversed(f['evidence']))); assert invalid['ok'] is False and 'checkpoint' not in invalid
print('Real native executable: valid certificate and reordered evidence rejection passed')
