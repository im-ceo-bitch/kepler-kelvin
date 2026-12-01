"""Deterministic intent router, reviewed workflow memory, local chat and native control.
No network listener, model inference, arbitrary shell or executable plans from external data.
"""
import json
import os
import re
import sys
import stat
import time
from pathlib import Path
import kelvin_runtime as k

NAME = re.compile(r'[a-z0-9][a-z0-9_-]{0,39}')
SAFE = {'status','open','site','github','cloudflare','asc'}
READ_ONLY = {'status','github','cloudflare','asc'}

def init(conn):
    conn.execute('''CREATE TABLE IF NOT EXISTS workflows(name TEXT PRIMARY KEY, steps TEXT NOT NULL, source TEXT NOT NULL, created REAL NOT NULL)''')
    conn.execute('''CREATE TABLE IF NOT EXISTS workflow_runs(job_id INTEGER NOT NULL, step INTEGER NOT NULL, state TEXT NOT NULL, result TEXT, PRIMARY KEY(job_id,step))''')

def normalize(s):
    return ' '.join(s.strip().split()).casefold()

def parse(text):
    if not isinstance(text,str) or len(text)>16000: raise k.RuntimeErrorSafe('Invalid command length.')
    text=re.sub(r'^(?:kelvin|келвин|кельвин)[,!:]\s*', '',text.strip(),flags=re.I)
    if not text.startswith('/'): text=text.rstrip('.!?').strip()
    norm=normalize(text)
    aliases={'как дела у macbook':'/status','проверь macbook':'/status','проверь состояние mac':'/status','открой гитхаб':'/site github','открой github':'/site github','mac status':'/status','открой браузер':'/open safari','телеграм события':'/events','новые сообщения клиентов':'/events','что с задачами':'/jobs','статус kelvin':'/runtime'}
    norm=aliases.get(norm,norm)
    if norm in ('следи за сообщениями клиентов','следи за сообщениями клиентов iumrah','мониторь telegram','monitor telegram'): norm='/monitor'
    if norm in ('останови мониторинг telegram','останови мониторинг'): norm='/unmonitor'
    if norm.startswith('выполни сценарий '): norm='/workflow '+norm[len('выполни сценарий '):]
    if norm in ('/learning-insights','/learning-suggestions'): return ('learning_insights',norm)
    if norm=='/learned': return ('learning_list',None)
    if norm.startswith('/learned '):
        parts=norm.split()
        if len(parts)!=2 or not NAME.fullmatch(parts[1]): raise k.RuntimeErrorSafe('Use /learned NAME.')
        return ('learning_plan',parts[1])
    if norm.startswith('/ask-chatgpt '):
        return ('confirm',{'operation':'ask-chatgpt','parameters':[],'input':text.strip().split(None,1)[1]})
    if norm.startswith('/draft-chatgpt '):
        return ('confirm',{'operation':'chatgpt-draft','parameters':[],'input':text.strip().split(None,1)[1]})
    if re.match(r'/type (textedit|telegram|chatgpt) ',norm):
        parts=text.strip().split(None,2)
        return ('confirm',{'operation':'type','parameters':[parts[1].casefold()],'input':parts[2]})
    parts=norm.split()
    if parts and parts[0] in ('/inspect','/ocr','/click','/key','/browser-status','/browser-open','/permissions'):
        return ('confirm',{'operation':parts[0][1:],'parameters':parts[1:]})
    if re.fullmatch(r'/job [1-9][0-9]{0,17}',norm): return ('job',int(norm.split()[1]))
    m=re.fullmatch(r'проверь сборки app store connect ([1-9][0-9]{0,19})',norm)
    if m: return ('skill',('asc',[m[1]]))
    if norm.startswith('/every '):
        m=re.fullmatch(r'/every ([0-9]{1,5}) (.+)',text.strip(),re.I)
        if not m: raise k.RuntimeErrorSafe('Use /every SECONDS /status.')
        return ('schedule',(int(m[1]),k.parse_command(m[2])))
    if norm in ('/account-events','/account-status','/account-stop'): return ('query',norm[1:])
    if norm in ('/events','/jobs','/runtime','/workflows','/workflow-history','/schedules','/pause','/resume','/monitor','/unmonitor'): return ('query',norm[1:])
    if not norm.startswith('/') and ' и ' in norm:
        parts=re.split(r'\s+и\s+',text,flags=re.I)
        if 2<=len(parts)<=8:
            steps=[]
            for part in parts:
                kind,value=parse(part)
                if kind=='unknown' and norm.startswith('открой '): kind,value=parse('открой '+part)
                if kind!='skill' or value[0] not in SAFE: return ('unknown',None)
                steps.append(list(value))
            return ('plan',steps)
        return ('unknown',None)
    if norm.startswith('/workflow '):
        name=norm[10:].strip()
        if not NAME.fullmatch(name): raise k.RuntimeErrorSafe('Invalid workflow name.')
        return ('workflow',name)
    try: return ('skill',k.parse_command(aliases.get(normalize(text),text)))
    except k.RuntimeErrorSafe:
        if norm.startswith('/'): raise
        return ('unknown',None)

