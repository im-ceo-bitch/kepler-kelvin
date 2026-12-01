"""Local programming by demonstration. No model calls, raw keystrokes or screenshots.
Native AX helper is the only capture/execution adapter. All GUI effects require local approval.
"""
import json
import os
import re
import sys
import time
import kelvin_runtime as k

NAME = re.compile(r'[a-z0-9][a-z0-9_-]{0,39}')
DIGEST = re.compile(r'[0-9a-f]{64}')
HOST = re.compile(r'(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?')
APPS = {'safari', 'finder', 'textedit', 'xcode'}
PRESS = {'AXButton','AXLink','AXMenuButton','AXRadioButton','AXCheckBox','AXTab','AXPopUpButton','AXDisclosureTriangle'}
FIELDS = {'AXTextField','AXTextArea','AXComboBox','AXSearchField'}
ANCHORS = PRESS | FIELDS | {'AXHeading','AXStaticText','AXGroup','AXToolbar','AXOutline','AXTable'}


def require(ok, message):
    if not ok: raise k.RuntimeErrorSafe(message)


def init(conn):
    conn.executescript('''CREATE TABLE IF NOT EXISTS instant_skills(
        name TEXT PRIMARY KEY, scope TEXT NOT NULL, examples TEXT NOT NULL,
        revision INTEGER NOT NULL, approved INTEGER NOT NULL DEFAULT 0,
        created REAL NOT NULL, updated REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS instant_runs(
        id INTEGER PRIMARY KEY, name TEXT NOT NULL, revision INTEGER NOT NULL,
        variant TEXT NOT NULL, state TEXT NOT NULL, completed INTEGER NOT NULL DEFAULT 0,
        created REAL NOT NULL, updated REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS instant_versions(name TEXT NOT NULL, revision INTEGER NOT NULL, examples TEXT NOT NULL, created REAL NOT NULL, PRIMARY KEY(name,revision));
    CREATE TABLE IF NOT EXISTS instant_counters(name TEXT PRIMARY KEY, revision INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS instant_adaptations(run_id INTEGER NOT NULL, step INTEGER NOT NULL, PRIMARY KEY(run_id,step));
    CREATE TABLE IF NOT EXISTS instant_repair_evidence(run_id INTEGER NOT NULL, step INTEGER NOT NULL, candidate TEXT NOT NULL, PRIMARY KEY(run_id,step));
    CREATE TABLE IF NOT EXISTS instant_chains(name TEXT PRIMARY KEY, revision INTEGER NOT NULL, segments TEXT NOT NULL, created REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS instant_chain_runs(id INTEGER PRIMARY KEY, name TEXT NOT NULL, revision INTEGER NOT NULL, state TEXT NOT NULL, completed INTEGER NOT NULL DEFAULT 0, created REAL NOT NULL, updated REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS instant_aliases(phrase TEXT PRIMARY KEY, name TEXT NOT NULL, revision INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS instant_dismissed(signature TEXT PRIMARY KEY, dismissed REAL NOT NULL);''')
    # Idempotent migration of Block 01: preserve current revision, do not grant new permissions.
    conn.execute('INSERT OR IGNORE INTO instant_versions SELECT name,revision,examples,updated FROM instant_skills')
    conn.execute('INSERT OR IGNORE INTO instant_counters SELECT name,revision FROM instant_skills')


def scope(app, host=''):
    require(isinstance(app,str) and app in APPS, 'Unsupported learning app.')
    require(isinstance(host,str) and ((app=='safari' and HOST.fullmatch(host)) or (app!='safari' and host=='')), 'Safari requires one exact HTTPS host; native apps do not use a host.')
    return {'app':app,'host':host}


def selector(obj, roles):
    require(isinstance(obj,dict) and set(obj) in ({'role','fingerprint'},{'role','fingerprint','stable'}) and isinstance(obj['role'],str) and obj['role'] in roles and isinstance(obj['fingerprint'],str) and DIGEST.fullmatch(obj['fingerprint']), 'Invalid semantic selector.')
    require('stable' not in obj or (isinstance(obj['stable'],str) and DIGEST.fullmatch(obj['stable'])), 'Invalid stable selector.')
    return obj


