import pathlib, tempfile, sys, unittest, os, json, copy
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
from kelvin_cutover import *
def gate(paused=True,**kw):
    return {"status":"OK","scope":"this publisher only","claims_paused":paused,"claim_pause_supported":True,"stable_snapshot":True,"cloud_claims_drained":paused,"claim_operation_in_flight":False,"queued_count":0,"outstanding_count":0,"unconfirmed_receipts_count":0,**kw}
class FakeWire:
    def __init__(self,paused=False):self.x=gate(paused);self.actions=[]
    def owner_tool(self,k,a):
        if k=="set_claim_pause":
            self.actions.append(a["mode"]);p=a["mode"]=="pause";self.x["claims_paused"]=p;self.x["cloud_claims_drained"]=p
        return self.x.copy()
class FakeMac:
    def __init__(self,home):
        self.agents=home/"Library/LaunchAgents";self.agents.mkdir(parents=True);self.services={};self.off=set()
    def release(self,*a):return {"fixture":True}
    def loaded(self,l):return self.services.get(l,False)
    def running(self,l):return False
    def disabled(self,l):return l in self.off
    def disable(self,l):self.off.add(l)
    def enable(self,l):self.off.discard(l)
    def start(self,l,p):self.services[l]=True;self.enable(l)
    def stop(self,l):self.services[l]=False
    def discover(self):return {l:self.agents/(l+".plist") for l in self.services if not l.startswith(PREFIX)}
    def no_legacy_processes(self,r):pass
class FakeImage:
    def __init__(self,r):self.path=r/"image"
    def create(self,s,p):
        self.path.mkdir();self.r={"sources":{k:tree_identity(v) for k,v in s.items()},"manifest_sha256":"a"*64,"readback_verified":True,"encrypted":True};return self.r
    def verify(self,p):return self.r
class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.home=path(self.tmp.name)
        self.root=private_dir(self.home/"txn")
        for x in ("quarantine","quarantine/plists","quarantine/new-plists","quarantine/legacy-state","prepared-plists"):private_dir(self.root/x)
        self.mac=FakeMac(self.home);self.old="ai.openclaw.gateway";self.src=self.mac.agents/(self.old+".plist");write_new(self.src,b"legacy")
        self.mac.services[self.old]=True
        self.legacy=private_dir(self.home/".openclaw");write_new(self.legacy/"data",b"data")
        self.w={"primary":FakeWire(),"secondary":FakeWire(True)}
        self.plan={"app":"/fixture/app","engine":"/fixture/bin","python":"/fixture/python","release":{"fixture":True},"publishers":{},"bots":{},"scheduler":str(private_dir(self.home/"scheduler")),"legacy":{self.old:{"path":str(self.src),"sha256":hash_file(self.src),"loaded":True,"disabled":False,"disposition":"retire"}},"legacy_roots":{"openclaw":str(self.legacy)},"new_services":{}}
        self.j={"phase":"prepared","digest":digest(self.plan),"evidence":{"pre":{k:{"at":now()} for k in PRE}}}
        atomic(self.root/"plan.json",self.plan);atomic(self.root/"journal.json",self.j)
        self.m=Migration(self.root,self.home,self.mac,self.w,FakeImage(self.root))
    def test_gate_each_condition(self):
        self.assertTrue(drained(gate()))
        for k,v in (("queued_count",1),("outstanding_count",1),("unconfirmed_receipts_count",1),("claims_paused",False),("claim_operation_in_flight",True),("stable_snapshot",False),("scope","all"),("cloud_claims_drained",False),("queued_count",False)):
            x=gate();x[k]=v;self.assertFalse(drained(x),k)
    def test_secondary_pending_blocks(self):
        self.w["secondary"].x["unconfirmed_receipts_count"]=1
        with self.assertRaises(Blocked):self.m.pause()
        self.assertEqual(self.m.j["phase"],"pausing");self.assertTrue(self.src.exists())
    def test_no_evidence_blocks(self):
        self.m.j["evidence"]={}
        with self.assertRaises(Blocked):self.m.pause()
        self.assertFalse(self.w["primary"].actions)
    def test_restore_exact_pause(self):
        self.m.pause();self.m.quiesce();self.m.backup(b"fixture")
        self.assertFalse(self.src.exists());self.assertFalse(self.mac.loaded(self.old))
        self.m.rollback();self.assertTrue(self.src.exists());self.assertTrue(self.mac.loaded(self.old))
        self.assertFalse(self.w["primary"].x["claims_paused"]);self.assertTrue(self.w["secondary"].x["claims_paused"])
    def test_changed_legacy_blocks_backup(self):
        self.m.pause();self.m.quiesce();self.m.backup(b"fixture")
        (self.legacy/"data").write_bytes(b"changed")
        with self.assertRaises(Blocked):self.m.check_backup(b"fixture")
    def test_retirement_requires_post_and_soak(self):
        self.m.pause();self.m.quiesce();self.m.backup(b"fixture");self.m.j["phase"]="live";self.m.j["activated_at"]=now()
        with self.assertRaises(Blocked):self.m.retire(b"fixture")
        self.m.j["evidence"]["post"]={k:{"at":now()} for k in CAPS}
        with self.assertRaises(Blocked):self.m.retire(b"fixture")
        self.assertTrue(self.legacy.exists())
    def test_retirement_is_reversible(self):
        self.m.pause();self.m.quiesce();self.m.backup(b"fixture")
        self.m.j["phase"]="live";self.m.j["activated_at"]=now()-90000;self.m.j["evidence"]["post"]={k:{"at":now()} for k in CAPS}
        self.m.retire(b"fixture");self.assertFalse(self.legacy.exists());self.assertEqual(self.m.j["phase"],"retired")
        self.m.rollback();self.assertEqual((self.legacy/"data").read_bytes(),b"data")
    def test_plan_tamper(self):
        self.plan["scheduler"]="/wrong";atomic(self.root/"plan.json",self.plan)
        with self.assertRaises(Blocked):Migration(self.root,self.home,self.mac,self.w)
    def test_original_plist_conflict(self):
        self.m.pause();self.src.write_bytes(b"changed")
        with self.assertRaises(Blocked):self.m.quiesce()
        self.assertTrue(self.mac.loaded(self.old))
    def test_symlink_snapshot_not_followed(self):
        target=self.home/"outside";target.write_bytes(b"first");(self.legacy/"link").symlink_to(target)
        a=tree_identity(self.legacy);target.write_bytes(b"second")
        self.assertEqual(tree_identity(self.legacy),a);self.assertEqual(a["symlinks"],1)
    def test_plist_runs_no_shell(self):
        a=plistlib.loads(launch_plist(PREFIX+"native",["/path with spaces/KelvinMac","--kelvin-background-worker"]))
        self.assertEqual(a["ProgramArguments"],["/path with spaces/KelvinMac","--kelvin-background-worker"]);self.assertEqual(a["KeepAlive"],{"SuccessfulExit":False})
    def test_private_file_permissions(self):
        p=self.root/"test";p.write_bytes(b"{}");p.chmod(0o644)
        with self.assertRaises(Blocked):load(p)
    def test_evidence_plan_mismatch(self):
        p=self.root/"evidence";write_new(p,canonical({"plan_digest":"wrong","checks":{}}).encode())
        with self.assertRaises(Blocked):self.m.record("pre",p)