def validate_steps(steps):
    if not isinstance(steps,list) or not 1<=len(steps)<=8: raise k.RuntimeErrorSafe('Workflow must contain 1–8 reviewed steps.')
    for step in steps:
        if not isinstance(step,list) or len(step)!=2 or not isinstance(step[0],str) or step[0] not in SAFE: raise k.RuntimeErrorSafe('Invalid workflow step.')
        k.validate(*step)
    return steps

def save(conn,name,steps,source):
    init(conn)
    if not NAME.fullmatch(name): raise k.RuntimeErrorSafe('Invalid workflow name.')
    validate_steps(steps)
    with k.transaction(conn):
        if conn.execute('SELECT count(*) FROM workflows').fetchone()[0]>=100: raise k.RuntimeErrorSafe('Workflow limit reached.')
        if conn.execute('SELECT 1 FROM workflows WHERE name=?',(name,)).fetchone(): raise k.RuntimeErrorSafe('Name exists; explicitly delete before replacement.')
        conn.execute('INSERT INTO workflows VALUES(?,?,?,?)',(name,json.dumps(steps),source,time.time()))

def learn(conn,name,ids):
    if not ids or len(ids)>8: raise k.RuntimeErrorSafe('Select 1–8 completed job IDs.')
    steps=[]
    for id in ids:
        row=conn.execute('SELECT kind,args,state FROM jobs WHERE id=?',(id,)).fetchone()
        if not row or row['state']!='succeeded' or row['kind'] not in READ_ONLY: raise k.RuntimeErrorSafe('Only verified read-only jobs can be learned automatically. Launches must be manually reviewed.')
        steps.append([row['kind'],json.loads(row['args'])])
    save(conn,name,steps,'verified-jobs')

def submit_workflow(conn,name):
    init(conn); row=conn.execute('SELECT steps FROM workflows WHERE name=?',(name,)).fetchone()
    if not row: raise k.RuntimeErrorSafe('Workflow not found.')
    steps=validate_steps(json.loads(row[0])); return k.enqueue(conn,'workflow',[json.dumps(steps,separators=(',',':'))])

def run_workflow(conn,job_id,steps,home=None):
    init(conn); validate_steps(steps); out=[]
    for i,(kind,args) in enumerate(steps):
        if k.setting(conn,'paused',False): raise k.RuntimeErrorSafe('Workflow paused; completed steps will not be replayed automatically.')
        conn.execute('INSERT INTO workflow_runs VALUES(?,?,?,NULL)',(job_id,i,'running'))
        try:
            k.set_setting(conn,'heartbeat',time.time())
            if home is not None and kind in ('open','site'):
                with k.gui_lock(home): result=k.execute(kind,args)
            else: result=k.execute(kind,args)
        except Exception:
            conn.execute('UPDATE workflow_runs SET state=?,result=? WHERE job_id=? AND step=?',('failed','Step failed; effect not verified',job_id,i)); raise
        conn.execute('UPDATE workflow_runs SET state=?,result=? WHERE job_id=? AND step=?',('succeeded',result[:4000],job_id,i)); out.append(f'{i+1}. {result}')
    return '\n'.join(out)

