"""Optional user-authorized Telegram account reader. Never sends, marks read or imports Desktop sessions."""
import asyncio,contextlib,json,os,re,sys,time
from pathlib import Path
import kelvin_runtime as k

def init(conn):
    conn.execute('CREATE TABLE IF NOT EXISTS tg_account_cursor (chat INTEGER PRIMARY KEY, last_id INTEGER NOT NULL)')
    conn.execute('CREATE TABLE IF NOT EXISTS tg_account_events (chat INTEGER NOT NULL, message INTEGER NOT NULL, matched INTEGER NOT NULL, created REAL NOT NULL, notified INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(chat,message))')

def configure(conn, chats, all_private, only_matches):
    if bool(chats)==bool(all_private) or len(chats)>100 or any(type(c)!=int or c<=0 for c in chats): raise k.RuntimeErrorSafe('Select positive private peer IDs or explicitly allow all private chats.')
    init(conn)
    if not k.setting(conn,'telegram_account_uid'): raise k.RuntimeErrorSafe('Authorize your Telegram account first.')
    with k.transaction(conn):
        if k.setting(conn,'telegram_account_enabled',False): raise k.RuntimeErrorSafe('Disable account monitoring before changing scope.')
        conn.execute('DELETE FROM tg_account_cursor')
        conn.execute('DELETE FROM tg_account_events')
        k.set_setting(conn,'telegram_account_config',{'chats':sorted(set(chats)),'all_private':all_private,'only_matches':only_matches})
        k.set_setting(conn,'telegram_account_started',time.time())
        k.set_setting(conn,'telegram_account_round',0)
        k.set_setting(conn,'telegram_account_baselined',False)
        k.set_setting(conn,'telegram_account_enabled',True)
        k.set_setting(conn,'telegram_account_error',None)

def allowed(config,chat): return type(chat)==int and chat>0 and (config['all_private'] or chat in config['chats'])

def ingest(conn,config,chat,rows,baseline=False):
    init(conn)
    if not allowed(config,chat): return
    with k.transaction(conn):
        if k.setting(conn,'paused',False) or not k.setting(conn,'telegram_account_enabled',False) or k.setting(conn,'telegram_account_config')!=config: return
        last=conn.execute('SELECT last_id FROM tg_account_cursor WHERE chat=?',(chat,)).fetchone()
        cursor=last[0] if last else 0
        for msg in sorted(rows,key=lambda m:m['id']):
            mid=msg['id']
            if type(mid)!=int or mid<=cursor: continue
            if not baseline and not msg['out'] and not msg.get('bot',False):
                matched=any(x in (msg.get('text') or '').casefold() for x in k.KEYWORDS)
                if matched or not config['only_matches']:
                    conn.execute('INSERT OR IGNORE INTO tg_account_events(chat,message,matched,created) VALUES(?,?,?,?)',(chat,mid,int(matched),time.time()))
            cursor=mid
        conn.execute('INSERT INTO tg_account_cursor VALUES(?,?) ON CONFLICT(chat) DO UPDATE SET last_id=excluded.last_id',(chat,cursor))

def client(home):
    try: from telethon import TelegramClient
    except ImportError: raise k.RuntimeErrorSafe('Install the optional pinned Telethon dependency in the Runtime Python environment.') from None
    api_id=k.secret('Kelvin Runtime Telegram API ID'); api_hash=k.secret('Kelvin Runtime Telegram API Hash')
    if not re.fullmatch(r'[1-9][0-9]{0,9}',api_id) or not re.fullmatch(r'[a-fA-F0-9]{32}',api_hash): raise k.RuntimeErrorSafe('Invalid Telegram API credentials.')
    session=home/'telegram-user.session'
    if session.is_symlink() or (session.exists() and (session.stat().st_uid!=os.getuid() or session.stat().st_mode&0o077)): raise k.RuntimeErrorSafe('Unsafe Telegram session file.')
    return TelegramClient(str(session),int(api_id),api_hash,receive_updates=False,timeout=8,request_retries=0,connection_retries=0,flood_sleep_threshold=0)

@contextlib.contextmanager
def session_lock(home):
    import fcntl
    with (home/'telegram-user.lock').open('a') as lock:
        try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError: raise k.RuntimeErrorSafe('Telegram user session busy.') from None
        yield

async def login_async(home):
    c=client(home)
    try:
        await c.start()  # explicit interactive login; code and 2FA never enter Kelvin chat
        me=await c.get_me()
        if not me or me.bot: raise k.RuntimeErrorSafe('Personal user account required.')
        return me.id
    finally: await c.disconnect()

