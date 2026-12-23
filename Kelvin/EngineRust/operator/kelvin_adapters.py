"""Typed local adapters. No account login flow, no shell interpolation, no remote command strings."""
import concurrent.futures, hashlib, json, os, pathlib, queue, re, shutil, signal, stat, subprocess, tempfile, threading, time, uuid
import urllib.request, urllib.error, ssl
from urllib.parse import urlsplit

class AdapterError(Exception):pass
def check(v,msg="adapter denied"):
    if not v:raise AdapterError(msg)
def stable(v):return json.dumps(v,sort_keys=True,separators=(",",":"),ensure_ascii=False,allow_nan=False)
def sha(v):return hashlib.sha256(stable(v).encode()).hexdigest()
def file_sha(p):
    h=hashlib.sha256()
    with p.open("rb") as f:
        for b in iter(lambda:f.read(65536),b""):h.update(b)
    return h.hexdigest()
HOME=pathlib.Path.home().resolve()
PATH=":".join(str(p) for p in (HOME/".local/bin",HOME/".local/node/bin",HOME/".cargo/bin",pathlib.Path("/usr/local/bin"),pathlib.Path("/opt/homebrew/bin"),pathlib.Path("/usr/bin"),pathlib.Path("/bin")))
def env():return {"HOME":str(HOME),"PATH":PATH,"LANG":"en_US.UTF-8","NO_COLOR":"1"}
def inside(p,kind="file"):
    p=pathlib.Path(p);check(p.is_absolute() and p.resolve()==p and p!=HOME and p.is_relative_to(HOME) and ".openclaw" not in p.parts)
    m=p.stat();check(m.st_uid==os.getuid() and not m.st_mode&0o022)
    check(p.is_file() if kind=="file" else p.is_dir());return p
def credential(p):
    p=inside(p);fd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW)
    with os.fdopen(fd,"rb") as f:
        st=os.fstat(f.fileno());check(stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and not st.st_mode&0o077 and st.st_size<=16384)
        b=f.read(16385).decode().strip()
    check(bool(b) and "\n" not in b and "\r" not in b);return b
def executable(name):
    p=shutil.which(name,path=PATH);check(p, "missing local executable");return p
def proc(args,cwd,timeout=120,input_text=None):
    # Drain pipes concurrently to bound memory. Kill the process group on timeout.
    check(isinstance(args,list) and all(isinstance(a,str) for a in args))
    p=subprocess.Popen(args,cwd=cwd,env=env(),start_new_session=True,stdin=subprocess.PIPE if input_text is not None else subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    buffers=[bytearray(),bytearray()];over=[False,False]
    def drain(f,k):
        while True:
            data=f.read(8192)
            if not data:break
            room=max(0,2*1024*1024-len(buffers[k]));buffers[k].extend(data[:room]);over[k]|=len(data)>room
    th=[threading.Thread(target=drain,args=(f,k),daemon=True) for k,f in enumerate((p.stdout,p.stderr))]
    for t in th:t.start()
    try:
        if input_text is not None:
            def feed():
                try:p.stdin.write(input_text.encode());p.stdin.close()
                except OSError:pass
            threading.Thread(target=feed,daemon=True).start()
        status=p.wait(timeout=timeout)
    except BaseException:
        try:os.killpg(p.pid,signal.SIGKILL)
        except ProcessLookupError:pass
        p.wait();raise AdapterError("process uncertain")
    finally:
        try:os.killpg(p.pid,signal.SIGKILL)
        except ProcessLookupError:pass
        for t in th:t.join(2)
    check(not any(over) and all(not t.is_alive() for t in th) and status==0,"process failed or output limit")
    return buffers[0].decode(errors="replace")
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**k):raise AdapterError("redirect denied")
def http_json(url,body,headers=None,timeout=30):
    u=urlsplit(url);check((u.scheme=="https" and u.hostname and not u.username and not u.password) or (u.scheme=="http" and u.hostname=="127.0.0.1" and not u.username and not u.password))
    req=urllib.request.Request(url,data=stable(body).encode(),headers={"Content-Type":"application/json","Accept":"application/json",**(headers or {})},method="POST")
    try:
        # The private portable interpreter includes a reviewed CA bundle. No insecure
        # TLS setting and no ambient proxy or redirect is allowed.
        try:
            import certifi
            context=ssl.create_default_context(cafile=certifi.where())
        except ImportError:
            context=ssl.create_default_context()
        with urllib.request.build_opener(NoRedirect(),urllib.request.ProxyHandler({}),urllib.request.HTTPSHandler(context=context)).open(req,timeout=timeout) as r:
            b=r.read(2*1024*1024+1);check(len(b)<=2*1024*1024);return json.loads(b)
    except (urllib.error.URLError,TimeoutError,ValueError):raise AdapterError("HTTP unavailable or ambiguous")
