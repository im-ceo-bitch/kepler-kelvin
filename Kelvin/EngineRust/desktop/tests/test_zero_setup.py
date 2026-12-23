import json, pathlib, sys, tempfile, unittest, uuid
from unittest.mock import Mock
from hashlib import sha256
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import desktop_setup as z
import fetch_python as f

class ZeroSetup(unittest.TestCase):
    def setUp(self):
        self.t=tempfile.TemporaryDirectory()
        self.home=pathlib.Path(self.t.name).resolve()
        self.addCleanup(self.t.cleanup)
    def private(self,p,obj):
        p.write_text(json.dumps(obj));p.chmod(0o600);return p
    def release(self):
        name=f"cpython-{f.VERSION}+{f.TAG}-x86_64-apple-darwin-install_only.tar.gz"
        return {"tag_name":f.TAG,"immutable":True,"assets":[{"name":name,"browser_download_url":f"https://github.com/astral-sh/python-build-standalone/releases/download/{f.TAG}/{name}","digest":"sha256:"+"a"*64,"size":1024}]}
    def test_pin_verified_asset(self):
        d=self.release();self.assertEqual(f.select_asset(d,"x86_64")["size"],1024)
        for field,value in (("digest","sha1:123"),("browser_download_url","https://example.org/payload"),("size",0)):
            d=self.release();d["assets"][0][field]=value
            with self.assertRaises(ValueError):f.select_asset(d,"x86_64")
        d=self.release();d["immutable"]=False
        with self.assertRaises(ValueError):f.select_asset(d,"x86_64")
        with self.assertRaises(ValueError):f.select_asset(self.release(),"aarch64")
    def test_password_boundary(self):
        self.assertEqual(z.validate_password("fixture-only-123"),b"fixture-only-123\0")
        for p in ("short","twelve-chars\n","a"*257,None):
            with self.assertRaises(z.Blocked):z.validate_password(p)
    def test_publisher_copy_allowlist(self):
        root=z.private_dir(self.home/"out")
        src=self.private(self.home/"device.json",{"origin":"https://fixture.invalid","site_bearer":"fixture-token-123","device_id":str(uuid.uuid4()),"device_key":"a"*64,"extra":"must not copy"})
        dst,origin=z.copy_publisher(str(src),root,"kelvin-connect",self.home)
        self.assertEqual(origin,"https://fixture.invalid")
        self.assertNotIn("extra",z.load(pathlib.Path(dst)))
        self.assertEqual(pathlib.Path(dst).stat().st_mode & 0o777,0o600)
        with self.assertRaises(FileExistsError):z.copy_publisher(str(src),root,"kelvin-connect",self.home)
    def test_no_unknown_fields_or_weak_bot(self):
        root=z.private_dir(self.home/"bot")
        with self.assertRaises(z.Blocked):z.bot_config({"token":"short","owner":"1234","agent":"kelvin"},"primary",root)
        with self.assertRaises(z.Blocked):z.bot_config({"token":"12345:"+"a"*32,"owner":"1234","agent":"kelvin","shell":"true"},"primary",root)
        b=z.bot_config({"token":"12345:"+"a"*32,"owner":"1234","agent":"kelvin"},"primary",root)
        self.assertEqual(b["bot_id"],12345);self.assertNotIn("token",b)
        self.assertEqual((root/"telegram-token").stat().st_mode & 0o777,0o600)
    def test_pointer_tamper(self):
        zero=z.private_dir(self.home/"zero");base=z.private_dir(self.home/"migration")
        self.assertIsNone(z.ptr(zero,base))
        self.private(zero/"active.json",{"transaction":str(self.home/"other")})
        with self.assertRaises(z.Blocked):z.ptr(zero,base)
    def test_actions_are_typed_and_bound(self):
        m=Mock();m.j={"digest":"current"};m.status.return_value={"phase":"paused"}
        for cmd,d in (("pause","wrong"),("arbitrary command","current")):
            with self.assertRaises(z.Blocked):z.action(m,{"command":cmd,"plan_digest":d,"password":""})
        m.pause.assert_not_called()
        z.action(m,{"command":"pause","plan_digest":"current","password":""})
        m.pause.assert_called_once_with()
    def test_operator_config_cannot_overwrite(self):
        device=str(uuid.uuid4())
        a=self.private(self.home/"first.json",{"version":1})
        b=self.private(self.home/"second.json",{"version":1,"unexpected":True})
        self.assertTrue(z.setup_operator({"device":device,"config":str(a)},self.home)["configured"])
        with self.assertRaises(z.Blocked):z.setup_operator({"device":device,"config":str(b)},self.home)
    def test_schedule_enable_requires_digest(self):
        device=str(uuid.uuid4());root=z.native_root(self.home,device);q=z.Schedules(root)
        i=str(uuid.uuid4())
        q.db.execute("INSERT INTO operator_schedules VALUES(?,?,?,?,?,0)",(i,"kelvin",'[]','{"kind":"every","seconds":60}',0))
        r=z.schedules({"device":device,"id":i},self.home,"schedule-review")
        with self.assertRaises(z.Blocked):z.schedules({"device":device,"id":i,"digest":"bad"},self.home,"schedule-enable")
        self.assertTrue(z.schedules({"device":device,"id":i,"digest":r["digest"]},self.home,"schedule-enable")["enabled"])
        self.assertFalse(z.schedules({"device":device,"id":i},self.home,"schedule-disable")["enabled"])
    def test_bundle_app_path(self):
        original=z.BIN
        try:
            z.BIN=self.home/"KelvinMac.app/Contents/Resources/KelvinRuntime/bin"
            self.assertEqual(z.app_path(),self.home/"KelvinMac.app")
        finally:z.BIN=original
if __name__=="__main__":unittest.main()
