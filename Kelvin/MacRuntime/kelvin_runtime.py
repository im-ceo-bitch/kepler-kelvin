#!/usr/bin/env python3
"""Kelvin local execution service. No model, no inbound network listener, no shell."""
import argparse
import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import sqlite3
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

APPS = {'telegram': ['ru.keepcoder.Telegram', 'org.telegram.desktop'],
        'safari': ['com.apple.Safari'], 'finder': ['com.apple.finder'],
        'xcode': ['com.apple.dt.Xcode'], 'chatgpt': ['com.openai.chat']}
SITES = {'chatgpt': 'https://chatgpt.com/', 'cloudflare': 'https://dash.cloudflare.com/',
         'appstore': 'https://appstoreconnect.apple.com/', 'github': 'https://github.com/'}
KEYCHAIN_ACCOUNT = 'kelvin-local-runtime'
KEYWORDS = ('умра', 'umra', 'umrah', 'умрa', 'нарх', 'цена', 'стоимость', 'қанча', 'qancha', 'necha')
MAX_REPLY = 2_000_000

class RuntimeErrorSafe(Exception):
    pass

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def default_home():
    return Path.home() / 'Library' / 'Application Support' / 'Kelvin' / 'MacRuntime'


def connect(home):
    os.umask(0o077)
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    if home.is_symlink() or home.stat().st_uid != os.getuid() or home.stat().st_mode & 0o077:
        raise RuntimeErrorSafe('Runtime directory must be private and owned by the current user.')
    db = home / 'runtime.sqlite3'
    if db.is_symlink() or (db.exists() and (db.stat().st_uid != os.getuid() or db.stat().st_mode & 0o077)):
        raise RuntimeErrorSafe('Unsafe database path or permissions.')
    conn = sqlite3.connect(db, timeout=8, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute('PRAGMA journal_mode=WAL')
    conn.execute('PRAGMA busy_timeout=8000')
    conn.executescript('''CREATE TABLE IF NOT EXISTS jobs(id INTEGER PRIMARY KEY, kind TEXT NOT NULL, args TEXT NOT NULL, state TEXT NOT NULL, result TEXT, created REAL NOT NULL, updated REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS schedules(id INTEGER PRIMARY KEY, kind TEXT NOT NULL, args TEXT NOT NULL, interval INTEGER NOT NULL, next_due REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS telegram_events(update_id INTEGER PRIMARY KEY, chat_id TEXT NOT NULL, matched INTEGER NOT NULL, created REAL NOT NULL, notified INTEGER NOT NULL DEFAULT 0);
    ''')
    return conn

@contextlib.contextmanager
def transaction(conn):
    conn.execute('BEGIN IMMEDIATE')
    try:
        yield
        conn.execute('COMMIT')
    except BaseException:
        conn.execute('ROLLBACK')
        raise


@contextlib.contextmanager
def gui_lock(home):
    fd=os.open(home/'gui.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,'w') as lock:
        try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError: raise RuntimeErrorSafe('Another Kelvin GUI operation is running; no action taken.') from None
        yield


def setting(conn, key, default=None):
    row = conn.execute('SELECT value FROM settings WHERE key=?', (key,)).fetchone()
    return json.loads(row[0]) if row else default


def set_setting(conn, key, value):
    conn.execute('INSERT INTO settings VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value', (key, json.dumps(value)))


def validate(kind, args):
    if not isinstance(args, list) or any(not isinstance(a, str) for a in args):
        raise RuntimeErrorSafe('Invalid arguments.')
    if kind == 'workflow' and len(args)==1:
        from autonomy import validate_steps
        try: validate_steps(json.loads(args[0])); return
        except (ValueError, TypeError): raise RuntimeErrorSafe('Invalid workflow.') from None
    if kind == 'asc' and len(args)==1 and re.fullmatch(r'[1-9][0-9]{0,19}',args[0]): return
    if kind == 'status' and not args: return
    if kind == 'open' and len(args) == 1 and args[0] in APPS: return
    if kind == 'site' and len(args) == 1 and args[0] in SITES: return
    if kind == 'github' and len(args) == 2 and all(re.fullmatch(r'[A-Za-z0-9_.-]{1,100}', a) and a not in ('.','..') for a in args[0].split('/')) and args[0].count('/') == 1 and re.fullmatch(r'[a-fA-F0-9]{40}', args[1]): return
    if kind == 'cloudflare' and len(args) == 1 and re.fullmatch(r'[a-fA-F0-9]{32}', args[0]): return
    raise RuntimeErrorSafe('Unknown or invalid skill. Use help; no arbitrary shell commands are accepted.')


def parse_command(text):
    """Only explicit, complete phrases; unrecognized text never executes."""
    text = ' '.join(text.strip().split())
    phrases = {'статус mac': ('status', []), 'статус macbook': ('status', []),
               'открой telegram': ('open', ['telegram']), 'открой телеграм': ('open', ['telegram']),
               'открой chatgpt': ('site', ['chatgpt']), 'открой cloudflare': ('site', ['cloudflare']),
               'открой app store connect': ('site', ['appstore']), 'открой safari': ('open', ['safari']),
               'открой finder': ('open', ['finder']), 'открой xcode': ('open', ['xcode']),
               'open telegram': ('open', ['telegram']), 'open chatgpt': ('site', ['chatgpt'])}
    if text.lower() in phrases: return phrases[text.lower()]
    parts = text.split()
    if not parts or not parts[0].startswith('/'): raise RuntimeErrorSafe('Command not recognized; no action taken.')
    kind, args = parts[0][1:].lower(), parts[1:]
    validate(kind, args)
    return kind, args


def enqueue(conn, kind, args):
    validate(kind, args)
    now = time.time()
    with transaction(conn):
        if setting(conn, 'paused', False): raise RuntimeErrorSafe('Runtime paused; resume before submitting.')
        if conn.execute("SELECT count(*) FROM jobs WHERE state IN ('queued','running')").fetchone()[0] >= 100:
            raise RuntimeErrorSafe('Queue full.')
        return conn.execute('INSERT INTO jobs(kind,args,state,created,updated) VALUES(?,?,?,?,?)', (kind,json.dumps(args),'queued',now,now)).lastrowid


def add_schedule(conn, kind, args, interval):
    validate(kind,args)
    if kind not in ('status','github','cloudflare','asc') or not 60 <= interval <= 86400:
        raise RuntimeErrorSafe('Only read-only skills can recur; interval 60–86400 seconds.')
    with transaction(conn):
        if conn.execute('SELECT count(*) FROM schedules').fetchone()[0]>=20: raise RuntimeErrorSafe('Schedule limit reached.')
        return conn.execute('INSERT INTO schedules(kind,args,interval,next_due) VALUES(?,?,?,?)',(kind,json.dumps(args),interval,time.time())).lastrowid


def dispatch_schedules(conn, now=None):
    now=time.time() if now is None else now
    with transaction(conn):
        if setting(conn,'paused',False): return
        for row in conn.execute('SELECT * FROM schedules WHERE next_due<=? ORDER BY id',(now,)).fetchall():
            if conn.execute("SELECT count(*) FROM jobs WHERE state IN ('queued','running')").fetchone()[0]>=100: break
            pending=conn.execute("SELECT 1 FROM jobs WHERE kind=? AND args=? AND state IN ('queued','running')",(row['kind'],row['args'])).fetchone()
            if not pending:
                conn.execute('INSERT INTO jobs(kind,args,state,created,updated) VALUES(?,?,?,?,?)',(row['kind'],row['args'],'queued',now,now))
            conn.execute('UPDATE schedules SET next_due=? WHERE id=?',(now+row['interval'],row['id']))


def claim(conn):
    with transaction(conn):
        if setting(conn, 'paused', False): return None
        row = conn.execute("SELECT * FROM jobs WHERE state='queued' ORDER BY id LIMIT 1").fetchone()
        if row:
            conn.execute("UPDATE jobs SET state='running',updated=? WHERE id=?", (time.time(),row['id']))
        return row


def recover(conn):
    # Never automatically replay an operation whose side effect may already have happened.
    conn.execute("UPDATE jobs SET state='interrupted',result='Outcome not verified; submit again only after checking.',updated=? WHERE state='running'", (time.time(),))


    if conn.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='workflow_runs'").fetchone():
        conn.execute("UPDATE workflow_runs SET state='interrupted',result='Effect not verified' WHERE state='running'")

def finish(conn, job_id, state, result):
    conn.execute("UPDATE jobs SET state=?,result=?,updated=? WHERE id=? AND state='running'", (state,result[:4000],time.time(),job_id))


def system(args, timeout=8, input_data=None):
    try:
        return subprocess.run(args, input=input_data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired):
        raise RuntimeErrorSafe('System operation unavailable or timed out; effect not verified.') from None


def secret(service):
    result = system(['/usr/bin/security','find-generic-password','-a',KEYCHAIN_ACCOUNT,'-s',service,'-w'])
    if result.returncode != 0: raise RuntimeErrorSafe('Credential unavailable in macOS Keychain.')
    value = result.stdout.decode('utf-8').strip()
    if not value or len(value)>512 or any(ord(c)<33 or ord(c)>126 for c in value): raise RuntimeErrorSafe('Invalid credential.')
    return value


def http_json(url, headers=None, data=None, timeout=12):
    # Only callers with fixed service origins; no redirects or arbitrary URLs.
    req = urllib.request.Request(url, headers=headers or {}, data=data)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    try:
        with opener.open(req,timeout=timeout) as response:
            raw = response.read(MAX_REPLY+1)
            if len(raw)>MAX_REPLY: raise RuntimeErrorSafe('Response too large.')
            return json.loads(raw)
    except urllib.error.HTTPError as e:
        raise RuntimeErrorSafe(f'Service HTTP {e.code}; check authorization or rate limit.') from None
    except (OSError, ValueError, UnicodeError):
        raise RuntimeErrorSafe('Service unavailable or invalid response.') from None


def execute(kind,args):
    validate(kind,args)
    if kind == 'status':
        import platform
        return f'{platform.system()} {platform.release()} · {platform.machine()} · local runtime active; no model used.'
    if sys.platform != 'darwin' and kind in ('open','site'):
        raise RuntimeErrorSafe('Mac GUI skill requires macOS.')
    if kind in ('open','site'):
        candidates = ([['/usr/bin/open', '-b', bundle] for bundle in APPS[args[0]]] if kind=='open' else [['/usr/bin/open', SITES[args[0]]]])
        for cmd in candidates:
            if system(cmd).returncode == 0: return 'macOS accepted the open request; window contents not verified.'
        raise RuntimeErrorSafe('Application not available or open request rejected.')
    if kind == 'asc':
        from asc import check
        return check(args[0])
    if kind == 'github':
        repo,sha=args
        token=secret('Kelvin Runtime GitHub')
        q=urllib.parse.urlencode({'head_sha':sha,'per_page':30})
        result=http_json(f'https://api.github.com/repos/{repo}/actions/runs?{q}',{'Authorization':'Bearer '+token,'Accept':'application/vnd.github+json','User-Agent':'Kelvin-Local-Runtime'})
        runs=result.get('workflow_runs')
        if not isinstance(runs,list) or any(r.get('head_sha','').lower()!=sha.lower() for r in runs): raise RuntimeErrorSafe('Workflow response not verified.')
        lines=[f"Run {int(r['id'])}: {r['status']} / {r.get('conclusion') or 'pending'}" for r in runs]
        return '\n'.join([f'Latest {len(runs)} runs for selected commit (not a build guarantee).']+lines)
    if kind == 'cloudflare':
        token=secret('Kelvin Runtime Cloudflare')
        result=http_json('https://api.cloudflare.com/client/v4/zones/'+args[0],{'Authorization':'Bearer '+token})
        zone=result.get('result')
        if result.get('success') is not True or not isinstance(zone,dict) or zone.get('id')!=args[0]: raise RuntimeErrorSafe('Zone response not verified.')
        return 'Zone status: '+str(zone.get('status','unknown'))+'; read-only check, not uptime verification.'
    raise RuntimeErrorSafe('Unknown skill.')


def configure_telegram(conn, chats, connection, only_matches, all_business=False):
    if (not chats and not (all_business and connection)) or (all_business and (not connection or chats)) or len(chats)>100 or any(not re.fullmatch(r'-?[1-9][0-9]{0,18}', c) for c in chats): raise RuntimeErrorSafe('Explicit numeric chat allowlist required.')
    if connection and not re.fullmatch(r'[A-Za-z0-9_-]{1,256}',connection): raise RuntimeErrorSafe('Invalid business connection ID.')
    with transaction(conn):
        # Changing scope requires a stopped monitor. Retain offset; never replay old updates.
        if setting(conn,'telegram_enabled',False): raise RuntimeErrorSafe('Disable monitoring before changing its scope.')
        set_setting(conn,'telegram_config',{'chats':chats,'connection':connection,'only_matches':only_matches,'all_business':all_business})
        set_setting(conn,'telegram_enabled',True)
        set_setting(conn,'telegram_error',None)


def consume_updates(conn, updates, config):
    if not isinstance(updates,list) or len(updates)>100: raise RuntimeErrorSafe('Invalid Telegram response.')
    if any(not isinstance(u,dict) or type(u.get('update_id')) is not int or u['update_id']<0 for u in updates): raise RuntimeErrorSafe('Invalid Telegram update identifier.')
    with transaction(conn):
        # A disable or scope change while a poll was in flight must not ingest its results.
        if setting(conn,'paused',False) or not setting(conn,'telegram_enabled',False) or setting(conn,'telegram_config')!=config: return
        offset=setting(conn,'telegram_offset',0)
        for update in sorted(updates,key=lambda u:u['update_id']):
            uid=update['update_id']
            if uid<offset: continue
            msg=update.get('business_message') if config['connection'] else update.get('message')
            if isinstance(msg,dict) and (not config['connection'] or msg.get('business_connection_id')==config['connection']):
                chat=str((msg.get('chat') or {}).get('id',''))
                sender=msg.get('from') or {}
                # For a private business conversation, inbound sender must be the chat peer.
                inbound=not config['connection'] or (bool(re.fullmatch(r'[1-9][0-9]{0,18}',chat)) and str(sender.get('id',''))==chat and (msg.get('chat') or {}).get('type')=='private')
                if (chat in config['chats'] or config.get('all_business',False)) and inbound and not sender.get('is_bot',False):
                    text=msg.get('text') or msg.get('caption') or ''
                    matched=any(word in str(text).casefold() for word in KEYWORDS)
                    if matched or not config['only_matches']:
                        conn.execute('INSERT OR IGNORE INTO telegram_events(update_id,chat_id,matched,created) VALUES(?,?,?,?)',(uid,chat,int(matched),time.time()))
            offset=max(offset,uid+1)
        set_setting(conn,'telegram_offset',offset)


def poll_telegram(conn):
    config=setting(conn,'telegram_config')
    if not config: raise RuntimeErrorSafe('Telegram configuration missing.')
    token=secret('Kelvin Runtime Telegram')
    if not re.fullmatch(r'[0-9]+:[A-Za-z0-9_-]+',token): raise RuntimeErrorSafe('Invalid Telegram bot token.')
    # Dedicated bot only: no webhook removal, no outgoing messages, no changes to existing OpenClaw.
    bot_id=token.split(':',1)[0]
    with transaction(conn):
        existing=setting(conn,'telegram_bot_id')
        if existing is not None and existing!=bot_id: raise RuntimeErrorSafe('Different bot detected; use a separate runtime profile to avoid offset conflicts.')
        set_setting(conn,'telegram_bot_id',bot_id)
    params={'offset':setting(conn,'telegram_offset',0),'timeout':0,'limit':50,'allowed_updates':['business_message'] if config['connection'] else ['message']}
    result=http_json('https://api.telegram.org/bot'+token+'/getUpdates',{'Content-Type':'application/json'},json.dumps(params).encode(),timeout=8)
    if result.get('ok') is not True: raise RuntimeErrorSafe('Telegram polling rejected.')
    consume_updates(conn,result.get('result'),config)


def notify_pending(conn):
    if sys.platform!='darwin': return
    if setting(conn,'paused',False) or not setting(conn,'telegram_enabled',False): return
    rows=conn.execute('SELECT update_id,matched FROM telegram_events WHERE notified=0 ORDER BY update_id LIMIT 20').fetchall()
    if not rows: return
    # No customer message or credentials sent to AppleScript or persisted.
    matches=sum(r['matched'] for r in rows)
    script=f'display notification "New messages: {len(rows)}. Umrah keywords: {matches}. Open Kelvin journal." with title "Kelvin"'
    if system(['/usr/bin/osascript','-e',script]).returncode==0:
        conn.executemany('UPDATE telegram_events SET notified=1 WHERE update_id=?',[(r['update_id'],) for r in rows])


def run_worker(conn,home,once=False):
    next_account=0; account_backoff=30
    lockpath=home/'worker.lock'
    fd=os.open(lockpath,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,'w') as lock:
        try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError: raise RuntimeErrorSafe('Worker already running.') from None
        recover(conn)
        stopping=False
        def stop(*_):
            nonlocal stopping
            stopping=True
        signal.signal(signal.SIGTERM,stop); signal.signal(signal.SIGINT,stop)
        next_poll=0; backoff=5; next_cleanup=0; next_learning=0
        while not stopping:
            set_setting(conn,'heartbeat',time.time())
            if time.monotonic()>=next_cleanup:
                cutoff=time.time()-30*86400
                conn.execute("DELETE FROM jobs WHERE updated<? AND state NOT IN ('queued','running')",(cutoff,))
                conn.execute('DELETE FROM telegram_events WHERE created<?',(cutoff,))
                if conn.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='workflow_runs'").fetchone():
                    conn.execute('DELETE FROM workflow_runs WHERE job_id NOT IN (SELECT id FROM jobs)')
                next_cleanup=time.monotonic()+3600
            dispatch_schedules(conn)
            job=claim(conn)
            if job:
                try:
                    if stopping or setting(conn,'paused',False): finish(conn,job['id'],'interrupted','Stopped before execution.')
                    else:
                        if job['kind']=='workflow':
                            from autonomy import run_workflow
                            result=run_workflow(conn,job['id'],json.loads(json.loads(job['args'])[0]),home)
                        elif job['kind'] in ('open','site'):
                            with gui_lock(home): result=execute(job['kind'],json.loads(job['args']))
                        else: result=execute(job['kind'],json.loads(job['args']))
                        finish(conn,job['id'],'succeeded',result)
                except RuntimeErrorSafe as e: finish(conn,job['id'],'failed',str(e))
                except Exception: finish(conn,job['id'],'failed','Unexpected failure; outcome not verified.')
            if not stopping and not setting(conn,'paused',False) and setting(conn,'telegram_enabled',False) and time.monotonic()>=next_poll:
                try:
                    poll_telegram(conn); notify_pending(conn); set_setting(conn,'telegram_error',None); backoff=5
                except RuntimeErrorSafe as e:
                    set_setting(conn,'telegram_error',str(e)); backoff=min(backoff*2,300)
                except Exception:
                    set_setting(conn,'telegram_error','Invalid or unavailable Telegram response.'); backoff=min(backoff*2,300)
                next_poll=time.monotonic()+backoff
            if not stopping and not setting(conn,'paused',False) and setting(conn,'telegram_account_enabled',False) and time.monotonic()>=next_account:
                try:
                    import telegram_account as t
                    t.poll(conn,home);set_setting(conn,'telegram_account_error',None);account_backoff=30
                except Exception:
                    set_setting(conn,'telegram_account_error','Account poll failed; check local login, dependency, or rate limit.');account_backoff=min(account_backoff*2,600)
                next_account=time.monotonic()+account_backoff
            if not stopping and not setting(conn,'paused',False) and setting(conn,'instant_notifications',False) and time.monotonic()>=next_learning:
                try:
                    import adaptive_learning as al
                    al.notify_suggestions(conn);set_setting(conn,'instant_notification_error',None)
                except Exception:
                    set_setting(conn,'instant_notification_error','Learning suggestion notification unavailable; inspect local suggestions.')
                next_learning=time.monotonic()+300
            if once: break
            time.sleep(0.5 if job else 1)
        set_setting(conn,'heartbeat',0)


def main(argv=None):
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--home',type=Path,default=default_home())
    sub=p.add_subparsers(dest='action',required=True)
    s=sub.add_parser('submit'); s.add_argument('command')
    s=sub.add_parser('worker'); s.add_argument('--once',action='store_true')
    sub.add_parser('status'); sub.add_parser('jobs'); sub.add_parser('pause'); sub.add_parser('resume')
    s=sub.add_parser('cancel'); s.add_argument('id',type=int)
    s=sub.add_parser('telegram-enable'); s.add_argument('--chat',action='append',default=[]); s.add_argument('--all-business-chats',action='store_true'); s.add_argument('--business-connection'); s.add_argument('--only-matches',action='store_true')
    sub.add_parser('telegram-disable'); sub.add_parser('events')
    sub.add_parser('telegram-account-login')
    s=sub.add_parser('telegram-account-enable'); s.add_argument('--chat',type=int,action='append',default=[]); s.add_argument('--all-private',action='store_true'); s.add_argument('--only-matches',action='store_true'); s.add_argument('--confirm',action='store_true',required=True)
    sub.add_parser('telegram-account-disable'); sub.add_parser('telegram-account-events'); sub.add_parser('telegram-account-status')
    s=sub.add_parser('schedule'); s.add_argument('--every',type=int,required=True); s.add_argument('command')
    sub.add_parser('schedules'); s=sub.add_parser('unschedule'); s.add_argument('id',type=int)
    s=sub.add_parser('chatgpt-draft'); s.add_argument('--confirm',action='store_true',required=True)
    s=sub.add_parser('chat'); s.add_argument('text',nargs='?'); s.add_argument('--allow-external',action='store_true')
    s=sub.add_parser('model-config'); s.add_argument('--mode',choices=['private','adaptive','manual'],required=True); s.add_argument('models',nargs='+'); s.add_argument('--confirm',action='store_true',required=True)
    s=sub.add_parser('bridge-pair'); s.add_argument('workspace'); s.add_argument('--allow-launch',action='store_true'); s.add_argument('--confirm',action='store_true',required=True)
    sub.add_parser('bridge-revoke'); sub.add_parser('bridge-serve')
    sub.add_parser('model-status'); sub.add_parser('model-disable')
    s=sub.add_parser('ask-chatgpt'); s.add_argument('--confirm',action='store_true',required=True)
    s=sub.add_parser('run-plan'); s.add_argument('--confirm',action='store_true',required=True)
    s=sub.add_parser('workflow-save'); s.add_argument('name'); s.add_argument('commands',nargs='+'); s.add_argument('--confirm',action='store_true',required=True)
    s=sub.add_parser('workflow-learn'); s.add_argument('name'); s.add_argument('ids',nargs='+',type=int); s.add_argument('--confirm',action='store_true',required=True)
    s=sub.add_parser('workflow-delete'); s.add_argument('name'); s.add_argument('--confirm',action='store_true',required=True)
    s=sub.add_parser('native'); s.add_argument('--confirm',action='store_true'); s.add_argument('operation'); s.add_argument('parameters',nargs='*')
    s=sub.add_parser('delegate'); s.add_argument('--executable',required=True); s.add_argument('--confirm',action='store_true',required=True)
    import learning as l
    l.register(sub)
    args=p.parse_args(argv)
    try:
        conn=connect(args.home)
        with contextlib.closing(conn):
            if args.action.startswith('learn-'):
                print(json.dumps(l.cli(conn,args),ensure_ascii=False))
            elif args.action.startswith('bridge-'):
                import bridge as b
                if args.action=='bridge-pair':
                    if not sys.stdout.isatty(): raise RuntimeErrorSafe('Pairing requires an interactive terminal.')
                    print(b.pair(conn,args.workspace,args.allow_launch))
                elif args.action=='bridge-revoke': set_setting(conn,'bridge_pair',{})
                else: b.serve(args.home)
            elif args.action.startswith('telegram-account-'):
                import telegram_account as t
                if args.action=='telegram-account-login': t.login(conn,args.home)
                elif args.action=='telegram-account-enable': t.configure(conn,args.chat,args.all_private,args.only_matches)
                elif args.action=='telegram-account-disable': set_setting(conn,'telegram_account_enabled',False)
                elif args.action=='telegram-account-events': print(json.dumps(t.events(conn),ensure_ascii=False))
                else: print(json.dumps({'enabled':setting(conn,'telegram_account_enabled',False),'error':setting(conn,'telegram_account_error'),'scope':setting(conn,'telegram_account_config')}))
            elif args.action in ('model-config','model-status','model-disable','ask-chatgpt','run-plan'):
                import intelligence as i
                if args.action=='model-config': i.configure(conn,args.models,args.mode)
                elif args.action=='model-status': print(json.dumps(setting(conn,'model_policy',{})))
                elif args.action=='model-disable': set_setting(conn,'model_policy',{})
                elif args.action=='ask-chatgpt': print(json.dumps(i.infer(conn,sys.stdin.read(16001),external=True,only='openai'),ensure_ascii=False))
                else:
                    import autonomy as a
                    try: steps=a.validate_steps(json.loads(sys.stdin.read(16001)))
                    except ValueError: raise RuntimeErrorSafe('Invalid plan JSON.') from None
                    print(json.dumps({'route':'local','job_id':enqueue(conn,'workflow',[json.dumps(steps)]),'state':'queued'}))
            elif args.action in ('chat','workflow-save','workflow-learn','workflow-delete','native','delegate'):
                import autonomy as a
                if args.action=='chat':
                    import intelligence as i
                    print(json.dumps(i.route(conn,args.text if args.text is not None else sys.stdin.read(16001),external=args.allow_external),ensure_ascii=False))
                elif args.action=='workflow-save': a.save(conn,args.name,[list(parse_command(c)) for c in args.commands],'manual-review')
                elif args.action=='workflow-learn': a.learn(conn,args.name,args.ids)
                elif args.action=='workflow-delete': a.init(conn); conn.execute('DELETE FROM workflows WHERE name=?',(args.name,))
                elif args.action=='delegate':
                    if setting(conn,'paused',False): raise RuntimeErrorSafe('Runtime paused.')
                    print(json.dumps(a.delegate(args.executable,sys.stdin.read(16001),args.confirm),ensure_ascii=False))
                else: print(json.dumps(a.native(args.home,args.operation,args.parameters,args.confirm,sys.stdin.buffer.read(16001) if args.operation=='type' else None),ensure_ascii=False))
            elif args.action=='submit': print(enqueue(conn,*parse_command(args.command)))
            elif args.action=='worker': run_worker(conn,args.home,args.once)
            elif args.action=='status':
                print(json.dumps({'paused':setting(conn,'paused',False),'worker_recent':time.time()-setting(conn,'heartbeat',0)<60,'telegram_enabled':setting(conn,'telegram_enabled',False),'telegram_error':setting(conn,'telegram_error'),'model_required':False},ensure_ascii=False))
            elif args.action in ('jobs','events','schedules'):
                table={'jobs':'jobs','events':'telegram_events','schedules':'schedules'}[args.action]; column='update_id' if table=='telegram_events' else 'id'
                print(json.dumps([dict(r) for r in conn.execute(f'SELECT * FROM {table} ORDER BY {column} DESC LIMIT 100')],ensure_ascii=False,indent=2))
            elif args.action in ('pause','resume'): set_setting(conn,'paused',args.action=='pause'); print('Applied to new operations; in-flight operations may finish.')
            elif args.action=='cancel':
                n=conn.execute("UPDATE jobs SET state='cancelled',updated=? WHERE id=? AND state='queued'",(time.time(),args.id)).rowcount
                if not n: raise RuntimeErrorSafe('Only queued jobs can be cancelled; running effects cannot be undone.')
            elif args.action=='schedule': print(add_schedule(conn,*parse_command(args.command),args.every))
            elif args.action=='unschedule':
                conn.execute('DELETE FROM schedules WHERE id=?',(args.id,)); print('Schedule removed; existing queued jobs are unchanged.')
            elif args.action=='telegram-enable': configure_telegram(conn,args.chat,args.business_connection,args.only_matches,args.all_business_chats)
            elif args.action=='telegram-disable': set_setting(conn,'telegram_enabled',False)
            elif args.action=='chatgpt-draft':
                if sys.platform!='darwin' or setting(conn,'paused',False): raise RuntimeErrorSafe('Requires active macOS runtime permission.')
                prompt=sys.stdin.read(16001)
                if not prompt.strip() or len(prompt)>16000: raise RuntimeErrorSafe('Draft must contain 1–16000 characters.')
                with gui_lock(args.home):
                    if setting(conn,'paused',False): raise RuntimeErrorSafe('Runtime paused.')
                    execute('site',['chatgpt'])
                    if system(['/usr/bin/pbcopy'],input_data=prompt.encode()).returncode!=0: raise RuntimeErrorSafe('Clipboard write failed.')
                print('Draft copied to clipboard. Paste and review in ChatGPT, then submit manually. Clipboard may sync; clear it when done.')
        return 0
    except RuntimeErrorSafe as e: print(str(e),file=sys.stderr); return 1
    except (OSError,sqlite3.Error): print('Local runtime storage or system unavailable.',file=sys.stderr); return 1

if __name__=='__main__':
    sys.modules['kelvin_runtime']=sys.modules[__name__]
    sys.exit(main())
