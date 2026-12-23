"""Create and read back an encrypted local rollback image; no plaintext staging."""
import os,pathlib,shutil,tempfile,contextlib,re
from release_common import check,Blocked,run,tree_identity,canonical,write_new,load,get_password,digest,private_dir,now
class DiskImage:
    def __init__(self,root):self.root=private_dir(root);self.path=self.root/"legacy-backup.sparsebundle"
    def encrypted(self):
        check(self.path.is_dir() and not self.path.is_symlink(),"Backup image missing")
        r=run(["/usr/bin/hdiutil","isencrypted",self.path],timeout=60)
        check(re.search(rb"(?im)^\s*encrypted:\s*yes\s*$",r.stdout),"Disk image encryption not verified")
    @contextlib.contextmanager
    def mount(self,password,readonly):
        mount=pathlib.Path(tempfile.mkdtemp(prefix="image-mount-",dir=self.root))
        attached=False
        try:
            args=["/usr/bin/hdiutil","attach",self.path,"-stdinpass","-nobrowse","-noautoopen","-mountpoint",mount,"-owners","on"]
            if readonly:args.append("-readonly")
            run(args,timeout=120,input_bytes=password);attached=True
            check(os.path.ismount(mount),"Expected disk image mount is missing")
            yield mount
        finally:
            if attached or os.path.ismount(mount):
                run(["/usr/bin/hdiutil","detach",mount],timeout=120)
            if mount.exists():mount.rmdir()
    def create(self,sources,password):
        check(not self.path.exists(),"Do not overwrite any previous backup image")
        manifests={k:tree_identity(v) for k,v in sources.items()}
        total=sum(v["file_bytes"] for v in manifests.values())
        # Sparse logical capacity includes metadata and generous free-space margin.
        mib=max(256,(total*2)//1048576+256)
        check(shutil.disk_usage(self.root).free>=total+128*1024*1024,"Insufficient space for encrypted backup")
        run(["/usr/bin/hdiutil","create","-type","SPARSEBUNDLE","-size",f"{mib}m","-fs","APFS","-volname","KelvinRollback","-encryption","AES-256","-stdinpass",self.path],timeout=180,input_bytes=password)
        self.encrypted()
        with self.mount(password,False) as m:
            payload=m/"snapshot";payload.mkdir(mode=0o700)
            for name,source in sources.items():
                dest=payload/name
                # ditto preserves macOS metadata and symlinks; no plaintext temporary copy.
                run(["/usr/bin/ditto","--rsrc","--extattr","--acl",source,dest],timeout=3600)
                check(tree_identity(dest)==manifests[name],"Backup content mismatch")
                check(tree_identity(source)==manifests[name],"Legacy source changed during backup")
            write_new(m/"manifest.json",canonical({"version":1,"sources":manifests}).encode())
        receipt=self.verify(password)
        check(receipt["sources"]==manifests)
        return receipt
    def verify(self,password):
        self.encrypted()
        with self.mount(password,True) as m:
            obj=load(m/"manifest.json");check(obj.get("version")==1 and isinstance(obj.get("sources"),dict))
            for name,expected in obj["sources"].items():
                check(re.fullmatch(r"[a-z0-9-]{1,60}",name) and tree_identity(m/"snapshot"/name)==expected,"Readback mismatch")
            return {"encrypted":True,"readback_verified":True,"sources":obj["sources"],"manifest_sha256":digest(obj),"verified_at":now()}
    def restore_copy(self,password,name,dest):
        # Restore to a new directory only; never overwrite active state/queues.
        check(re.fullmatch(r"[a-z0-9-]{1,60}",name) and not dest.exists() and not dest.is_symlink())
        self.encrypted()
        with self.mount(password,True) as m:
            obj=load(m/"manifest.json");expected=obj["sources"][name]
            check(tree_identity(m/"snapshot"/name)==expected)
            run(["/usr/bin/ditto","--rsrc","--extattr","--acl",m/"snapshot"/name,dest],timeout=3600)
            check(tree_identity(dest)==expected,"Restore copy mismatch")
        return {"restored":name,"sha256":expected["sha256"]}
