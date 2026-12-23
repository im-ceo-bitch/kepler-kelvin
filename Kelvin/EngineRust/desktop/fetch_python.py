"""CI only: acquire the exact portable CPython release and verify immutable asset digest.
No runtime downloading or package installation takes place on the customer's Mac.
"""
import hashlib, json, pathlib, re, sys, tarfile, tempfile, urllib.request, urllib.parse
TAG="20261026"
VERSION="3.13.18"
def select_asset(release,arch):
    if arch not in {"x86_64","aarch64"}:raise ValueError("unsupported architecture")
    name=f"cpython-{VERSION}+{TAG}-{arch}-apple-darwin-install_only.tar.gz"
    if release.get("tag_name")!=TAG or release.get("immutable") is not True:raise ValueError("expected immutable pinned release")
    matches=[a for a in release["assets"] if a["name"]==name]
    if len(matches)!=1:raise ValueError("expected exact Python asset")
    a=matches[0];expected=f"https://github.com/astral-sh/python-build-standalone/releases/download/{TAG}/"+name
    if urllib.parse.unquote(a["browser_download_url"])!=expected:raise ValueError("unexpected download origin")
    if not re.fullmatch(r"sha256:[0-9a-f]{64}",a.get("digest","")) or not 0<a["size"]<200*1024*1024:raise ValueError("asset digest/size missing")
    return a
def main():
    arch=sys.argv[1];dest=pathlib.Path(sys.argv[2]);dest.mkdir(mode=0o755)
    request=urllib.request.Request("https://api.github.com/repos/astral-sh/python-build-standalone/releases/tags/"+TAG,headers={"Accept":"application/vnd.github+json","User-Agent":"Kelvin-CI"})
    with urllib.request.urlopen(request,timeout=30) as response:release=json.load(response)
    asset=select_asset(release,arch)
    with tempfile.TemporaryDirectory() as d:
        p=pathlib.Path(d)/"python.tar.gz";h=hashlib.sha256();n=0
        with urllib.request.urlopen(asset["browser_download_url"],timeout=60) as r,p.open("xb") as f:
            for block in iter(lambda:r.read(1024*1024),b""):
                n+=len(block)
                if n>asset["size"]:raise ValueError("asset size exceeded")
                h.update(block);f.write(block)
        if n!=asset["size"] or "sha256:"+h.hexdigest()!=asset["digest"]:raise ValueError("Python asset digest mismatch")
        with tarfile.open(p,"r:gz") as t:
            members=t.getmembers()
            if len(members)>50000 or sum(m.size for m in members)>600*1024*1024:raise ValueError("Python archive limit")
            if any(not m.name.startswith("python/") and m.name!="python" for m in members):raise ValueError("unexpected Python archive root")
            t.extractall(dest,filter="data")
    if not (dest/"python/bin/python3").is_file():raise ValueError("missing portable Python")
    print(f"Bundled CPython {VERSION}, release {TAG}, verified {h.hexdigest()}")
if __name__=="__main__":main()