def trace(obj):
    require(isinstance(obj,dict) and set(obj)=={'scope','steps','anchor','anchorInitiallyAbsent'}, 'Invalid capture schema.')
    s=obj['scope']; require(isinstance(s,dict) and set(s)=={'app','host'}, 'Invalid scope.')
    scope(**s)
    require(obj['anchorInitiallyAbsent'] is True, 'Final marker must be absent from the initial state.')
    require(isinstance(obj['steps'],list) and 1<=len(obj['steps'])<=30, 'Capture requires 1–30 supported actions.')
    for step in obj['steps']:
        require(isinstance(step,dict) and set(step)=={'op','target'}, 'Invalid action.')
        require(step['op'] in ('press','input'), 'Unsupported action.')
        selector(step['target'], PRESS if step['op']=='press' else FIELDS)
    selector(obj['anchor'],ANCHORS)
    require(s['app']=='safari' or all('stable' not in target for target in [obj['anchor']]+[x['target'] for x in obj['steps']]), 'Stable fallback is browser-only.')
    require(all(obj['anchor']['fingerprint']!=x['target']['fingerprint'] and (not obj['anchor'].get('stable') or obj['anchor']['stable']!=x['target'].get('stable')) for x in obj['steps']), 'Choose a distinct final marker.')
    return obj


def compile_examples(examples):
    require(isinstance(examples,dict) and 1<=len(examples)<=2, 'Expected one or two demonstrations.')
    for variant,t in examples.items():
        require(isinstance(variant,str) and NAME.fullmatch(variant), 'Invalid variant name.')
        trace(t)
    first=next(iter(examples.values()))
    shape=[(x['op'],x['target']['role']) for x in first['steps']]
    for other in examples.values():
        require(other['scope']==first['scope'] and [(x['op'],x['target']['role']) for x in other['steps']]==shape, 'Demonstrations differ in scope or action structure. Keep them as separate skills.')
    # Preserve correlated choices rather than inventing unsafe Cartesian combinations.
    variants={}
    for name,t in examples.items():
        steps=[]; params=[]
        for i,x in enumerate(t['steps']):
            step=dict(x)
            if x['op']=='input':
                param=f'field_{i+1}'; step['parameter']=param; params.append(param)
            steps.append(step)
        variants[name]={'steps':steps,'anchor':t['anchor'],'parameters':params}
    varying=[i+1 for i in range(len(shape)) if len({t['steps'][i]['target']['fingerprint'] for t in examples.values()})>1]
    return {'scope':first['scope'],'variants':variants,'variableTargets':varying,'demonstrations':len(examples)}


def get(conn,name):
    init(conn); row=conn.execute('SELECT * FROM instant_skills WHERE name=?',(name,)).fetchone()
    require(row is not None,'Unknown learned skill.')
    return row


def describe(row):
    return {'name':row['name'],'revision':row['revision'],'approved':bool(row['approved']),**compile_examples(json.loads(row['examples']))}


def commit_version(conn,name,examples,row):
    compiled=compile_examples(examples)
    require(not k.setting(conn,'paused',False),'Runtime paused; demonstration not saved.')
    count=conn.execute('SELECT revision FROM instant_counters WHERE name=?',(name,)).fetchone()
    revision=max(count[0] if count else 0,row['revision'] if row else 0)+1
    now=time.time(); encoded=json.dumps(examples)
    if row:
        conn.execute('UPDATE instant_skills SET scope=?,examples=?,revision=?,approved=0,updated=? WHERE name=?',(json.dumps(compiled['scope']),encoded,revision,now,name))
    else:
        require(conn.execute('SELECT count(*) FROM instant_skills').fetchone()[0]<100,'Skill limit reached.')
        conn.execute('INSERT INTO instant_skills VALUES(?,?,?,?,0,?,?)',(name,json.dumps(compiled['scope']),encoded,revision,now,now))
    conn.execute('INSERT INTO instant_counters VALUES(?,?) ON CONFLICT(name) DO UPDATE SET revision=excluded.revision',(name,revision))
    conn.execute('INSERT INTO instant_versions VALUES(?,?,?,?)',(name,revision,encoded,now))
    # Bounded history, no automatic approval from archived versions.
    conn.execute('DELETE FROM instant_versions WHERE name=? AND revision NOT IN (SELECT revision FROM instant_versions WHERE name=? ORDER BY revision DESC LIMIT 20)',(name,name))


