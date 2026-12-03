#!/usr/bin/env python3
"""Block 02: owner-side typed adapter to original OpenMausBot APIs. No new agent engine."""
import argparse
import getpass
import json
import os
import re
import sys
import time
import uuid
from pathlib import Path
from urllib.parse import urlencode
import team as t

INSTANCE = re.compile(r'[A-Za-z0-9_-][A-Za-z0-9_.-]{0,199}\Z')
SKILL = re.compile(r'[a-z0-9]+(?:-[a-z0-9]+)*\Z')
HASH = re.compile(r'[a-f0-9]{64}\Z')
SEND = re.compile(r'[A-Za-z0-9_-]{16,80}\Z')
SESSION = re.compile(r'omb_sess_[A-Za-z0-9_-]{16,512}\Z')
MEMORY = re.compile(r'(?:MEMORY\.md|memory/[A-Za-z0-9_-]+\.md)\Z')
SAFE_SETTINGS = {'approvalMode':'ask','computer':'off','browser':False,'composio':False,'alwaysAllow':[], 'mcpServers':[], 'helperModel':False}

def text(value, limit, label, *, empty=False, line=False):
    t.require(isinstance(value,str) and len(value.encode('utf-8'))<=limit and (empty or bool(value.strip())) and '\x00' not in value and (not line or not any(c in value for c in '\r\n')), 'Invalid '+label)
    return value

def matched(value, pattern, label):
    t.require(isinstance(value,str) and pattern.fullmatch(value), 'Invalid '+label)
    return value

def ids(values):
    t.require(1<=len(values)<=4 and len(set(values))==len(values),'Choose 1–4 distinct specialists')
    return [t.checked_id(x) for x in values]

def obj(result,key):
    r=result.get(key); t.require(isinstance(r,dict),'Missing upstream '+key); return r

def rows(result,key):
    r=result.get(key); t.require(isinstance(r,list) and all(isinstance(x,dict) for x in r),'Missing upstream '+key); return r

def input_text(limit=24000,empty=False):
    return text(sys.stdin.read(limit+1),limit,'stdin text',empty=empty)

def selection(instance, model):
    return {'instanceId':matched(instance,INSTANCE,'provider instance'),'model':text(model,500,'model',line=True)}

def summary_bot(b):
    return {k:b[k] for k in ('id','name','title','description','section','modelSelection','busy','hidden','threadId','mainThreadId','approvalMode','computer','browser','chiefOfStaff','tasks','activity','waitingForTeammates') if k in b}

def summary_group(g):
    return {k:g[k] for k in ('id','name','memberIds','threadId','tasks','defaultResponder','busy','dm','working','busyBotId') if k in g}