def login(conn,home):
    if not sys.stdin.isatty() or not sys.stdout.isatty(): raise k.RuntimeErrorSafe('Interactive Terminal required.')
    if k.setting(conn,'telegram_account_enabled',False): raise k.RuntimeErrorSafe('Disable monitoring before login.')
    with session_lock(home):
        uid=asyncio.run(login_async(home))
        prev=k.setting(conn,'telegram_account_uid')
        if prev!=uid:
            init(conn);conn.execute('DELETE FROM tg_account_cursor');conn.execute('DELETE FROM tg_account_events')
        k.set_setting(conn,'telegram_account_uid',uid)
    print('Telegram account authorized. Scope is not enabled.')

async def poll_async(conn,home,config):
    c=client(home)
    try:
        await c.connect()
        if not await c.is_user_authorized(): raise k.RuntimeErrorSafe('Telegram login required.')
        me=await c.get_me()
        if me.bot or me.id!=k.setting(conn,'telegram_account_uid'): raise k.RuntimeErrorSafe('Telegram account changed; authorize explicitly.')
        # Limit per cycle; process new peers first, then older peers on subsequent cycles.
        dialogs=await c.get_dialogs(limit=None)
        peers=[d for d in dialogs if d.is_user and not d.entity.bot and d.id!=me.id and allowed(config,d.id)]
        start=k.setting(conn,'telegram_account_round',0)%max(1,len(peers)); batch=(peers[start:]+peers[:start])[:30]
        for d in batch:
            if k.setting(conn,'paused',False) or not k.setting(conn,'telegram_account_enabled',False) or k.setting(conn,'telegram_account_config')!=config: return
            row=conn.execute('SELECT last_id FROM tg_account_cursor WHERE chat=?',(d.id,)).fetchone()
            if row is None:
                # No historical ingestion when enabling scope; new private conversations after baseline are captured below.
                mid=d.message.id if d.message else 0
                if d.message and d.message.date.timestamp()>=k.setting(conn,'telegram_account_started',0):
                    from datetime import datetime,timezone
                    messages=await c.get_messages(d.input_entity,offset_date=datetime.fromtimestamp(k.setting(conn,'telegram_account_started',0),timezone.utc),reverse=True,limit=100)
                    rows=[{'id':m.id,'out':bool(m.out),'text':m.message or ''} for m in messages if m.date.timestamp()>=k.setting(conn,'telegram_account_started',0)]
                    if rows: ingest(conn,config,d.id,rows)
                    else: ingest(conn,config,d.id,[{'id':mid,'out':True}],baseline=True)
                else: ingest(conn,config,d.id,[{'id':mid,'out':True}],baseline=True)
                continue
            if d.message and d.message.id<=row[0]: continue
            messages=await c.get_messages(d.input_entity,min_id=row[0],reverse=True,limit=100)
            ingest(conn,config,d.id,[{'id':m.id,'out':bool(m.out),'text':m.message or ''} for m in messages])
        k.set_setting(conn,'telegram_account_round',start+len(batch))
        if len(peers)<=30 or start+len(batch)>=len(peers): k.set_setting(conn,'telegram_account_baselined',True)
    finally: await c.disconnect()

def poll(conn,home):
    init(conn)
    config=k.setting(conn,'telegram_account_config')
    if not config: raise k.RuntimeErrorSafe('Telegram account scope missing.')
    with session_lock(home):
        try: asyncio.run(asyncio.wait_for(poll_async(conn,home,config),timeout=35))
        except k.RuntimeErrorSafe: raise
        except Exception: raise k.RuntimeErrorSafe('Telegram account connection failed; check login or rate limit.') from None
    if sys.platform=='darwin' and k.setting(conn,'telegram_account_enabled',False) and not k.setting(conn,'paused',False):
        rows=conn.execute('SELECT chat,message,matched FROM tg_account_events WHERE notified=0 LIMIT 20').fetchall()
        if rows and k.system(['/usr/bin/osascript','-e',f'display notification "New private messages: {len(rows)}. Umrah keywords: {sum(r[2] for r in rows)}." with title "Kelvin"']).returncode==0:
            conn.executemany('UPDATE tg_account_events SET notified=1 WHERE chat=? AND message=?',[(r[0],r[1]) for r in rows])
    conn.execute('DELETE FROM tg_account_events WHERE created<?',(time.time()-7*86400,))

def events(conn):
    init(conn);return [dict(r) for r in conn.execute('SELECT * FROM tg_account_events ORDER BY created DESC LIMIT 50')]
