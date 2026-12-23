"""Private local migration utilities; no production mutation on import."""
import contextlib, hashlib, json, os, pathlib, re, stat, subprocess, tempfile, time, fcntl
class Blocked(Exception): pass
def check(ok,message="Migration blocked"):
    if not ok: raise Blocked(message)
def now(): return int(time.time())
def canonical(x): return json.dumps(x,ensure_ascii=False,sort_keys=True,separators=(",",":"),allow_nan=False)
def digest(x): return hashlib.sha256(canonical(x).encode()).hexdigest()
def private_dir(p,create=True):
    p=pathlib.Path(p).expanduser();check(p.is_absolute() and p.resolve()==p,"Use a canonical absolute directory")
    if create:p.mkdir(parents=True,exist_ok=True,mode=0o700)
    s=p.lstat();check(stat.S_ISDIR(s.st_mode) and s.st_uid==os.getuid() and not s.st_mode&0o077,"Private directory required");return p
def private_read(p,cap=2*1024*1024):
    p=pathlib.Path(p);check(p.is_absolute() and p.resolve()==p)
    fd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
    with os.fdopen(fd,"rb") as f:
        s=os.fstat(f.fileno());check(stat.S_ISREG(s.st_mode) and s.st_uid==os.getuid() and not s.st_mode&0o077 and s.st_size<=cap,"Private regular file required")
        b=f.read(cap+1);check(len(b)<=cap);return b
def load(p):return json.loads(private_read(p))
def fsync_dir(p):
    fd=os.open(p,os.O_RDONLY)
    try:os.fsync(fd)
    finally:os.close(fd)
def write_new(p,b):
    p=pathlib.Path(p);fd=os.open(p,os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"wb") as f:f.write(b);f.flush();os.fsync(f.fileno())
    fsync_dir(p.parent)
def atomic(p,obj):
    p=pathlib.Path(p);check(not p.is_symlink())
    fd,tmp=tempfile.mkstemp(prefix=".write-",dir=p.parent)
    try:
        with os.fdopen(fd,"wb") as f:f.write(canonical(obj).encode());f.flush();os.fsync(f.fileno())
        os.replace(tmp,p);fsync_dir(p.parent)
    finally:
        if os.path.lexists(tmp):os.unlink(tmp)
@contextlib.contextmanager
def lock(root):
    p=root/"migration.lock";f=os.open(p,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    try:
        st=os.fstat(f);check(stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and not st.st_mode&0o077)
        fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB);yield
    finally:os.close(f)
def owned(p,home,kind=None):
    p=pathlib.Path(p);home=pathlib.Path(home)
    check(p.is_absolute() and p.resolve()==p and p!=home and p.is_relative_to(home),"Exact owned path inside home required")
    s=p.lstat();check(s.st_uid==os.getuid() and not s.st_mode&0o022,"Path must be owned and not writable by others")
    check(kind is None or (kind=="dir" and stat.S_ISDIR(s.st_mode)) or (kind=="file" and stat.S_ISREG(s.st_mode)))
    return p
def hash_file(p):
    h=hashlib.sha256();fd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
    with os.fdopen(fd,"rb") as f:
        a=os.fstat(f.fileno());check(stat.S_ISREG(a.st_mode),"Regular file required")
        for b in iter(lambda:f.read(1024*1024),b""):h.update(b)
        b=os.fstat(f.fileno());check((a.st_dev,a.st_ino,a.st_size,a.st_mtime_ns)==(b.st_dev,b.st_ino,b.st_size,b.st_mtime_ns),"Source changed while hashing")
    return h.hexdigest()
def tree_identity(root):
    """Hash contents, relative names, modes and link destinations without following links."""
    root=pathlib.Path(root);check(root.is_absolute() and root.resolve()==root and root.is_dir(),"Directory required")
    h=hashlib.sha256();count=0;size=0;links=0
    def walk(p,rel):
        nonlocal count,size,links
        s=p.lstat();mode=stat.S_IMODE(s.st_mode);count+=1
        check(count<=500000,"Backup inventory too large")
        if stat.S_ISLNK(s.st_mode):
            links+=1;entry=[rel,"symlink",os.readlink(p)]
        elif stat.S_ISDIR(s.st_mode):
            entry=[rel,"directory",mode]
        elif stat.S_ISREG(s.st_mode):
            size+=s.st_size;entry=[rel,"file",mode,s.st_size,hash_file(p)]
        else:raise Blocked("Special file in snapshot; review locally")
        h.update(canonical(entry).encode()+b"\n")
        if stat.S_ISDIR(s.st_mode):
            for child in sorted(p.iterdir(),key=lambda x:x.name):walk(child,rel+"/"+child.name)
    walk(root,".")
    return {"sha256":h.hexdigest(),"entries":count,"file_bytes":size,"symlinks":links}
def run(args,timeout=30,input_bytes=None,allow_failure=False):
    r=subprocess.run([str(v) for v in args],input=input_bytes,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout,check=False)
    if not allow_failure:check(r.returncode==0,"Local command failed; inspect securely")
    return r
def get_password(prompt):
    import getpass,sys
    check(sys.stdin.isatty(),"Encrypted backup password must be entered locally in a terminal")
    v=getpass.getpass(prompt);check(len(v)>=12 and "\x00" not in v and "\n" not in v,"Use a backup passphrase of at least 12 characters")
    return v.encode()+b"\0"