class Owner:
    def __init__(self,home):
        self.home=home
        h=t.health(home); self.port=h['port']
        s=t.read_json(home/'owner-session.json')
        self.token=matched(s.get('token'),SESSION,'owner token')
        current=self.call('/api/auth/session')
        t.require(current.get('kind')=='session' and current.get('id')==s.get('sessionId') and {'admin','client'}.issubset(set(current.get('scopes',[]))) and current.get('expiresAt',0)>time.time()*1000,'Owner session is invalid or expired; use original owner pairing')
    def call(self,path,method='GET',body=None):
        return t.call(self.port,path,method,body,token=self.token,timeout=60)
    def roster(self):
        return self.call('/api/bots?messages=0')
    def manager(self):
        p=self.home/'binding.json'
        return t.bound(self.home)[0] if p.exists() or p.is_symlink() else None
    def bot(self,bot,worker=True):
        t.checked_id(bot)
        b=obj(self.call('/api/bots/'+bot+'?messages=0'),'bot')
        t.require(b.get('id')==bot and not b.get('hidden'),'Agent is unavailable')
        if worker: t.require(bot!=self.manager() and not (b.get('chiefOfStaff') and str(b.get('name','')).casefold()=='kelvin'),'Kelvin external manager must not execute as an independent bot')
        return b
    def group(self,g):
        t.checked_id(g)
        group=next((x for x in rows(self.roster(),'groups') if x.get('id')==g),None)
        t.require(group is not None and not group.get('dm'),'Unknown team chat')
        t.require(self.manager() not in group.get('memberIds',[]),'External manager cannot be run as a native room member')
        return group
    def models(self):
        entries=rows(self.call('/api/instances'),'instances')
        return [{'instanceId':x.get('instanceId'),'driverKind':x.get('driverKind'),'displayName':x.get('displayName'),'snapshot':{k:x.get('snapshot',{}).get(k) for k in ('state','authenticated')},'models':x.get('models',{})} for x in entries]
    def validate_model(self,instance,model):
        sel=selection(instance,model)
        x=next((x for x in self.models() if x['instanceId']==instance),None)
        t.require(x is not None and x['snapshot'].get('state')=='available' and x['snapshot'].get('authenticated') is not False,'Provider unavailable or not authenticated; no fallback')
        models=x['models']; t.require(model==models.get('default') or any(y.get('id')==model for y in models.get('options',[])),'Model is not offered; no fallback')
        return sel
    def create(self,name,title,instance,model,soul,manager=False):
        name=text(name,100,'name',line=True); title=text(title,200,'title',line=True); soul=text(soul,24000,'instructions')
        t.require(not manager or self.manager() is None,'Manager already bound')
        t.require(manager or name.casefold()!='kelvin','Kelvin name reserved for manager')
        existing=rows(self.roster(),'bots')
        t.require(not manager or not any(b.get('chiefOfStaff') for b in existing),'Existing Chief of Staff found; select it explicitly rather than replacing it')
        t.require(not any(str(b.get('name','')).casefold()==name.casefold() for b in existing),'Agent name already exists; inspect roster before repeating')
        sel=self.validate_model(instance,model)
        settings=dict(SAFE_SETTINGS,soul=soul,chiefOfStaff=manager)
        if manager: settings['toolScope']={'allow':[]}
        result=self.call('/api/bots','POST',{'name':name,'title':title,'modelSelection':sel,'requireAvailableModel':True,'useDefaults':False,'settings':settings})
        b=obj(result,'bot'); t.checked_id(b.get('id'))
        t.require(b.get('modelSelection',{}).get('instanceId')==instance and b.get('modelSelection',{}).get('model')==model,'Agent may have been created with a different selection; inspect roster')
        return {'bot':summary_bot(b),'warnings':result.get('warnings',[]),'managerBindingRequired':manager}
    def bind_manager(self,bot,thread):
        b=self.bot(bot,worker=False)
        t.require(b.get('chiefOfStaff') is True,'Select the dedicated Chief of Staff identity')
        t.require(self.manager() is None,'Manager already bound')
        t.require(not b.get('busy') and not any(x.get('busy') for x in b.get('tasks',[])),'Manager must be idle')
        t.checked_id(thread)
        t.require(any(x.get('threadId')==thread and x.get('archivedAt') is None for x in b.get('tasks',[])),'Choose active manager thread')
        data=self.roster()
        t.require(not any(bot in g.get('memberIds',[]) for g in rows(data,'groups')),'Remove manager from native rooms before binding')
        t.require(not any(x.get('id')!=bot and str(x.get('name','')).casefold()=='kelvin' for x in rows(data,'bots')),'Another Kelvin identity exists')
        updated=obj(self.call('/api/bots/'+bot,'PATCH',dict(SAFE_SETTINGS,name='Kelvin',title='External Chief of Staff',soul='External identity only. Kelvin manages the team via OpenClaw. Do not start independent turns.',toolScope={'allow':[]})),'bot')
        t.require(updated.get('id')==bot and updated.get('chiefOfStaff') is True,'Manager update not confirmed; inspect roster')
        return t.bind(self.home,bot,thread)
    def set_model(self,bot,instance,model):
        b=self.bot(bot); t.require(not b.get('busy') and not any(x.get('busy') for x in b.get('tasks',[])),'Stop active work before switching models')
        sel=self.validate_model(instance,model)
        r=obj(self.call('/api/bots/'+bot,'PATCH',{'modelSelection':sel,'requireAvailableModel':True,'keepThreadModels':False}),'bot')
        t.require(r.get('modelSelection',{}).get('instanceId')==instance and r.get('modelSelection',{}).get('model')==model,'Model switch not confirmed; inspect agent')
        return summary_bot(r)
    def thread_model(self,bot,thread,instance,model):
        b=self.thread(bot,thread); sel=self.validate_model(instance,model)
        t.require(all(sel.get(k)==b.get('modelSelection',{}).get(k) for k in ('instanceId','model')),'Thread must use the specialist default model')
        return self.call('/api/bots/'+bot+'/tasks/'+thread,'PATCH',{'modelSelection':sel,'requireAvailableModel':True,'resetApprovalToAsk':True})
    def profile(self,bot,title,soul,name=None):
        current=self.bot(bot)
        changes={'title':text(title,200,'title',line=True),'soul':text(soul,24000,'instructions')}
        if name is not None:
            name=text(name,100,'name',line=True)
            t.require(name.casefold()!='kelvin','Kelvin name reserved for manager')
            t.require(not any(x.get('id')!=bot and str(x.get('name','')).casefold()==name.casefold() for x in rows(self.roster(),'bots')),'Agent name already exists')
            if current.get('name')!=name: changes['name']=name
        return summary_bot(obj(self.call('/api/bots/'+bot,'PATCH',changes),'bot'))
    def archive(self,bot,hidden):
        t.checked_id(bot); t.require(bot!=self.manager(),'Revoke external binding explicitly first')
        return summary_bot(obj(self.call('/api/bots/'+bot,'PATCH',{'hidden':hidden}),'bot'))
    def skills(self,bot):
        self.bot(bot); return self.call('/api/bots/'+bot+'/skills')
    def skill_install(self,bot,name,description,content):
        self.bot(bot); matched(name,SKILL,'skill name'); t.require(len(name)<=64,'Skill name too long')
        return self.call('/api/bots/'+bot+'/skill-template','POST',{'name':name,'description':text(description,1024,'description',empty=True),'source':'Kelvin reviewed local skill','text':text(content,262144,'skill'), 'enabled':False})
    def skill_toggle(self,bot,name,enabled):
        self.bot(bot); matched(name,SKILL,'skill name'); return self.call('/api/bots/'+bot+'/skills/'+name,'PATCH',{'enabled':enabled})
    def memory(self,bot,path):
        self.bot(bot); matched(path,MEMORY,'memory path')
        return self.call('/api/bots/'+bot+'/memory/file?'+urlencode({'path':path}))
    def memory_write(self,bot,path,expected,content):
        self.bot(bot); matched(path,MEMORY,'memory path'); matched(expected,HASH,'expected hash')
        return self.call('/api/bots/'+bot+'/memory/file','PUT',{'path':path,'text':text(content,262144,'memory',empty=True),'expectedHash':expected})
    def thread(self,bot,thread):
        t.checked_id(thread); b=self.bot(bot)
        t.require(any(x.get('threadId')==thread and x.get('archivedAt') is None for x in b.get('tasks',[])),'Conversation not active or does not belong to agent')
        return b
    def new_thread(self,bot,title):
        self.bot(bot)
        return self.call('/api/bots/'+bot+'/tasks','POST',{'title':text(title,200,'title',line=True),'approvalMode':'ask','select':False})
    def history(self,thread,bot=None,group=None):
        t.checked_id(thread)
        if bot: self.thread(bot,thread)
        else: self.group_thread(group,thread)
        return self.call('/api/threads/'+thread+'/messages?limit=50')
    def group_thread(self,g,thread):
        t.checked_id(thread); group=self.group(g)
        t.require(group.get('threadId')==thread or any(x.get('threadId')==thread for x in group.get('tasks',[])),'Conversation does not belong to room')
        return group
    def send(self,bot,thread,send_id,message):
        b=self.thread(bot,thread); matched(send_id,SEND,'send id')
        task=next(x for x in b['tasks'] if x.get('threadId')==thread)
        model=task.get('modelSelection') or b.get('modelSelection',{})
        t.require(all(model.get(k)==b.get('modelSelection',{}).get(k) for k in ('instanceId','model')),'Thread has a different model; change it explicitly or create a new thread')
        return self.call('/api/bots/'+bot+'/messages','POST',{'threadId':thread,'sendId':send_id,'text':text(message,8000,'message'),'mode':'chat','followUp':'queue'})
    def room_create(self,name,members):
        ids(members)
        for bot in members: self.bot(bot)
        return self.call('/api/groups','POST',{'name':text(name,100,'room name',line=True),'memberIds':members,'setup':{'bulletin':'Kelvin team: reply only when addressed; use assigned role and report evidence.', 'defaultResponder':{'kind':'mentions'}}})
    def room_members(self,g,members):
        self.group(g); ids(members)
        for bot in members: self.bot(bot)
        return self.call('/api/groups/'+g,'PATCH',{'memberIds':members,'defaultResponder':{'kind':'mentions'}})
    def room_send(self,g,thread,send_id,mentions,message):
        group=self.group_thread(g,thread); matched(send_id,SEND,'send id'); ids(mentions)
        t.require(set(mentions)<=set(group.get('memberIds',[])),'Mention must be a room member')
        for bot in group.get('memberIds',[]): self.bot(bot)
        t.require(group.get('defaultResponder',{}).get('kind')=='mentions','Use a mentions-only room')
        return self.call('/api/groups/'+g+'/messages','POST',{'threadId':thread,'sendId':send_id,'mentions':mentions,'text':text(message,8000,'message'),'mode':'chat'})
    def stop(self,kind,entity,thread,turn=None):
        if kind=='bots': self.thread(entity,thread)
        else: self.group_thread(entity,thread)
        payload={'threadId':thread}
        if turn:
            t.require(kind=='bots','Turn id only supported for direct chat'); payload['turnId']=text(turn,200,'turn id',line=True)
        if kind=='groups': payload['stopId']=uuid.uuid4().hex
        return self.call('/api/'+kind+'/'+entity+'/interrupt','POST',payload)
    def respond(self,thread,request,behavior,message=None,reviewed=None):
        t.checked_id(thread); text(request,200,'request id',line=True)
        t.require(behavior in ('allow','deny','answer'),'Invalid response')
        data=self.roster(); owned=any(b.get('id')!=self.manager() and not b.get('hidden') and any(x.get('threadId')==thread and x.get('archivedAt') is None for x in b.get('tasks',[])) for b in rows(data,'bots'))
        if not owned: owned=any(not g.get('dm') and self.manager() not in g.get('memberIds',[]) and (g.get('threadId')==thread or any(x.get('threadId')==thread for x in g.get('tasks',[]))) for g in rows(data,'groups'))
        t.require(owned,'No active specialist conversation')
        history=self.call('/api/threads/'+thread+'/messages?limit=50')
        t.require(any(isinstance(x.get('card'),dict) and x['card'].get('requestId')==request for x in rows(history,'messages')),'Review a request from the current conversation history first')
        body={'requestId':request,'behavior':behavior}
        if behavior=='answer': body['message']=text(message,8000,'answer')
        if reviewed: body['reviewedSha256']=matched(reviewed,HASH,'reviewed hash')
        return self.call('/api/threads/'+thread+'/respond','POST',body)
    def auth(self,instance,action,flow=None,code=None):
        matched(instance,INSTANCE,'provider instance')
        t.require(any(x['instanceId']==instance for x in self.models()),'Unknown provider instance')
        base='/api/instances/'+instance+'/auth/'
        if action=='start': result=self.call(base+'start','POST',{})
        else:
            text(flow,200,'flow id',line=True)
            if action=='status': result=self.call(base+'status?'+urlencode({'flowId':flow}))
            elif action=='cancel': return self.call(base+'cancel','POST',{'flowId':flow})
            elif action=='complete': return self.call(base+'complete','POST',{'flowId':flow,'code':text(code,7000,'authorization code')})
            else: raise t.SafeError('Unknown auth action')
        auth=obj(result,'auth')
        return {'auth':{k:auth[k] for k in ('phase','flowId','authorizationUrl','expiresAt','userCode','kind','reason') if k in auth}}