def save(conn,name,variant,obj,replace_revision=None):
    require(isinstance(name,str) and NAME.fullmatch(name) and isinstance(variant,str) and NAME.fullmatch(variant),'Invalid skill/variant name.')
    trace(obj); init(conn)
    with k.transaction(conn):
        row=conn.execute('SELECT * FROM instant_skills WHERE name=?',(name,)).fetchone()
        examples=json.loads(row['examples']) if row else {}
        if replace_revision is not None:
            require(row is not None and row['revision']==replace_revision and variant in examples,'Correction must reference the current existing variant.')
            require(obj['scope']==examples[variant]['scope'],'Correction cannot change scope.')
        else:
            require(variant not in examples,'Variant already exists; record an explicit correction instead.')
        examples[variant]=obj
        commit_version(conn,name,examples,row)
    return describe(get(conn,name))


def restore(conn,name,revision,source):
    init(conn)
    with k.transaction(conn):
        row=conn.execute('SELECT * FROM instant_skills WHERE name=?',(name,)).fetchone()
        require(row is not None and row['revision']==revision,'Review the current revision first.')
        old=conn.execute('SELECT examples FROM instant_versions WHERE name=? AND revision=?',(name,source)).fetchone()
        require(old is not None and source!=revision,'Select an earlier stored revision.')
        commit_version(conn,name,json.loads(old[0]),row)
    return describe(get(conn,name))


def delete(conn,name,revision):
    init(conn)
    with k.transaction(conn):
        require(conn.execute('DELETE FROM instant_skills WHERE name=? AND revision=?',(name,revision)).rowcount==1,'Skill or revision not found.')
        conn.execute('DELETE FROM instant_repair_evidence WHERE run_id IN (SELECT id FROM instant_runs WHERE name=?)',(name,))
        conn.execute('DELETE FROM instant_versions WHERE name=?',(name,))
        conn.execute('DELETE FROM instant_aliases WHERE name=?',(name,))
    return {'deleted':name,'note':'Historical run summaries retained; revision counter retained to invalidate old chains.'}

def approve(conn,name,revision):
    init(conn)
    with k.transaction(conn):
        require(not k.setting(conn,'paused',False),'Runtime paused.')
        row=conn.execute('SELECT revision FROM instant_skills WHERE name=?',(name,)).fetchone()
        require(row is not None and row[0]==revision,'Review the current revision first.')
        conn.execute('UPDATE instant_skills SET approved=1,updated=? WHERE name=?',(time.time(),name))
    return describe(get(conn,name))


def native(home,operation,s, payload=None, seconds=0):
    require(sys.platform=='darwin','Native learning requires macOS.')
    helper=home/'kelvin-computer'
    require(not helper.is_symlink() and helper.is_file() and helper.stat().st_uid==os.getuid() and not helper.stat().st_mode&0o022,'Native helper missing or unsafe.')
    cmd=[str(helper),operation,s['app'],s['host'] or '-']
    if seconds: cmd.append(str(seconds))
    result=k.system(cmd,timeout=seconds+18 if seconds else 12,input_data=json.dumps(payload).encode() if payload is not None else None)
    require(result.returncode==0,'Native learning operation failed or unsupported; effect not verified.')
    require(len(result.stdout)<=65536,'Invalid native learning output.')
    try: obj=json.loads(result.stdout)
    except (ValueError,UnicodeError): raise k.RuntimeErrorSafe('Invalid native learning output.') from None
    require(isinstance(obj,dict),'Invalid native learning output.')
    return obj


