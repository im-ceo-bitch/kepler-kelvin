"""Block 02: reviewed composition, corrections, evidence and bounded local discovery.
No automatic GUI effects, credential recording, unrestricted screen observation or LLM execution.
"""
import hashlib
import json
import re
import sys
import time
import kelvin_runtime as k
import learning as l


def skill_ref(conn, name, variant, revision):
    row=conn.execute('SELECT * FROM instant_skills WHERE name=?',(name,)).fetchone()
    l.require(row is not None and row['revision']==revision and row['approved']==1,'Skill missing, changed, or not approved.')
    d=l.describe(row)
    l.require(variant in d['variants'],'Unknown variant.')
    return d


def validate_segments(conn, segments):
    l.require(isinstance(segments,list) and 2<=len(segments)<=8,'A chain requires 2–8 reviewed segments.')
    plans=[]
    for s in segments:
        l.require(isinstance(s,dict) and set(s)=={'name','variant','revision'} and all(isinstance(s[x],str) and l.NAME.fullmatch(s[x]) for x in ('name','variant')) and type(s['revision']) is int and s['revision']>0,'Invalid skill reference.')
        plans.append(skill_ref(conn,**s))
    l.require(sum(len(p['variants'][s['variant']]['steps']) for p,s in zip(plans,segments))<=120,'Chain action limit exceeded.')
    return plans


def save_chain(conn,name,segments,expected=None):
    l.init(conn); l.require(isinstance(name,str) and l.NAME.fullmatch(name),'Invalid chain name.')
    with k.transaction(conn):
        l.require(not k.setting(conn,'paused',False),'Runtime paused.')
        validate_segments(conn,segments)
        row=conn.execute('SELECT revision FROM instant_chains WHERE name=?',(name,)).fetchone()
        l.require((row is None and expected is None) or (row is not None and row[0]==expected),'Chain revision mismatch; review replacement.')
        l.require(row is not None or conn.execute('SELECT count(*) FROM instant_chains').fetchone()[0]<100,'Chain limit reached.')
        rev=(row[0] if row else 0)+1
        conn.execute('INSERT INTO instant_chains VALUES(?,?,?,?) ON CONFLICT(name) DO UPDATE SET revision=excluded.revision,segments=excluded.segments,created=excluded.created',(name,rev,json.dumps(segments),time.time()))
    return show_chain(conn,name)


def show_chain(conn,name):
    l.init(conn); row=conn.execute('SELECT * FROM instant_chains WHERE name=?',(name,)).fetchone()
    l.require(row is not None,'Unknown chain.')
    segments=json.loads(row['segments']); valid=True
    try: plans=validate_segments(conn,segments)
    except k.RuntimeErrorSafe: valid=False;plans=[]
    return {'name':name,'revision':row['revision'],'segments':segments,'current':valid,'parameters':{str(i+1):p['variants'][s['variant']]['parameters'] for i,(p,s) in enumerate(zip(plans,segments))}}


def execute_chain(conn,home,name,revision,values,adapter=None,adaptive=False):
    adapter=adapter or (lambda op,s,p:l.native(home,op,s,p))
    with k.gui_lock(home):
        chain=show_chain(conn,name); segments=chain['segments']
        l.require(chain['current'] and chain['revision']==revision,'Chain or skill revision is stale.')
        plans=validate_segments(conn,segments)
        l.require(isinstance(values,dict) and set(values)==set(chain['parameters']),'Supply every segment parameter map.')
        for i,(p,s) in enumerate(zip(plans,segments)): l.parameters(p['variants'][s['variant']],values[str(i+1)])
        def active():
            l.require(not k.setting(conn,'paused',False),'Runtime paused.')
            row=conn.execute('SELECT revision FROM instant_chains WHERE name=?',(name,)).fetchone()
            l.require(row is not None and row[0]==revision,'Chain changed; stopped.')
            validate_segments(conn,segments)
        active(); now=time.time()
        conn.execute("UPDATE instant_chain_runs SET state='uncertain',updated=? WHERE state='running'",(now,))
        run=conn.execute("INSERT INTO instant_chain_runs(name,revision,state,created,updated) VALUES(?,?,'running',?,?)",(name,revision,now,now)).lastrowid
        completed=0; results=[]
        try:
            for i,(p,s) in enumerate(zip(plans,segments)):
                active()
                l.require(adapter('learning-focus',p['scope'],None).get('focused') is True,'Approved app scope not ready.')
                active()
                results.append(l.execute(conn,home,s['name'],s['variant'],s['revision'],values[str(i+1)],adapter=adapter,delay=0,adaptive=adaptive,_locked=True,guard=active))
                completed+=1
                conn.execute('UPDATE instant_chain_runs SET completed=?,updated=? WHERE id=?',(completed,time.time(),run))
            active();conn.execute("UPDATE instant_chain_runs SET state='markers_verified',updated=? WHERE id=?",(time.time(),run))
            return {'chainRun':run,'state':'markers_verified','completed':completed,'segments':results,'externalModelCalls':0,'note':'Each segment UI marker verified; no external transaction guarantee.'}
        except BaseException:
            conn.execute("UPDATE instant_chain_runs SET state='uncertain',updated=? WHERE id=?",(time.time(),run));raise