def query(conn,kind):
    init(conn)
    if kind=='account-events':
        import telegram_account as t
        return t.events(conn)
    if kind=='account-status': return {'enabled':k.setting(conn,'telegram_account_enabled',False),'error':k.setting(conn,'telegram_account_error')}
    if kind=='account-stop': k.set_setting(conn,'telegram_account_enabled',False);return {'enabled':False}
    if kind in ('pause','resume'):
        k.set_setting(conn,'paused',kind=='pause'); return {'state':kind,'note':'Applies to subsequent steps; in-flight effects may finish.'}
    if kind in ('monitor','unmonitor'):
        if k.setting(conn,'telegram_account_config'):
            if kind=='monitor' and k.setting(conn,'paused',False): raise k.RuntimeErrorSafe('Runtime paused.')
            k.set_setting(conn,'telegram_account_enabled',kind=='monitor')
            if kind=='unmonitor': k.set_setting(conn,'telegram_enabled',False)
            return {'telegram_account_enabled':kind=='monitor','note':'Existing authorized private chat scope only.'}
        with k.transaction(conn):
            if kind=='monitor' and (not k.setting(conn,'telegram_config') or k.setting(conn,'paused',False)): raise k.RuntimeErrorSafe('Configure and authorize Telegram monitoring first; resume if paused.')
            k.set_setting(conn,'telegram_enabled',kind=='monitor')
        return {'telegram_enabled':kind=='monitor','note':'Existing authorized scope only; no messages used as instructions.'}
    if kind=='runtime': return {'paused':k.setting(conn,'paused',False),'worker_recent':time.time()-k.setting(conn,'heartbeat',0)<60,'telegram_enabled':k.setting(conn,'telegram_enabled',False),'telegram_error':k.setting(conn,'telegram_error'),'model_required':False}
    tables={'jobs':('jobs','id'),'events':('telegram_events','update_id'),'workflows':('workflows','created'),'schedules':('schedules','id'),'workflow-history':('workflow_runs','job_id')}
    if kind not in tables: raise k.RuntimeErrorSafe('Unknown query.')
    table,column=tables[kind]; rows=[dict(r) for r in conn.execute(f'SELECT * FROM {table} ORDER BY {column} DESC LIMIT 50')]
    if kind=='events' and k.setting(conn,'telegram_account_config'):
        import telegram_account as t
        return {'bot':rows,'account':t.events(conn)}
    return rows

def chat(conn,text):
    kind,value=parse(text)
    if kind=='learning_insights':
        import adaptive_learning as al
        return {'route':'local','result':al.analytics(conn) if value=='/learning-insights' else al.suggestions(conn)}
    if kind in ('learning_list','learning_plan'):
        import learning as l
        l.init(conn)
        if kind=='learning_list':
            return {'route':'local','result':[{'name':r['name'],'revision':r['revision'],'approved':bool(r['approved'])} for r in conn.execute('SELECT * FROM instant_skills ORDER BY updated DESC LIMIT 100')]}
        plan=l.describe(l.get(conn,value))
        return {'route':'needs_confirmation','executed':False,'plan':{'operation':'learn-run','name':value,'revision':plan['revision'],'variants':list(plan['variants']),'approved':plan['approved'],'note':'Review / run in local Mac terminal; no remote GUI execution.'}}
    if kind=='job':
        row=conn.execute('SELECT * FROM jobs WHERE id=?',(value,)).fetchone()
        if not row: raise k.RuntimeErrorSafe('Job not found.')
        return {'route':'local','result':dict(row)}
    if kind=='confirm': return {'route':'needs_confirmation','executed':False,'plan':value}
    if kind=='query': return {'route':'local','result':query(conn,value)}
    if kind=='schedule':
        interval,(skill,args)=value
        return {'route':'local','schedule_id':k.add_schedule(conn,skill,args,interval),'state':'scheduled'}
    if kind=='plan': return {'route':'local','job_id':k.enqueue(conn,'workflow',[json.dumps(validate_steps(value),separators=(',',':'))]),'state':'queued'}
    if kind=='workflow': return {'route':'local','job_id':submit_workflow(conn,value),'state':'queued'}
    if kind=='skill': return {'route':'local','job_id':k.enqueue(conn,*value),'state':'queued'}
    # Explicitly bound phrases route to local confirmation; never forward stale bindings.
    if kind=='unknown':
        import adaptive_learning as al
        bound=al.alias_plan(conn,text)
        if bound is not None: return bound
    # Unknown text stays on the machine; caller decides whether to request another model.
    return {'route':'needs_intelligence','executed':False,'message':'Неизвестная локальная команда. Запрос не отправлен внешней модели.'}