def record(conn,home,name,variant,app,host,seconds,replace_revision=None):
    s=scope(app,host)
    require(isinstance(seconds,int) and 5<=seconds<=120,'Recording must last 5–120 seconds.')
    require(NAME.fullmatch(name) and NAME.fullmatch(variant),'Invalid skill/variant name.')
    with k.gui_lock(home):
        require(not k.setting(conn,'paused',False),'Runtime paused.')
        if replace_revision is not None:
            current=get(conn,name)
            require(current['revision']==replace_revision and variant in json.loads(current['examples']),'Correction revision changed.')
        # Native helper shows a five-second preparation window, then captures only scoped actions.
        obj=native(home,'learning-record',s,seconds=seconds)
        require(obj.get('scope')==s,'Native capture scope mismatch.')
        return save(conn,name,variant,obj,replace_revision=replace_revision)


def parameters(plan,values):
    require(isinstance(values,dict) and set(values)==set(plan['parameters']),'Supply exactly the declared input parameters.')
    for value in values.values():
        require(isinstance(value,str) and 1<=len(value)<=500 and all(ord(c)>=32 and not 127<=ord(c)<=159 for c in value),'Invalid text parameter.')
    return values


def execute(conn,home,name,variant,revision,values,adapter=None,delay=5,adaptive=False,_locked=False,guard=None):
    """Run once, fail closed. Every effect is preceded by a unique selector match.
    Only the final observed marker is verified, not an external business transaction.
    """
    adapter=adapter or (lambda op,s,p: native(home,op,s,p))
    with (k.contextlib.nullcontext() if _locked else k.gui_lock(home)):
        row=get(conn,name); compiled=describe(row)
        require(row['approved'] and row['revision']==revision,'Review and approve the current revision before running.')
        require(variant in compiled['variants'],'Choose a recorded variant explicitly.')
        plan=compiled['variants'][variant]; values=parameters(plan,values); s=compiled['scope']
        def active():
            if guard: guard()
            require(not k.setting(conn,'paused',False),'Runtime paused; effects may already have occurred.')
            current=conn.execute('SELECT revision,approved FROM instant_skills WHERE name=?',(name,)).fetchone()
            require(current is not None and current[0]==revision and current[1]==1,'Skill changed or revoked; execution stopped.')
        def match(target, wait=0):
            deadline=time.monotonic()+wait
            while True:
                active(); result=adapter('learning-match',s,{'target':target})
                count=result.get('count'); require(type(count) is int and count>=0,'Invalid match response.')
                require(count<=1,'Ambiguous semantic target; no guessing.')
                if count==1: return target,False
                if adaptive and s['app']=='safari' and 'stable' in target:
                    active(); resolved=adapter('learning-resolve',s,{'target':target})
                    n=resolved.get('count'); require(type(n) is int and 0<=n<=1,'Ambiguous adaptive target; no guessing.')
                    if n==1:
                        candidate=selector(resolved.get('target'),ANCHORS)
                        require(candidate['role']==target['role'] and candidate.get('stable')==target['stable'],'Adaptive identity mismatch.')
                        return candidate, candidate['fingerprint']!=target['fingerprint']
                if time.monotonic()>=deadline: return None,False
                time.sleep(.2)
        active(); now=time.time()
        # A previous crashed local invocation is never resumed automatically.
        conn.execute("UPDATE instant_runs SET state='uncertain',updated=? WHERE state='running'",(now,))
        run=conn.execute('INSERT INTO instant_runs(name,revision,variant,state,created,updated) VALUES(?,?,?,\'running\',?,?)',(name,revision,variant,now,now)).lastrowid
        completed=0; repairs=[]
        try:
            if delay: time.sleep(delay)
            require(match(plan['anchor'])[0] is None,'Final marker already present; start from the demonstrated initial state.')
            for step in plan['steps']:
                resolved,repaired=match(step['target'],wait=4)
                require(resolved is not None,'Expected target not found; execution stopped.')
                active(); payload={'target':resolved}
                if step['op']=='input': payload['value']=values[step['parameter']]
                result=adapter('learning-'+step['op'],s,payload)
                require(result.get('delivered') is True,'Action not acknowledged; effect uncertain.')
                if step['op']=='input': require(result.get('readback') is True,'Input readback failed; effect uncertain.')
                completed+=1
                if repaired: repairs.append((completed,resolved))
                conn.execute('UPDATE instant_runs SET completed=?,updated=? WHERE id=?',(completed,time.time(),run))
            anchor,repaired=match(plan['anchor'],wait=5)
            require(anchor is not None,'Final marker not observed; do not assume success.')
            if repaired: repairs.append((0,anchor))
            active()
            with k.transaction(conn):
                active()
                conn.executemany('INSERT INTO instant_adaptations VALUES(?,?)',[(run,i) for i,_ in repairs])
                conn.executemany('INSERT INTO instant_repair_evidence VALUES(?,?,?)',[(run,i,json.dumps(candidate,sort_keys=True)) for i,candidate in repairs])
                conn.execute("UPDATE instant_runs SET state='marker_verified',updated=? WHERE id=?",(time.time(),run))
            return {'run':run,'state':'marker_verified','completed':completed,'adaptations':len(repairs),'externalModelCalls':0,'note':'Observed UI marker only; business transaction not independently verified.'}
        except BaseException:
            conn.execute("UPDATE instant_runs SET state='uncertain',updated=? WHERE id=?",(time.time(),run))
            raise