def analytics(conn):
    l.init(conn)
    rows=conn.execute('''SELECT s.name,s.revision,s.approved,COUNT(r.id) AS attempts,
        SUM(CASE WHEN r.state='marker_verified' THEN 1 ELSE 0 END) AS verified,
        SUM(CASE WHEN r.state='uncertain' THEN 1 ELSE 0 END) AS uncertain,
        COALESCE(AVG(CASE WHEN r.state='marker_verified' THEN r.updated-r.created END),0) AS meanSeconds
        FROM instant_skills s LEFT JOIN instant_runs r ON r.name=s.name AND r.revision=s.revision
        GROUP BY s.name,s.revision,s.approved ORDER BY s.name''').fetchall()
    out=[]
    for r in rows:
        d=dict(r);d['verifiedRate']=d['verified']/d['attempts'] if d['attempts'] else None
        d['adaptedSteps']=conn.execute('SELECT count(*) FROM instant_adaptations a JOIN instant_runs r ON a.run_id=r.id WHERE r.name=? AND r.revision=? AND r.state=\'marker_verified\' AND a.step>0',(d['name'],d['revision'])).fetchone()[0]
        out.append(d)
    return out


def signature(segments):
    return hashlib.sha256(json.dumps(segments,sort_keys=True,separators=(',',':')).encode()).hexdigest()


def suggestions(conn):
    """Suggest only from repeated, adjacent verified runs within 15 minutes.
    Never infer unobserved work, send notifications or activate a routine.
    """
    l.init(conn)
    rows=list(reversed(conn.execute('SELECT * FROM instant_runs ORDER BY id DESC LIMIT 200').fetchall()))
    pairs={}
    for a,b in zip(rows,rows[1:]):
        if a['state']!='marker_verified' or b['state']!='marker_verified' or not 0<=b['created']-a['updated']<=900 or a['name']==b['name']:continue
        refs=[{x:r[x] for x in ('name','variant','revision')} for r in (a,b)]
        sig=signature(refs)
        if sig not in pairs:pairs[sig]=[refs,0]
        pairs[sig][1]+=1
    existing={signature(json.loads(r[0])) for r in conn.execute('SELECT segments FROM instant_chains')}
    dismissed={r[0] for r in conn.execute('SELECT signature FROM instant_dismissed')}
    out=[]
    for sig,(refs,count) in pairs.items():
        if count<2 or sig in existing or sig in dismissed:continue
        try:validate_segments(conn,refs)
        except k.RuntimeErrorSafe:continue
        out.append({'id':sig,'kind':'compose','segments':refs,'observations':count,'note':'Repeated verified sequence; review before creating a chain.'})
    return sorted(out,key=lambda x:(-x['observations'],x['id']))[:10]


def dismiss(conn,sig):
    l.require(any(s['id']==sig for s in suggestions(conn)),'Unknown current suggestion.')
    conn.execute('INSERT OR IGNORE INTO instant_dismissed VALUES(?,?)',(sig,time.time()))
    conn.execute('DELETE FROM instant_dismissed WHERE signature NOT IN (SELECT signature FROM instant_dismissed ORDER BY dismissed DESC LIMIT 200)')
    return {'dismissed':sig}