def native(home,operation,args,confirm=False,stdin=None):
    if sys.platform!='darwin': raise k.RuntimeErrorSafe('Native computer control requires macOS.')
    with k.gui_lock(home): return _native(home,operation,args,confirm,stdin)

def _native(home,operation,args,confirm=False,stdin=None):
    if not confirm and operation!='permissions': raise k.RuntimeErrorSafe('Explicit local --confirm required.')
    if sys.platform!='darwin': raise k.RuntimeErrorSafe('Native computer control requires macOS.')
    if operation not in ('permissions','inspect','ocr','click','key','type','browser-status','browser-open'): raise k.RuntimeErrorSafe('Unknown native operation.')
    with k.contextlib.closing(k.connect(home)) as conn:
        if k.setting(conn,'paused',False): raise k.RuntimeErrorSafe('Runtime paused.')
    helper=home/'kelvin-computer'
    if helper.is_symlink() or not helper.is_file() or helper.stat().st_uid!=os.getuid() or helper.stat().st_mode&0o022: raise k.RuntimeErrorSafe('Native helper missing or unsafe; install on Mac.')
    if operation=='browser-open':
        if len(args)!=1 or args[0] not in k.SITES: raise k.RuntimeErrorSafe('Select a known site.')
        url=k.SITES[args[0]]
        if k.system(['/usr/bin/open','-b','com.apple.Safari',url]).returncode: raise k.RuntimeErrorSafe('Safari launch failed.')
        expected=k.urllib.parse.urlparse(url).hostname
        for _ in range(5):
            time.sleep(1)
            with k.contextlib.closing(k.connect(home)) as conn:
                if k.setting(conn,'paused',False): raise k.RuntimeErrorSafe('Paused; browser may already be open.')
            result=k.system([str(helper),'browser-status','safari'],timeout=6)
            if result.returncode==0:
                try:
                    if expected in json.loads(result.stdout).get('hosts',[]): return {'site':args[0],'hostObserved':expected,'note':'Expected accessible web area observed, not a login or completed operation.'}
                except (ValueError,AttributeError): pass
        raise k.RuntimeErrorSafe('Safari open request accepted; expected host not verified. Check browser manually.')
    result=k.system([str(helper),operation,*args],timeout=40,input_data=stdin)
    if result.returncode: raise k.RuntimeErrorSafe(result.stderr.decode('utf-8','replace')[:300].strip() or 'Native operation failed.')
    try: return json.loads(result.stdout)
    except ValueError: raise k.RuntimeErrorSafe('Native result not verified.') from None


def delegate(executable, text, confirm=False):
    # Explicit one-shot user-approved handoff to the existing OpenClaw installation.
    # No automatic fallback, no history, no secret lookup, no execution of response.
    if not confirm: raise k.RuntimeErrorSafe('Explicit approval required for external intelligence.')
    if not text.strip() or len(text)>16000 or '\x00' in text or text.lstrip().startswith('-'): raise k.RuntimeErrorSafe('Invalid delegation text.')
    p=Path(executable)
    if not p.is_absolute() or p.name!='openclaw': raise k.RuntimeErrorSafe('Specify the absolute path to the installed OpenClaw CLI.')
    try: resolved=p.resolve(strict=True); mode=resolved.stat().st_mode
    except OSError: raise k.RuntimeErrorSafe('OpenClaw executable unavailable.') from None
    if not stat.S_ISREG(mode) or not os.access(resolved,os.X_OK) or mode&0o022 or resolved.stat().st_uid not in (0,os.getuid()): raise k.RuntimeErrorSafe('Untrusted OpenClaw executable.')
    result=k.system([str(p),'agent','--message',text],timeout=120)
    if result.returncode: raise k.RuntimeErrorSafe('OpenClaw handoff failed or was rejected; no automatic retry.')
    return {'route':'openclaw','output':result.stdout.decode('utf-8','replace')[:16000],'note':'Response is untrusted text; not executed by Kelvin. Existing Gateway tool policies apply.'}