def register(sub):
    p=sub.add_parser('learn-record'); p.add_argument('name'); p.add_argument('variant'); p.add_argument('--app',required=True,choices=sorted(APPS)); p.add_argument('--host',default=''); p.add_argument('--seconds',type=int,default=30); p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-show'); p.add_argument('name')
    sub.add_parser('learn-list'); sub.add_parser('learn-history')
    for command in ('learn-approve','learn-delete'):
        p=sub.add_parser(command); p.add_argument('name'); p.add_argument('--revision',type=int,required=True); p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-run'); p.add_argument('name'); p.add_argument('variant'); p.add_argument('--revision',type=int,required=True); p.add_argument('--confirm',action='store_true',required=True); p.add_argument('--adaptive',action='store_true')
    import adaptive_learning as a
    a.register(sub)


def cli(conn,args):
    init(conn); action=args.action
    if action=='learn-record':
        require(sys.stdin.isatty() and sys.stderr.isatty(),'Recording must be initiated in a local interactive terminal.')
        print('Focus the approved app within five seconds. Demonstrate clicks and ordinary text fields; leave the pointer on a new final marker before the timer expires.',file=sys.stderr,flush=True)
        return record(conn,args.home,args.name,args.variant,args.app,args.host,args.seconds)
    if action=='learn-show': return describe(get(conn,args.name))
    if action=='learn-list': return [describe(r) for r in conn.execute('SELECT * FROM instant_skills ORDER BY updated DESC LIMIT 100')]
    if action=='learn-history': return [dict(r) for r in conn.execute('SELECT * FROM instant_runs ORDER BY id DESC LIMIT 50')]
    if action=='learn-approve': return approve(conn,args.name,args.revision)
    if action=='learn-delete':
        return delete(conn,args.name,args.revision)
    if action=='learn-run':
        plan=describe(get(conn,args.name))['variants'].get(args.variant)
        require(plan is not None,'Unknown variant.')
        values={}
        if plan['parameters']:
            import getpass
            require(sys.stdin.isatty() and sys.stderr.isatty(),'Enter non-secret parameters in a local terminal; input is not echoed.')
            values={p:getpass.getpass(p+': ') for p in plan['parameters']}
        require(sys.stdin.isatty() and sys.stderr.isatty(),'Replay must be initiated locally in an interactive terminal.')
        print('Focus the demonstrated initial app state within five seconds. Do not interact during replay.',file=sys.stderr,flush=True)
        return execute(conn,args.home,args.name,args.variant,args.revision,values,adaptive=args.adaptive)
    import adaptive_learning as a
    return a.cli(conn,args)