def notify_suggestions(conn,notify=None):
    if k.setting(conn,'paused',False) or not k.setting(conn,'instant_notifications',False):return 0
    if time.time()-k.setting(conn,'instant_last_notification',0)<3600:return 0
    seen=set(k.setting(conn,'instant_notified',[]))
    fresh=[s['id'] for s in suggestions(conn) if s['id'] not in seen]
    if not fresh:return 0
    # Persist before attempting OS notification to avoid repeated popups after failure/crash.
    k.set_setting(conn,'instant_notified',(list(sorted(seen))+fresh)[-200:]);k.set_setting(conn,'instant_last_notification',time.time())
    if notify is None:
        if sys.platform!='darwin':return 0
        notify=lambda:k.system(['/usr/bin/osascript','-e','display notification "Kelvin found repeated learned workflows. Open learning suggestions." with title "Kelvin"']).returncode==0
    return len(fresh) if notify() else 0


def repair_proposals(conn,name):
    row=l.get(conn,name); examples=json.loads(row['examples']); revision=row['revision']
    found=conn.execute("""SELECT r.variant,e.step,e.candidate,count(*) AS observations FROM instant_repair_evidence e
        JOIN instant_runs r ON e.run_id=r.id WHERE r.name=? AND r.revision=? AND r.state='marker_verified'
        GROUP BY r.variant,e.step,e.candidate HAVING count(*)>=2 ORDER BY r.variant,e.step""",(name,revision)).fetchall()
    out=[]
    for r in found:
        # Conflicting observations for the same target require new demonstration instead.
        conflict=conn.execute("""SELECT count(DISTINCT e.candidate) FROM instant_repair_evidence e JOIN instant_runs r ON e.run_id=r.id
            WHERE r.name=? AND r.revision=? AND r.variant=? AND e.step=? AND r.state='marker_verified'""",(name,revision,r['variant'],r['step'])).fetchone()[0]
        if conflict!=1 or r['variant'] not in examples:continue
        trace=examples[r['variant']]; step=r['step']
        if not 0<=step<=len(trace['steps']):continue
        old=trace['anchor'] if step==0 else trace['steps'][step-1]['target']; new=json.loads(r['candidate'])
        try:l.selector(new,l.ANCHORS)
        except k.RuntimeErrorSafe:continue
        if not old.get('stable') or old['stable']!=new.get('stable') or old['role']!=new['role'] or old['fingerprint']==new['fingerprint']:continue
        proposal={'name':name,'revision':revision,'variant':r['variant'],'step':step,'target':new,'observations':r['observations']}
        proposal['id']=hashlib.sha256(json.dumps(proposal,sort_keys=True).encode()).hexdigest()
        out.append(proposal)
    return out


def promote(conn,name,revision,proposal_id):
    l.init(conn)
    # Compute candidate outside transaction (init executes DDL); compare version again inside.
    p=next((x for x in repair_proposals(conn,name) if x['id']==proposal_id and x['revision']==revision),None)
    l.require(p is not None,'No current unambiguous repair proposal; re-demonstrate.')
    with k.transaction(conn):
        row=conn.execute('SELECT * FROM instant_skills WHERE name=?',(name,)).fetchone()
        l.require(row is not None and row['revision']==revision and row['approved']==1,'Skill revision changed.')
        # Do not promote if a concurrent observation contradicted the candidate.
        conflicting=conn.execute("""SELECT count(*) FROM instant_repair_evidence e JOIN instant_runs r ON e.run_id=r.id
            WHERE r.name=? AND r.revision=? AND r.variant=? AND e.step=? AND r.state='marker_verified' AND e.candidate!=?""",(name,revision,p['variant'],p['step'],json.dumps(p['target'],sort_keys=True))).fetchone()[0]
        l.require(conflicting==0,'Conflicting repair evidence; re-demonstrate.')
        examples=json.loads(row['examples']); trace=examples[p['variant']]
        if p['step']==0:trace['anchor']=p['target']
        else:trace['steps'][p['step']-1]['target']=p['target']
        l.commit_version(conn,name,examples,row)
    return l.describe(l.get(conn,name))


