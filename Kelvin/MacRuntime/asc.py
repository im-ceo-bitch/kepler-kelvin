"""Read-only App Store Connect API, short-lived ES256 token, no model."""
import base64
import json
import os
import re
import subprocess
import time
import urllib.parse
import kelvin_runtime as k

def b64(data): return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')

def der_to_raw(der):
    if len(der)<8 or len(der)>72 or der[0]!=0x30 or der[1]!=len(der)-2: raise k.RuntimeErrorSafe('Invalid ES256 signature.')
    pos=2; out=b''
    for _ in range(2):
        if pos+2>len(der) or der[pos]!=2: raise k.RuntimeErrorSafe('Invalid signature integer.')
        n=der[pos+1]; pos+=2; raw=der[pos:pos+n]; pos+=n
        if n<1 or n>33 or len(raw)!=n or raw[0]&128 or (n>1 and raw[0]==0 and not raw[1]&128): raise k.RuntimeErrorSafe('Invalid signature integer.')
        value=int.from_bytes(raw,'big')
        if not 0<value<2**256: raise k.RuntimeErrorSafe('Invalid signature size.')
        out+=value.to_bytes(32,'big')
    if pos!=len(der): raise k.RuntimeErrorSafe('Invalid signature length.')
    return out

def sign(pem,data):
    if not re.fullmatch(rb'-----BEGIN PRIVATE KEY-----\s+[A-Za-z0-9+/=\s]+-----END PRIVATE KEY-----\s*',pem) or len(pem)>2048: raise k.RuntimeErrorSafe('Expected an App Store Connect PKCS#8 private key.')
    # The key travels in a private anonymous pipe, never argv, a temp file, or a log.
    readfd,writefd=os.pipe()
    try:
        os.write(writefd,pem);os.close(writefd);writefd=None
        try: result=subprocess.run(['/usr/bin/openssl','dgst','-sha256','-sign',f'/dev/fd/{readfd}'],input=data,stdout=subprocess.PIPE,stderr=subprocess.PIPE,pass_fds=(readfd,),timeout=8,check=False)
        except (OSError,subprocess.TimeoutExpired): raise k.RuntimeErrorSafe('ES256 signing unavailable.') from None
        if result.returncode: raise k.RuntimeErrorSafe('ES256 signing failed.')
        return der_to_raw(result.stdout)
    finally:
        os.close(readfd)
        if writefd is not None: os.close(writefd)

def token(key_id,issuer,pem,now=None):
    if not re.fullmatch(r'[A-Z0-9]{10}',key_id) or not re.fullmatch(r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}',issuer): raise k.RuntimeErrorSafe('Invalid App Store Connect key ID or issuer.')
    now=int(time.time() if now is None else now)
    data=(b64(json.dumps({'alg':'ES256','kid':key_id,'typ':'JWT'},separators=(',',':')).encode())+'.'+b64(json.dumps({'iss':issuer,'iat':now,'exp':now+300,'aud':'appstoreconnect-v1'},separators=(',',':')).encode())).encode()
    return data.decode()+'.'+b64(sign(pem,data))

def check(app):
    key_id=k.secret('Kelvin Runtime ASC Key ID'); issuer=k.secret('Kelvin Runtime ASC Issuer')
    result=k.system(['/usr/bin/security','find-generic-password','-a',k.KEYCHAIN_ACCOUNT,'-s','Kelvin Runtime ASC Private Key','-w'])
    if result.returncode: raise k.RuntimeErrorSafe('App Store Connect key unavailable in Keychain.')
    jwt=token(key_id,issuer,result.stdout)
    params=urllib.parse.urlencode({'filter[app]':app,'sort':'-uploadedDate','limit':10,'fields[builds]':'version,processingState,uploadedDate'})
    response=k.http_json('https://api.appstoreconnect.apple.com/v1/builds?'+params,{'Authorization':'Bearer '+jwt,'Accept':'application/json'})
    builds=response.get('data')
    if not isinstance(builds,list) or len(builds)>10: raise k.RuntimeErrorSafe('Unverified App Store Connect response.')
    lines=[]
    for build in builds:
        a=build.get('attributes',{}); version=a.get('version','');state=a.get('processingState','')
        if build.get('type')!='builds' or not isinstance(version,str) or not re.fullmatch(r'[0-9A-Za-z.\-]{1,50}',version) or state not in ('PROCESSING','FAILED','INVALID','VALID'): raise k.RuntimeErrorSafe('Invalid build metadata.')
        lines.append(f'{version}: {state}')
    return '\n'.join([f'Latest {len(lines)} builds; processing state, not TestFlight distribution approval.']+lines)