# All writes require explicit owner confirmation; prompts/secrets use stdin/getpass, not argv.
def parser():
    p=argparse.ArgumentParser(description=__doc__); p.add_argument('--home',type=Path,default=t.DEFAULT_HOME)
    subs=p.add_subparsers(dest='cmd',required=True)
    def add(cmd,*args,write=False):
        q=subs.add_parser(cmd)
        for a in args: q.add_argument(a)
        if write: q.add_argument('--confirm',action='store_true',required=True)
        return q
    add('models'); add('roster'); add('send-id')
    add('create','name','title','instance','model',write=True); add('apply-proposal','file',write=True)
    add('manager-create','instance','model',write=True); add('manager-bind','bot','thread',write=True)
    add('model','bot','instance','model',write=True); add('thread-model','bot','thread','instance','model',write=True); add('profile','bot','title',write=True)
    add('archive','bot',write=True); add('restore','bot',write=True)
    add('skills','bot'); add('skill-install','bot','name','description',write=True); add('skill-enable','bot','name',write=True); add('skill-disable','bot','name',write=True)
    add('memory','bot','path'); add('memory-write','bot','path','hash',write=True)
    add('thread-create','bot','title',write=True); add('history','bot','thread'); add('send','bot','thread','send_id',write=True)
    for cmd,args in [('room-create',('name',)),('room-members',('group',))]: add(cmd,*args,write=True).add_argument('members',nargs='+')
    add('room-history','group','thread'); add('room-send','group','thread','send_id',write=True).add_argument('mentions',nargs='+')
    add('stop','bot','thread',write=True).add_argument('--turn'); add('room-stop','group','thread',write=True)
    q=add('respond','thread','request','behavior',write=True); q.add_argument('--reviewed-sha256')
    add('auth-start','instance',write=True); add('auth-status','instance','flow'); add('auth-complete','instance','flow',write=True); add('auth-cancel','instance','flow',write=True)
    return p