class MCP:
    """Legacy MCP initialize + tools/list + tools/call; stdio or streamable HTTP JSON/SSE.
    Exact schema identity is checked immediately before invocation; no server sampling/elicitation.
    """
    def __init__(self,c,root):self.c=c;self.root=root;self.n=0;self.p=None;self.session=None;self.version="2025-11-25";self.deadline=time.monotonic()+110
    def __enter__(self):
        try:
            t=self.c.get("transport")
            if t=="stdio":
                cmd=inside(self.c["executable"]);check(file_sha(cmd)==self.c["sha256"] and os.access(cmd,os.X_OK))
                argv=self.c.get("args",[]);check(isinstance(argv,list) and all(isinstance(x,str) for x in argv))
                e=env()
                for k,v in self.c.get("env_files",{}).items():
                    check(re.fullmatch(r"[A-Z][A-Z0-9_]{0,63}",k) and k not in {"PATH","HOME","PYTHONPATH","DYLD_INSERT_LIBRARIES","LD_PRELOAD"})
                    e[k]=credential(v)
                self.p=subprocess.Popen([str(cmd),*argv],cwd=self.root,env=e,start_new_session=True,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
                self.q=queue.Queue(maxsize=64)
                def reader():
                    try:
                        while True:
                            line=self.p.stdout.readline(2*1024*1024+1)
                            self.q.put(line,timeout=1)
                            if not line or len(line)>2*1024*1024:break
                    except (OSError,queue.Full):pass
                threading.Thread(target=reader,daemon=True).start()
            else:check(t=="http")
            init=self.rpc("initialize",{"protocolVersion":self.version,"capabilities":{},"clientInfo":{"name":"kelvin","version":"1.0.0"}})
            self.version=init.get("protocolVersion");check(self.version in ("2024-11-05","2025-03-26","2025-06-18","2025-11-25"))
            check(isinstance(init.get("capabilities",{}).get("tools"),dict))
            self.rpc("notifications/initialized",{},False);return self
        except BaseException:self.__exit__(None,None,None);raise
    def __exit__(self,*_):
        if self.p:
            try:os.killpg(self.p.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            self.p.wait(timeout=5)
            if self.p.stdin:self.p.stdin.close()
            if self.p.stdout:self.p.stdout.close()
    def rpc(self,method,params,reply=True):
        self.n+=1;i=self.n;v={"jsonrpc":"2.0","method":method,"params":params}
        if reply:v["id"]=i
        check(time.monotonic()<self.deadline)
        if self.p:
            self.p.stdin.write(stable(v).encode()+b"\n");self.p.stdin.flush()
            if not reply:return None
            for _ in range(64):
                line=self.q.get(timeout=max(0.01,min(25,self.deadline-time.monotonic())))
                check(line and len(line)<=2*1024*1024)
                r=json.loads(line)
                if r.get("id")==i and "method" not in r:break
                check("id" not in r and isinstance(r.get("method"),str),"server request denied")
            else:raise AdapterError("MCP message limit")
        else:
            u=urlsplit(self.c["url"]);check(u.scheme=="https" and u.hostname and not u.username and not u.password and not u.fragment)
            headers={"Content-Type":"application/json","Accept":"application/json, text/event-stream","MCP-Protocol-Version":self.version}
            if self.session:headers["Mcp-Session-Id"]=self.session
            if self.c.get("bearer_file"):headers["Authorization"]="Bearer "+credential(self.c["bearer_file"])
            req=urllib.request.Request(self.c["url"],data=stable(v).encode(),headers=headers,method="POST")
            with urllib.request.build_opener(NoRedirect(),urllib.request.ProxyHandler({})).open(req,timeout=25) as q:
                sid=q.headers.get("Mcp-Session-Id")
                if sid:check(len(sid)<=256 and (not self.session or self.session==sid));self.session=sid
                if not reply:check(q.status in (200,202,204));return
                if "text/event-stream" in q.headers.get("Content-Type",""):
                    chunks=[];size=0
                    while time.monotonic()<self.deadline:
                        line=q.readline(2*1024*1024+1);size+=len(line);check(line and size<=2*1024*1024)
                        if line.startswith(b"data:"):chunks.append(line[5:].strip())
                        if not line.strip() and chunks:
                            r=json.loads(b"\n".join(chunks));chunks=[]
                            if r.get("id")==i and "method" not in r:break
                            check("id" not in r,"MCP server request denied")
                    else:raise AdapterError("MCP response timed out")
                else:
                    b=q.read(2*1024*1024+1);check(len(b)<=2*1024*1024);r=json.loads(b)
        check(r.get("jsonrpc")=="2.0" and r.get("id")==i and "error" not in r and isinstance(r.get("result"),dict))
        return r["result"]
    def tools(self):
        result={};cursor=None
        for _ in range(10):
            r=self.rpc("tools/list",{"cursor":cursor} if cursor else {})
            check(isinstance(r.get("tools"),list))
            for t in r["tools"]:
                name=t.get("name");schema=t.get("inputSchema");check(isinstance(name,str) and isinstance(schema,dict) and name not in result and len(result)<200)
                result[name]={"name":name,"inputSchema":schema,"schema_sha256":sha(schema)}
            cursor=r.get("nextCursor")
            if not cursor:return result
        raise AdapterError("MCP pagination limit")
    def call(self,name,args,expected):
        check(name in self.c.get("allowed_tools",[]))
        tool=self.tools().get(name);check(tool and tool["schema_sha256"]==expected,"schema changed")
        # Do not resolve remote refs or accept schema extensions that fetch arbitrary resources.
        def safe_schema(v):
            if isinstance(v,dict):
                check(not any(k in v for k in ("$ref","$dynamicRef","$recursiveRef","$schema","$id")))
                for x in v.values():safe_schema(x)
            elif isinstance(v,list):
                for x in v:safe_schema(x)
        safe_schema(tool["inputSchema"])
        from jsonschema import Draft202012Validator
        Draft202012Validator.check_schema(tool["inputSchema"]);Draft202012Validator(tool["inputSchema"]).validate(args)
        r=self.rpc("tools/call",{"name":name,"arguments":args});check(r.get("isError") is not True);return r

class Adapter:
    def __init__(self,root,config):
        self.root=pathlib.Path(root);self.c=config;self.bin=pathlib.Path(__file__).resolve().parent.parent
        # Installed scripts are bin/operator/*.py; the Rust binary and helper are one level up.
    def entry(self,group,key,agent):
        e=self.c.get(group,{}).get(key);check(isinstance(e,dict) and agent in e.get("agents",[]),"scope not enrolled");return e
    def project(self,key,agent):
        c=self.entry("projects",key,agent);p=inside(c["path"],"dir");check((p/".git").exists());return c,p
    def artifact(self,key,agent):
        e=self.entry("artifacts",key,agent);p=inside(e["path"]);check(p.stat().st_size<=20*1024*1024 and file_sha(p)==e["sha256"]);return p
    def allowed_url(self,url,c):
        u=urlsplit(url);check(u.scheme=="https" and u.hostname in c.get("hosts",[]) and not u.username and not u.password and u.port in (None,443),"host not enrolled")
    def preflight(self,s,agent):
        op=s["operation"]
        if op.startswith(("git.","github.","cloudflare.","xcode.")):
            c,p=self.project(s["project"],agent);check(op in c.get("operations",[]))
            if op=="git.push":check(s["branch"] in c.get("branches",[]))
            if op in ("git.push","git.apply","cloudflare.deploy"):
                git=executable("git")
                check(proc([git,"rev-parse","HEAD"],p,20).strip()==s["commit"],"commit changed")
                if op in ("cloudflare.deploy","git.apply"):
                    check(not proc([git,"--no-optional-locks","status","--porcelain","--untracked-files=all"],p,20).strip(),"deployment checkout not clean")
            if op=="git.apply":self.artifact(s["artifact"],agent)
            if op=="git.commit":check(proc([executable("git"),"write-tree"],p,20).strip()==s["tree"],"staged tree changed")
            if op=="github.workflow":check(s["workflow"] in c.get("workflows",[]) and s["ref"] in c.get("branches",[]))
            if op in ("xcode.build","xcode.test","xcode.launch","xcode.build_install_launch"):check(all(isinstance(c.get(k),str) and c[k] for k in ("scheme","simulator","bundle_id")))
        elif op.startswith("mac."):
            check(op in self.c.get("mac_operations",[]) and agent in ("kelvin","kelvin-engineer"))
            if "bundle" in s:check(s["bundle"] in self.c.get("mac_bundles",[]))
        elif op=="browser.run":
            c=self.entry("browsers",s["profile"],agent);self.allowed_url(s["url"],c)
            if c.get("mode","persistent")=="cdp":
                u=urlsplit(c.get("endpoint",""))
                check(u.scheme=="http" and u.hostname=="127.0.0.1" and u.port is not None and u.path in ("","/") and not u.username and not u.password and not u.query and not u.fragment and c.get("allow_existing_session") is True)
            else:check(c.get("mode","persistent")=="persistent")
            for b in s["steps"]:
                if b["action"]=="goto":self.allowed_url(b["url"],c)
                if b["action"]=="upload":self.artifact(b["artifact"],agent)
        elif op.startswith("mcp."):
            c=self.entry("mcp",s["server"],agent)
            if op=="mcp.call":check(s["tool"] in c.get("allowed_tools",[]))
        elif op.startswith("telegram."):
            c=self.entry("telegram",s["bot"],agent);check(type(c.get("owner_chat")) is int and c["owner_chat"]>0)
            if op=="telegram.document":self.artifact(s["artifact"],agent)
        elif op in ("memory.search","memory.digest"):
            d=self.root/"memory"/agent
            if not d.exists():return {"agent":agent,"matches":[]}
            check(d.resolve()==d and d.stat().st_uid==os.getuid() and d.stat().st_mode&0o077==0)
            records=[];tokens=set(re.findall(r"[\w-]{2,}",s.get("text","").casefold()))
            for f in sorted(d.glob("*.md"))[:300]:
                try:
                    fd=os.open(f,os.O_RDONLY|os.O_NOFOLLOW)
                    with os.fdopen(fd,"rb") as h:
                        st=os.fstat(h.fileno());check(stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and st.st_mode&0o077==0 and st.st_size<=65536)
                        raw=h.read(65537).decode("utf-8")
                    score=len(tokens.intersection(re.findall(r"[\w-]{2,}",raw.casefold())))
                    if op=="memory.digest":records.append({"id":f.stem,"bytes":st.st_size,"sha256":hashlib.sha256(raw.encode()).hexdigest()})
                    elif score:
                        lines=[line[:500] for line in raw.splitlines() if tokens.intersection(re.findall(r"[\w-]{2,}",line.casefold()))][:8]
                        records.append({"id":f.stem,"score":score,"excerpts":lines})
                except (OSError,UnicodeError,AdapterError):continue
            if op=="memory.search":records=sorted(records,key=lambda x:(-x["score"],x["id"]))[:10]
            return {"agent":agent,"records":records,"local_only":True,"semantic":False}
        if op=="model.gemini":
            c=self.c["gemini"];r=http_json("https://generativelanguage.googleapis.com/v1beta/models/"+c["model"]+":generateContent",{"contents":[{"role":"user","parts":[{"text":s["text"]}]}],"generationConfig":{"candidateCount":1,"maxOutputTokens":2048}},{"x-goog-api-key":credential(c["key_file"])},timeout=120)
            candidates=r.get("candidates",[]);check(len(candidates)==1 and candidates[0].get("finishReason")=="STOP")
            parts=candidates[0].get("content",{}).get("parts",[]);answer="\n".join(x["text"] for x in parts if isinstance(x.get("text"),str) and not x.get("thought"))
            check(bool(answer.strip()));return {"provider":"gemini","text":answer}
        if op=="script.run":
            c=self.entry("scripts",s["script"],agent);p=inside(c["executable"]);check(file_sha(p)==c["sha256"] and os.access(p,os.X_OK) and isinstance(c.get("args",[]),list) and all(isinstance(a,str) and "\x00" not in a for a in c.get("args",[])))
        elif op in ("memory.search","memory.digest"):check(agent in self.c.get("memory_agents",[]))
        elif op=="agent.batch":check(self.c.get("allow_agent_batch") is True)
        elif op=="model.gemini":
            c=self.c.get("gemini",{});check(c.get("allow_billable_api") is True and agent in c.get("agents",[]) and re.fullmatch(r"gemini-[a-z0-9.-]{1,60}",c.get("model","")))
            credential(c["key_file"])
        else:raise AdapterError("unsupported")
    def execute(self,s,dest,n,agent):
        self.preflight(s,agent);op=s["operation"]
        if op.startswith("mac."):
            helper=str(self.bin/"kelvin-mac-tools")
            if op=="mac.screenshot":return json.loads(proc([helper,"screenshot",str(dest/f"screen-{n}.png")],dest,30))
            if op=="mac.clipboard_read":return json.loads(proc([helper,"clipboard-read"],dest,15))
            if op=="mac.inspect":return json.loads(proc([helper,"inspect",s["bundle"]],dest,25))
            if op=="mac.activate":return json.loads(proc([helper,"activate",s["bundle"]],dest,20))
            if op=="mac.clipboard":return json.loads(proc([helper,"clipboard-write"],dest,15,s["text"]))
            cmd=[helper,"target-"+op.split(".")[1],s["bundle"]]
            if op=="mac.click":cmd.extend([str(s["x"]),str(s["y"])])
            if op=="mac.key":cmd.append(s["key"])
            if op=="mac.scroll":cmd.append(str(s["delta"]))
            return json.loads(proc(cmd,dest,20,s.get("text")))
        if op=="browser.run":return self.browser(s,dest,n,agent)
        if op.startswith("mcp."):
            with MCP(self.entry("mcp",s["server"],agent),dest) as m:
                return {"tools":list(m.tools().values())} if op=="mcp.list" else m.call(s["tool"],s["arguments"],s["schema_sha256"])
        if op.startswith("telegram."):
            c=self.entry("telegram",s["bot"],agent);token=credential(c["token_file"])
            check(re.fullmatch(r"\d+:[A-Za-z0-9_-]{20,100}",token))
            base="https://api.telegram.org/bot"+token+"/"
            ident=http_json(base+"getMe",{});check(ident.get("ok") is True and ident.get("result",{}).get("id")==c.get("bot_id"))
            if op=="telegram.send":
                r=http_json(base+"sendMessage",{"chat_id":c["owner_chat"],"text":s["text"]})
            else:
                p=self.artifact(s["artifact"],agent);boundary=uuid.uuid4().hex
                # Use a constant safe filename rather than disclose the local path.
                body=(f"--{boundary}\r\nContent-Disposition: form-data; name=\"chat_id\"\r\n\r\n{c['owner_chat']}\r\n--{boundary}\r\nContent-Disposition: form-data; name=\"document\"; filename=\"kelvin-report{p.suffix if re.fullmatch(r'\.[A-Za-z0-9]{1,8}',p.suffix) else '.bin'}\"\r\nContent-Type: application/octet-stream\r\n\r\n").encode()+p.read_bytes()+f"\r\n--{boundary}--\r\n".encode()
                req=urllib.request.Request(base+"sendDocument",data=body,headers={"Content-Type":f"multipart/form-data; boundary={boundary}"},method="POST")
                with urllib.request.build_opener(NoRedirect(),urllib.request.ProxyHandler({})).open(req,timeout=60) as f:r=json.loads(f.read(1024*1024))
            check(r.get("ok") is True);return {"sent":True,"message_id":r["result"]["message_id"]}
        if op=="agent.batch":
            # Child jobs use distinct durable UUIDs; at most two parallel read-only model answers.
            d=self.root/"subagents";d.mkdir(mode=0o700,exist_ok=True);check(not d.is_symlink() and d.stat().st_mode&0o077==0)
            def one(q):
                i=str(uuid.uuid5(uuid.UUID(dest.name),f"{n}:{q[0]}"))
                item=q[1];p={"id":i,"mode":"answer","text":item["text"],"mayExecute":True,"protocolVersion":2,"agent":item["agent"],"providerPreference":"auto"}
                r=json.loads(proc([str(self.bin/"kelvin-engine"),"--db",str(d/"queue.sqlite"),"remote-task"],dest,300,stable(p)))
                check(r["id"]==i and r["outcome"]=="completed");return r
            with concurrent.futures.ThreadPoolExecutor(max_workers=2) as ex:return {"answers":list(ex.map(one,enumerate(s["queries"])))}
        if op in ("memory.search","memory.digest"):
            d=self.root/"memory"/agent
            if not d.exists():return {"agent":agent,"matches":[]}
            check(d.resolve()==d and d.stat().st_uid==os.getuid() and d.stat().st_mode&0o077==0)
            records=[];tokens=set(re.findall(r"[\w-]{2,}",s.get("text","").casefold()))
            for f in sorted(d.glob("*.md"))[:300]:
                try:
                    fd=os.open(f,os.O_RDONLY|os.O_NOFOLLOW)
                    with os.fdopen(fd,"rb") as h:
                        st=os.fstat(h.fileno());check(stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and st.st_mode&0o077==0 and st.st_size<=65536)
                        raw=h.read(65537).decode("utf-8")
                    score=len(tokens.intersection(re.findall(r"[\w-]{2,}",raw.casefold())))
                    if op=="memory.digest":records.append({"id":f.stem,"bytes":st.st_size,"sha256":hashlib.sha256(raw.encode()).hexdigest()})
                    elif score:
                        lines=[line[:500] for line in raw.splitlines() if tokens.intersection(re.findall(r"[\w-]{2,}",line.casefold()))][:8]
                        records.append({"id":f.stem,"score":score,"excerpts":lines})
                except (OSError,UnicodeError,AdapterError):continue
            if op=="memory.search":records=sorted(records,key=lambda x:(-x["score"],x["id"]))[:10]
            return {"agent":agent,"records":records,"local_only":True,"semantic":False}
        if op=="model.gemini":
            c=self.c["gemini"];r=http_json("https://generativelanguage.googleapis.com/v1beta/models/"+c["model"]+":generateContent",{"contents":[{"role":"user","parts":[{"text":s["text"]}]}],"generationConfig":{"candidateCount":1,"maxOutputTokens":2048}},{"x-goog-api-key":credential(c["key_file"])},timeout=120)
            candidates=r.get("candidates",[]);check(len(candidates)==1 and candidates[0].get("finishReason")=="STOP")
            parts=candidates[0].get("content",{}).get("parts",[]);answer="\n".join(x["text"] for x in parts if isinstance(x.get("text"),str) and not x.get("thought"))
            check(bool(answer.strip()));return {"provider":"gemini","text":answer}
        if op=="script.run":
            c=self.entry("scripts",s["script"],agent);p=inside(c["executable"]);check(file_sha(p)==c["sha256"]);return {"output":proc([str(p),*c.get("args",[])],dest,300)}
        c,p=self.project(s["project"],agent);g=["git","--no-pager","--no-optional-locks","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null"]
        cmds={"git.status":g+["status","--short"],"git.diff":g+["diff","--cached","--stat","--no-ext-diff","--no-textconv"],"git.fetch":g+["fetch","--no-tags","origin"],"github.runs":["gh","run","list","--limit","10","--json","status,conclusion,workflowName"],"cloudflare.deployments":["wrangler","deployments","list"],"cloudflare.deploy":["wrangler","deploy"],"xcode.list":["xcodebuild","-list","-json"]}
        if op=="git.apply":
            patchfile=self.artifact(s["artifact"],agent)
            cmd=[executable("git"),"-c","core.hooksPath=/dev/null","apply","--index"]
            proc(cmd+["--check","--",str(patchfile)],p,60)
            return {"output":proc(cmd+["--",str(patchfile)],p,60),"staged":True}
        if op=="git.commit":cmds[op]=g+["commit","-m",s["text"]]
        if op=="git.push":
            check(s["branch"] in c["branches"]);cmds[op]=g+["push","origin","HEAD:refs/heads/"+s["branch"]]
        if op=="github.workflow":cmds[op]=["gh","workflow","run",s["workflow"],"--ref",s["ref"]]
        if op in ("xcode.build","xcode.test"):
            cmds[op]=["xcodebuild","-scheme",c["scheme"],"-destination","id="+c["simulator"],"-derivedDataPath",str(dest/f"derived-{n}"),op.split(".")[1]]
        if op=="xcode.build_install_launch":
            xcode=executable("xcodebuild");simctl=executable("xcrun");derived=dest/f"derived-{n}"
            # Target must be enrolled by the local operator; no search for arbitrary .app files.
            product=c.get("product");check(isinstance(product,str) and re.fullmatch(r"[A-Za-z0-9 ._-]{1,90}\.app",product))
            proc([xcode,"-scheme",c["scheme"],"-configuration","Debug","-destination","id="+c["simulator"],"-derivedDataPath",str(derived),"build"],p,1200)
            app=derived/"Build/Products/Debug-iphonesimulator"/product;check(app.is_dir())
            devices=json.loads(proc([simctl,"simctl","list","devices","booted","--json"],p,45))
            if not any(d.get("udid")==c["simulator"] for ds in devices.get("devices",{}).values() for d in ds):proc([simctl,"simctl","boot",c["simulator"]],p,90)
            proc([simctl,"simctl","bootstatus",c["simulator"],"-b"],p,180)
            proc([simctl,"simctl","install",c["simulator"],str(app)],p,150)
            launch=proc([simctl,"simctl","launch",c["simulator"],c["bundle_id"]],p,60)
            return {"build":True,"installed":True,"launch_response":launch}
        if op=="xcode.launch":cmds[op]=["xcrun","simctl","launch",c["simulator"],c["bundle_id"]]
        cmd=cmds[op];cmd[0]=executable(cmd[0]);return {"output":proc(cmd,p,1200 if op.startswith("xcode.") else 240)}
    def browser(self,s,dest,n,agent):
        from playwright.sync_api import sync_playwright
        c=self.entry("browsers",s["profile"],agent)
        prof=self.root/"browser-profiles"/s["profile"];prof.mkdir(mode=0o700,parents=True,exist_ok=True);check(prof.resolve()==prof and prof.stat().st_mode&0o077==0)
        snaps=[]
        with sync_playwright() as pw:
            # Default: new isolated profile. Existing Chrome session is explicit local opt-in, loopback only.
            cdp=c.get("mode","persistent")=="cdp";attached=None
            if cdp:
                attached=pw.chromium.connect_over_cdp(c["endpoint"],timeout=15000)
                matches=[page for ctx in attached.contexts for page in ctx.pages if page.url==s["url"]]
                check(len(matches)==1,"select exact existing tab URL")
                page=matches[0];ctx=page.context
            else:
                ctx=pw.chromium.launch_persistent_context(str(prof),headless=False,channel=c.get("channel","chrome"),accept_downloads=False,service_workers="block")
                page=ctx.pages[0] if ctx.pages else ctx.new_page()
            def route(r):
                try:self.allowed_url(r.request.url,c)
                except AdapterError:r.abort();return
                r.continue_()
            page.route("**/*",route)
            try:
                page.set_default_timeout(15000)
                if not cdp:page.goto(s["url"],wait_until="domcontentloaded")
                self.allowed_url(page.url,c)
                for b in s["steps"]:
                    self.allowed_url(page.url,c);act=b["action"]
                    if act=="goto":page.goto(b["url"],wait_until="domcontentloaded")
                    elif act=="snapshot":snaps.append({"title":page.title(),"url":page.url,"body":page.locator("body").inner_text()[:20000]})
                    elif act=="click":page.get_by_role(b["role"],name=b["name"],exact=True).click()
                    elif act=="fill":page.get_by_label(b["label"],exact=True).fill(b["text"])
                    elif act=="upload":page.get_by_label(b["label"],exact=True).set_input_files(str(self.artifact(b["artifact"],agent)))
                    elif act=="assert_text":page.get_by_text(b["text"],exact=True).wait_for(state="visible")
                    elif act=="scroll":page.mouse.wheel(0,b["delta"])
                    self.allowed_url(page.url,c)
                return {"snapshots":snaps,"final_url":page.url,"actions_requested":len(s["steps"])}
            finally:
                try:page.unroute("**/*",route)
                finally:
                    if not cdp:ctx.close()
                    # Never close the owner's pre-existing Chrome or tab on disconnect.

