"""Orchestration tests use an explicit fake native verifier, never a live trust source."""
import copy, json, tempfile, unittest
from pathlib import Path
from identity_service import Verifier, Rejected, Unavailable, decode, CHAIN, SNAPSHOT
NOW=1000000
A=dict(chain_id=CHAIN,genesis_hash='a'*64,validator_set_hash='b'*64)
def checkpoint(h): return dict(anchor=A,height=h,block_hash=f'{h:064x}',timestamp_ms=NOW-1000,balance_root='c'*64,identity_root='d'*64)
CONFIG=dict(enabled=True,anchor=A,validators=dict(chain_id=CHAIN,genesis_hash='a'*64,members=[]),minimum_height=1,max_age_ms=120000,max_future_ms=30000,bootstrap_checkpoint=checkpoint(1))
REQ=dict(chain_id=CHAIN,genesis_hash='a'*64,identity_id='e'*64,device_key='f'*64,role='kelvin')
class Fake(Verifier):
    bad=False; badheight=False; wrongkey=False; stale=False; reject_device=False
    def native(self,cp,evidence,snapshot,query):
        if self.bad or (query and self.reject_device): raise Unavailable('mock rejection')
        h=cp['height']+len(evidence)+(1 if self.badheight else 0); n=checkpoint(h) if evidence else copy.deepcopy(cp)
        r=dict(ok=True,checkpoint=n,within_freshness_policy=not self.stale)
        if query: r['result']=dict(query,height=h,enrollment_verified_at_checkpoint=True,device_key='0'*64 if self.wrongkey else query['device_key'])
        return r
class Tests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.path=Path(self.tmp.name)/'cp.json'; self.target=3; self.requests=[]; self.required=True
        self.v=Fake(CONFIG,self.path,'fake',self.fetch,lambda:NOW)
    def tearDown(self): self.tmp.cleanup()
    def fetch(self,method,path,body,limit):
        self.requests.append(path)
        if path==SNAPSHOT: return 200,json.dumps(dict(height=self.target,snapshot='fixture',proof_required=self.required)).encode()
        return 200,b'{"evidence":"fixture"}'
    def test_verified(self):
        r=self.v.verify(REQ); self.assertEqual(r,dict(REQ,active=True,height=3,timestamp_ms=NOW-1000)); self.assertEqual(decode(self.path.read_bytes())['height'],3)
    def test_wrong_network(self):
        with self.assertRaises(Rejected): self.v.verify(dict(REQ,genesis_hash='9'*64))
        self.assertEqual(self.requests,[])
    def test_wrong_role(self):
        with self.assertRaises(Rejected): self.v.verify(dict(REQ,role='wallet'))
    def test_tamper(self):
        self.v.bad=True
        with self.assertRaises(Unavailable): self.v.verify(REQ)
        self.assertEqual(decode(self.path.read_bytes())['height'],1)
    def test_wrong_height(self):
        self.v.badheight=True
        with self.assertRaises(Unavailable): self.v.verify(REQ)
        self.assertEqual(decode(self.path.read_bytes())['height'],1)
    def test_rollback(self):
        self.v.verify(REQ); self.target=2
        with self.assertRaises(Unavailable): self.v.verify(REQ)
        self.assertEqual(decode(self.path.read_bytes())['height'],3)
    def test_wrong_device(self):
        self.v.wrongkey=True
        with self.assertRaises(Unavailable): self.v.verify(REQ)
    def test_stale(self):
        self.v.stale=True
        with self.assertRaises(Unavailable): self.v.verify(REQ)
    def test_inactive(self):
        self.v.reject_device=True
        with self.assertRaises(Unavailable): self.v.verify(REQ)
    def test_untrusted_snapshot(self):
        self.required=False
        with self.assertRaises(Unavailable): self.v.verify(REQ)
    def test_missing_checkpoint_after_initialization(self):
        self.path.unlink()
        with self.assertRaises(ValueError): Fake(CONFIG,self.path,'fake',self.fetch,lambda:NOW)
    def test_resumable(self):
        self.target=70
        with self.assertRaises(Unavailable): self.v.verify(REQ)
        self.assertEqual(decode(self.path.read_bytes())['height'],65)
        self.assertEqual(self.v.verify(REQ)['height'],70)
    def test_conflicting_checkpoint(self):
        with self.assertRaises(Unavailable): self.v.check(dict(checkpoint(1),block_hash='0'*64),checkpoint(1),1)
    def test_duplicates(self):
        with self.assertRaises(ValueError): decode(b'{"height":1,"height":2}')
if __name__=='__main__': unittest.main()