def parse_proposal(raw):
    try: p=json.loads(raw)
    except ValueError: raise t.SafeError('Proposal must be JSON') from None
    t.require(isinstance(p,dict) and set(p)=={'name','title','instanceId','model','instructions'},'Proposal requires exactly name, title, instanceId, model, instructions')
    text(p['name'],100,'name',line=True); text(p['title'],200,'title',line=True); selection(p['instanceId'],p['model']); text(p['instructions'],24000,'instructions')
    return p

def main(argv=None):
    os.umask(0o077); a=parser().parse_args(argv); c=a.cmd
    try:
        if c=='send-id': print(uuid.uuid4().hex); return 0
        home=t.private_dir(a.home.expanduser().absolute()); o=Owner(home)
        # Serialize owner mutations. Upstream remains authoritative for all state.
        with t.lock(home,'owner-management.lock'):
            if c=='models': r={'instances':o.models()}
            elif c=='roster':
                data=o.roster(); r={'managerId':o.manager(),'bots':[summary_bot(x) for x in rows(data,'bots')],'groups':[summary_group(x) for x in rows(data,'groups')]}
            elif c=='create': r=o.create(a.name,a.title,a.instance,a.model,input_text())
            elif c=='apply-proposal':
                path=Path(a.file).expanduser(); t.require(path.is_file() and not path.is_symlink() and path.stat().st_size<=40000,'Invalid proposal file')
                p=parse_proposal(path.read_text()); t.require(sys.stdin.isatty() and sys.stderr.isatty(),'Review proposal in an interactive owner terminal only')
                print(json.dumps(p,ensure_ascii=False,indent=2),file=sys.stderr)
                t.require(input('Create this exact agent? Type CREATE: ')=='CREATE','Creation cancelled')
                r=o.create(p['name'],p['title'],p['instanceId'],p['model'],p['instructions'])
            elif c=='manager-create': r=o.create('Kelvin','External Chief of Staff',a.instance,a.model,'External identity only. Kelvin manages the team via OpenClaw. Do not start independent turns.',True)
            elif c=='manager-bind': r=o.bind_manager(a.bot,a.thread)
            elif c=='model': r=o.set_model(a.bot,a.instance,a.model)
            elif c=='thread-model': r=o.thread_model(a.bot,a.thread,a.instance,a.model)
            elif c=='profile': r=o.profile(a.bot,a.title,input_text())
            elif c in ('archive','restore'): r=o.archive(a.bot,c=='archive')
            elif c=='skills': r=o.skills(a.bot)
            elif c=='skill-install': r=o.skill_install(a.bot,a.name,a.description,input_text(262144))
            elif c in ('skill-enable','skill-disable'): r=o.skill_toggle(a.bot,a.name,c=='skill-enable')
            elif c=='memory': r=o.memory(a.bot,a.path)
            elif c=='memory-write': r=o.memory_write(a.bot,a.path,a.hash,input_text(262144,True))
            elif c=='thread-create': r=o.new_thread(a.bot,a.title)
            elif c=='history': r=o.history(a.thread,bot=a.bot)
            elif c=='send': r=o.send(a.bot,a.thread,a.send_id,input_text(8000))
            elif c=='room-create': r=o.room_create(a.name,a.members)
            elif c=='room-members': r=o.room_members(a.group,a.members)
            elif c=='room-history': r=o.history(a.thread,group=a.group)
            elif c=='room-send': r=o.room_send(a.group,a.thread,a.send_id,a.mentions,input_text(8000))
            elif c=='stop': r=o.stop('bots',a.bot,a.thread,a.turn)
            elif c=='room-stop': r=o.stop('groups',a.group,a.thread)
            elif c=='respond':
                t.require(sys.stdin.isatty() and sys.stderr.isatty(),'Review and respond in an interactive owner terminal only')
                if a.behavior=='allow': t.require(input('Approve this one reviewed request? Type ALLOW: ')=='ALLOW','Approval cancelled')
                r=o.respond(a.thread,a.request,a.behavior,input('Answer: ') if a.behavior=='answer' else None,a.reviewed_sha256)
            else:
                action=c.removeprefix('auth-'); code=None
                if action=='complete':
                    t.require(sys.stdin.isatty() and sys.stderr.isatty(),'Enter the provider code in an interactive terminal only'); code=getpass.getpass('Provider authorization code: ')
                r=o.auth(a.instance,action,getattr(a,'flow',None),code)
        print(json.dumps(r,ensure_ascii=False)); return 0
    except (t.SafeError,OSError,ValueError,TypeError,KeyError,AttributeError) as e:
        print(json.dumps({'state':'error','error':str(e) if isinstance(e,t.SafeError) else 'Operation failed; inspect local runtime. No automatic retry.'},ensure_ascii=False),file=sys.stderr); return 1

if __name__=='__main__': sys.exit(main())