def normalized_phrase(phrase):
    l.require(isinstance(phrase,str),'Invalid phrase.')
    s=' '.join(phrase.strip().casefold().split())
    l.require(3<=len(s)<=80 and all(c.isalnum() or c in ' -_' for c in s) and not s.startswith('/'),'Use a short non-sensitive phrase without punctuation.')
    return s


def bind(conn,name,revision,phrase):
    l.init(conn);phrase=normalized_phrase(phrase)
    # Existing deterministic commands always take precedence. Do not shadow any known intent.
    import autonomy as a
    l.require(a.parse(phrase)[0]=='unknown','Phrase conflicts with an existing command.')
    with k.transaction(conn):
        l.require(not k.setting(conn,'paused',False),'Runtime paused.')
        row=conn.execute('SELECT approved,revision FROM instant_skills WHERE name=?',(name,)).fetchone()
        l.require(row is not None and row['approved']==1 and row['revision']==revision,'Approve current revision first.')
        old=conn.execute('SELECT name FROM instant_aliases WHERE phrase=?',(phrase,)).fetchone()
        l.require(old is None or old[0]==name,'Phrase already belongs to another skill.')
        l.require(old is not None or conn.execute('SELECT count(*) FROM instant_aliases').fetchone()[0]<200,'Phrase limit reached.')
        conn.execute('INSERT INTO instant_aliases VALUES(?,?,?) ON CONFLICT(phrase) DO UPDATE SET revision=excluded.revision',(phrase,name,revision))
    return {'name':name,'revision':revision,'phrase':phrase}


def alias_plan(conn,text):
    try:phrase=normalized_phrase(re.sub(r'^(?:kelvin|келвин|кельвин)[,!:]\s*','',text.strip(),flags=re.I).rstrip('.!?'))
    except k.RuntimeErrorSafe:return None
    l.init(conn)
    row=conn.execute('SELECT a.name,a.revision,s.approved,s.revision AS current FROM instant_aliases a LEFT JOIN instant_skills s ON a.name=s.name WHERE a.phrase=?',(phrase,)).fetchone()
    if row is None:return None
    if row['approved']!=1 or row['current']!=row['revision']:
        return {'route':'local','executed':False,'message':'Learned phrase points to an outdated skill. Review and bind again.'}
    return {'route':'needs_confirmation','executed':False,'plan':{'operation':'learn-run','name':row['name'],'revision':row['revision'],'note':'Review locally; no remote GUI effect.'}}


def advice(conn,name,external=False,request=None):
    """Only aggregate counts and fixed generic labels leave the runtime; no trace or user text."""
    d=next((x for x in analytics(conn) if x['name']==name),None)
    l.require(d is not None,'Unknown skill.')
    prompt='Suggest safe diagnostic steps for a local UI workflow. Do not execute. Only aggregate evidence: '+json.dumps({x:d[x] for x in ('attempts','verified','uncertain','adaptedSteps')})+'. Recommend re-demonstration if the target changed; do not guess or retry uncertain effects.'
    import intelligence as i
    kwargs={'external':external}
    if request is not None:kwargs['request']=request
    result=i.infer(conn,prompt,**kwargs)
    # Model text is advisory, not a plan that can be accepted by the runtime.
    return {'route':'advice','executed':False,'provider':result.get('provider'),'output':result.get('output',result.get('message','Model proposed actions; ignored. Re-demonstrate and review locally.'))}