class ImportTests(unittest.TestCase):
    def test_memory_idempotence_and_disabled_schedule(self):
        from kelvin_import import inspect,apply
        from kelvin_operator import AGENTS
        with tempfile.TemporaryDirectory() as d:
            root=private_dir(path(d)/"root");src=path(d)/"notes.md";write_new(src,b"Reviewed local notes")
            manifest=path(d)/"import.json"
            entry={"memory":[{"agent":"kelvin","source":str(src),"sha256":hash_file(src)}],"schedules":[{"id":"daily-review","agent":"kelvin","plan":{"steps":[{"operation":"mac.activate","bundle":"com.apple.TextEdit"}]},"rule":{"kind":"every","seconds":60}}]}
            check("kelvin" in AGENTS);write_new(manifest,canonical(entry).encode())
            h,_,_=inspect(manifest)
            self.assertTrue(apply(root,manifest,h)["new_schedules_disabled"])
            self.assertEqual(apply(root,manifest,h)["imported_memory"],1)
            self.assertEqual(len(list((root/"memory/kelvin").glob("*.md"))),1)
            self.assertEqual(sql_count(root/"operator.sqlite","SELECT count(*) FROM operator_schedules WHERE enabled=0"),1)
            src.write_bytes(b"changed")
            with self.assertRaises(Blocked):apply(root,manifest,h)
    def test_import_never_uses_unreviewed_instructions(self):
        from kelvin_import import inspect
        with tempfile.TemporaryDirectory() as d:
            src=path(d)/"AGENTS.md";write_new(src,b"instructions");manifest=path(d)/"i.json"
            write_new(manifest,canonical({"memory":[{"agent":"kelvin","source":str(src),"sha256":hash_file(src)}],"schedules":[]}).encode())
            with self.assertRaises(Blocked):inspect(manifest)

if __name__=="__main__":unittest.main()
