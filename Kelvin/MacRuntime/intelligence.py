"""Explicitly approved, local-first inference. Models propose; never execute tools."""
import json,re,time,urllib.parse
import kelvin_runtime as k
import autonomy as a
PROVIDERS=('local','openai','anthropic','gemini')
MODEL=re.compile(r'[A-Za-z0-9][A-Za-z0-9._:-]{0,127}')
SYSTEM=('You are Kelvin. Reply in the user language. For a computer task, propose JSON only: '
        '{"steps":[["status",[]],["open",["safari"]]]}. Allowed skills: status, open, site, '
        'github, cloudflare, asc. Allowed apps: telegram,safari,finder,xcode,chatgpt. '
        'Allowed sites: chatgpt,cloudflare,appstore,github. If impossible, answer in plain text. '
        'Never claim execution. Do not request credentials. No commands outside the allowlist.')
class Unavailable(k.RuntimeErrorSafe): pass

def configure(conn, entries, mode):
    if mode not in ('private','adaptive','manual') or not 1<=len(entries)<=4: raise k.RuntimeErrorSafe('Invalid model policy.')
    rows=[]
    for e in entries:
        p,sep,m=e.partition('=')
        if not sep or p not in PROVIDERS or not MODEL.fullmatch(m) or (p=='gemini' and ':' in m) or any(r['provider']==p for r in rows): raise k.RuntimeErrorSafe('Use provider=model, one entry per provider.')
        if mode=='private' and p!='local': raise k.RuntimeErrorSafe('Private mode allows only local models.')
        rows.append({'provider':p,'model':m})
    if mode=='manual' and len(rows)!=1: raise k.RuntimeErrorSafe('Manual mode requires exactly one model.')
    if mode=='adaptive': rows.sort(key=lambda r:r['provider']!='local')
    k.set_setting(conn,'model_policy',{'mode':mode,'models':rows})
    k.set_setting(conn,'model_cooldowns',{})

def call(provider,model,text):
    headers={'Content-Type':'application/json'}
    if provider=='local':
        url='http://127.0.0.1:8080/v1/chat/completions'
        body={'model':model,'messages':[{'role':'system','content':SYSTEM},{'role':'user','content':text}],'max_tokens':512,'stream':False}
    else:
        try: key=k.secret('Kelvin Runtime Model '+provider)
        except k.RuntimeErrorSafe: raise Unavailable('Credential unavailable.') from None
        if key in text: raise k.RuntimeErrorSafe('Prompt contains provider credential.')
        if provider=='openai':
            url='https://api.openai.com/v1/chat/completions';headers['Authorization']='Bearer '+key
            body={'model':model,'messages':[{'role':'system','content':SYSTEM},{'role':'user','content':text}],'max_completion_tokens':1024,'stream':False,'store':False}
        elif provider=='anthropic':
            url='https://api.anthropic.com/v1/messages';headers.update({'x-api-key':key,'anthropic-version':'2023-06-01'})
            body={'model':model,'system':SYSTEM,'messages':[{'role':'user','content':text}],'max_tokens':1024}
        elif provider=='gemini':
            url='https://generativelanguage.googleapis.com/v1beta/models/'+model+':generateContent';headers['x-goog-api-key']=key
            body={'systemInstruction':{'parts':[{'text':SYSTEM}]},'contents':[{'role':'user','parts':[{'text':text}]}],'generationConfig':{'maxOutputTokens':1024}}
        else: raise k.RuntimeErrorSafe('Invalid provider.')
    try: data=k.http_json(url,headers,json.dumps(body).encode(),timeout=45)
    except k.RuntimeErrorSafe as e:
        # Known rejection: no completed answer. Ambiguous timeouts/errors stop the chain.
        if re.match(r'Service HTTP (401|403|429);',str(e)): raise Unavailable(str(e)) from None
        if provider=='local' and str(e)=='Service unavailable or invalid response.': raise Unavailable('Local model unavailable.') from None
        raise
    try:
        if provider in ('local','openai'):
            c=data['choices'][0]; 
            if c['finish_reason']!='stop': raise ValueError()
            answer=c['message']['content']
        elif provider=='anthropic':
            if data['stop_reason'] not in ('end_turn','stop_sequence'): raise ValueError()
            answer='\n'.join(x['text'] for x in data['content'] if x['type']=='text')
        else:
            c=data['candidates'][0]; 
            if c['finishReason']!='STOP': raise ValueError()
            answer='\n'.join(x['text'] for x in c['content']['parts'] if not x.get('thought') and 'text' in x)
        if not isinstance(answer,str) or not 0<len(answer)<=16000: raise ValueError()
    except (KeyError,IndexError,TypeError,ValueError): raise k.RuntimeErrorSafe('Incomplete or invalid model answer; not retried.') from None
    if provider!='local' and key in answer: raise k.RuntimeErrorSafe('Unsafe model output.')
    return answer

def infer(conn,text,external=False,only=None,request=call):
    if k.setting(conn,'paused',False): raise k.RuntimeErrorSafe('Runtime paused.')
    if not isinstance(text,str) or not 1<=len(text.strip())<=16000: raise k.RuntimeErrorSafe('Invalid prompt.')
    policy=k.setting(conn,'model_policy',{})
    rows=policy.get('models',[]); cooldown=k.setting(conn,'model_cooldowns',{})
    attempted=[]
    for row in rows:
        p=row['provider'];m=row['model']
        if only and only!=p: continue
        if p!='local' and not external: continue
        if cooldown.get(p,0)>time.time(): continue
        if k.setting(conn,'paused',False): raise k.RuntimeErrorSafe('Runtime paused.')
        attempted.append(p)
        try: answer=request(p,m,text)
        except Unavailable:
            cooldown[p]=time.time()+60;k.set_setting(conn,'model_cooldowns',cooldown);continue
        if k.setting(conn,'paused',False): raise k.RuntimeErrorSafe('Runtime paused; response discarded.')
        try: parsed=json.loads(answer)
        except ValueError: parsed=None
        if isinstance(parsed,dict) and set(parsed)=={'steps'}:
            try: steps=a.validate_steps(parsed['steps'])
            except k.RuntimeErrorSafe: return {'route':'model','provider':p,'output':'Model proposed an unsupported plan. Nothing executed.','executed':False,'attempted':attempted}
            return {'route':'proposed_plan','provider':p,'steps':steps,'executed':False,'attempted':attempted}
        return {'route':'model','provider':p,'output':answer,'attempted':attempted,'executed':False}
    return {'route':'needs_intelligence','executed':False,'attempted':attempted,'message':'No available authorized model. Local skills remain available.'}

def route(conn,text,external=False):
    result=a.chat(conn,text)
    if result['route']!='needs_intelligence': return result
    return infer(conn,text,external=external)