def register(sub):
    p=sub.add_parser('learn-correct');p.add_argument('name');p.add_argument('variant');p.add_argument('--revision',type=int,required=True);p.add_argument('--seconds',type=int,default=30);p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-versions');p.add_argument('name')
    p=sub.add_parser('learn-repairs');p.add_argument('name')
    p=sub.add_parser('learn-promote');p.add_argument('name');p.add_argument('id');p.add_argument('--revision',type=int,required=True);p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-restore');p.add_argument('name');p.add_argument('--revision',type=int,required=True);p.add_argument('--source',type=int,required=True);p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-bind');p.add_argument('name');p.add_argument('phrase');p.add_argument('--revision',type=int,required=True);p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-chain-save');p.add_argument('name');p.add_argument('segments',nargs='+');p.add_argument('--revision',type=int);p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-chain-show');p.add_argument('name')
    p=sub.add_parser('learn-chain-run');p.add_argument('name');p.add_argument('--revision',type=int,required=True);p.add_argument('--adaptive',action='store_true');p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-notifications');p.add_argument('mode',choices=['enable','disable']);p.add_argument('--confirm',action='store_true',required=True)
    sub.add_parser('learn-chain-list');sub.add_parser('learn-chain-history');sub.add_parser('learn-analytics');sub.add_parser('learn-suggestions')
    p=sub.add_parser('learn-dismiss');p.add_argument('id');p.add_argument('--confirm',action='store_true',required=True)
    p=sub.add_parser('learn-advice');p.add_argument('name');p.add_argument('--allow-external',action='store_true');p.add_argument('--confirm',action='store_true',required=True)


def cli(conn,args):
    action=args.action
    if action=='learn-correct':
        l.require(sys.stdin.isatty() and sys.stderr.isatty(),'Correction requires a local interactive terminal.')
        d=l.describe(l.get(conn,args.name));l.require(d['revision']==args.revision and args.variant in d['variants'],'Review current revision and variant.')
        print('Focus the original scope in five seconds; demonstrate the corrected full workflow.',file=sys.stderr,flush=True)
        return l.record(conn,args.home,args.name,args.variant,**d['scope'],seconds=args.seconds,replace_revision=args.revision)
    if action=='learn-versions':
        l.get(conn,args.name)
        return [{'revision':r['revision'],'created':r['created'],'compiled':l.compile_examples(json.loads(r['examples']))} for r in conn.execute('SELECT * FROM instant_versions WHERE name=? ORDER BY revision DESC',(args.name,))]
    if action=='learn-repairs':return repair_proposals(conn,args.name)
    if action=='learn-promote':return promote(conn,args.name,args.revision,args.id)
    if action=='learn-restore':return l.restore(conn,args.name,args.revision,args.source)
    if action=='learn-bind':return bind(conn,args.name,args.revision,args.phrase)
    if action=='learn-chain-save':
        refs=[]
        for raw in args.segments:
            m=re.fullmatch(r'([a-z0-9_-]+):([a-z0-9_-]+):([1-9][0-9]{0,8})',raw);l.require(m is not None,'Use NAME:VARIANT:REVISION.')
            refs.append(dict(name=m[1],variant=m[2],revision=int(m[3])))
        return save_chain(conn,args.name,refs,args.revision)
    if action=='learn-chain-show':return show_chain(conn,args.name)
    if action=='learn-chain-list':return [show_chain(conn,r[0]) for r in conn.execute('SELECT name FROM instant_chains ORDER BY name').fetchall()]
    if action=='learn-chain-history':return [dict(r) for r in conn.execute('SELECT * FROM instant_chain_runs ORDER BY id DESC LIMIT 50')]
    if action=='learn-chain-run':
        l.require(sys.stdin.isatty() and sys.stderr.isatty(),'Chain replay requires local interactive terminal.')
        import getpass
        d=show_chain(conn,args.name);l.require(d['current'] and d['revision']==args.revision,'Review current chain.')
        values={i:{p:getpass.getpass('Segment '+i+' '+p+': ') for p in params} for i,params in d['parameters'].items()}
        return execute_chain(conn,args.home,args.name,args.revision,values,adaptive=args.adaptive)
    if action=='learn-notifications':
        k.set_setting(conn,'instant_notifications',args.mode=='enable');return {'enabled':args.mode=='enable','note':'Local notification only, no background recording or automatic execution.'}
    if action=='learn-analytics':return analytics(conn)
    if action=='learn-suggestions':return suggestions(conn)
    if action=='learn-dismiss':return dismiss(conn,args.id)
    if action=='learn-advice':
        l.require(sys.stdin.isatty() and sys.stderr.isatty(),'Advice requires local interactive terminal.')
        return advice(conn,args.name,args.allow_external)
    raise k.RuntimeErrorSafe('Unknown adaptive learning operation.')
