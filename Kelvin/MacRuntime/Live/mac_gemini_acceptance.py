"""One foreground Mac acceptance run. No installation into Kelvin or production data.
Run in a separate standard macOS account. Live audio goes to the selected Gemini
model; this may cost money. Do not use secrets or personal information in tests.
"""
import argparse
import base64
import ipaddress
import getpass
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import signal
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from intel_profile import HERE, load_plan, isolated_env, target_ok


def command(args, **kwargs):
    return subprocess.run(args,check=True,**kwargs)


def build_native(script, voice_only=False):
    """Wait for the full build; on cancellation kill its process group before cleanup."""
    script = Path(script).resolve(strict=True)
    start = time.monotonic()
    with subprocess.Popen(['/bin/bash', str(script)] + (['--voice-only'] if voice_only else []), cwd=script.parent,
                          start_new_session=True) as process:
        try:
            while True:
                try:
                    code = process.wait(timeout=20)
                    break
                except subprocess.TimeoutExpired:
                    print(f'Native compilation still running ({int(time.monotonic()-start)}s elapsed). Ctrl-C cancels safely.', flush=True)
        except BaseException:
            # Swift driver/frontends may outlive the shell. Kill the entire group
            # before allowing the launcher to remove the temporary source tree.
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
            raise
        if code:
            raise subprocess.CalledProcessError(code, process.args)


def secret(path, value):
    fd=os.open(path,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    with os.fdopen(fd,'w') as f:f.write(value+'\n')


def stop(process):
    if process is None or process.poll() is not None:return
    process.terminate()
    try:process.wait(timeout=8)
    except subprocess.TimeoutExpired:process.kill();process.wait(timeout=3)


def iphone_pairing(bind, port, token, pin, allow_images, expires):
    ip=ipaddress.IPv4Address(bind)
    if not any(ip in ipaddress.IPv4Network(net) for net in ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')):raise ValueError('private LAN required')
    if not 1024<=port<=65535 or not re.fullmatch(r'[A-Za-z0-9_-]{43,128}',token) or not re.fullmatch(r'[a-f0-9]{64}',pin) or type(allow_images) is not bool or type(expires) is not int:raise ValueError('invalid pairing')
    payload={'endpoint':f'wss://{ip}:{port}/live','token':token,'pin':pin,'images':allow_images,'expires':expires}
    return 'KLV1.'+base64.b64encode(json.dumps(payload,separators=(',',':')).encode()).decode('ascii')


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('archive',type=Path);p.add_argument('--restricted-account',action='store_true');p.add_argument('--build-only',action='store_true');p.add_argument('--current-account-voice-only',action='store_true');p.add_argument('--iphone-lan',action='store_true');args=p.parse_args()
    if not target_ok() or os.geteuid()==0:raise SystemExit('Requires macOS 15.8.x, Intel and Python 3.11.18 (non-root).')
    if not args.build_only and not args.restricted_account and not args.current_account_voice_only and not args.iphone_lan:raise SystemExit('Use --restricted-account only from a separate standard test account.')
    home=Path.home()
    if not args.build_only and not args.current_account_voice_only and not args.iphone_lan and any((home/'Library/Application Support'/x).exists() for x in ('Kelvin','SpyderRoot')):raise SystemExit('Use a separate standard test account without existing Kelvin or Spyder data. No data changed.')
    if args.current_account_voice_only:
        print('CURRENT ACCOUNT: voice only. Not an OS sandbox. No camera, screen, memory, Vault or OpenClaw integration. Never use sudo.',flush=True)
    if args.iphone_lan and (args.build_only or args.restricted_account or args.current_account_voice_only):raise SystemExit('Choose exactly one mode.')
    if not args.iphone_lan:
        print('Building separate native macOS acceptance app. Existing apps and settings are not changed.',flush=True)
        build_native(HERE/'build-mac-live.sh',args.current_account_voice_only)
    app=HERE/'build/Kelvin Live Acceptance.app/Contents/MacOS/KelvinLiveAcceptance'
    if args.build_only:print('PASS: macOS native compilation and ad-hoc code signing. No provider contacted.');return
    uv=shutil.which('uv')
    if not uv:raise SystemExit('uv is required in this test account.')
    archive=args.archive.expanduser().resolve(strict=True);lines=load_plan(archive)
    bind='127.0.0.1';allow_images=not args.current_account_voice_only
    if args.iphone_lan:
        # Never bind to 0.0.0.0, a public address or an unverified interface.
        default=subprocess.run(['/usr/sbin/ipconfig','getifaddr','en0'],capture_output=True,text=True).stdout.strip()
        bind=input(f'Mac private Wi-Fi IPv4 [{default}]: ').strip() or default
        try: ip=ipaddress.IPv4Address(bind)
        except ValueError: raise SystemExit('A private IPv4 address is required.')
        if not any(ip in ipaddress.IPv4Network(net) for net in ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')):raise SystemExit('Use a trusted private LAN, not a public or wildcard address.')
        with socket.socket() as probe:probe.bind((bind,0))
        allow_images=input('Allow iPhone to share camera/photos after its own consent? Type VISION to enable, Enter for voice only: ').strip()=='VISION'
        print('LAN beta: this Mac relays audio and optional images. No access to existing Mac Kelvin/Vault/OpenClaw credentials. Not an OS sandbox. Never use sudo or public Wi-Fi.',flush=True)
    print('Testing with Google Gemini Live. The selected cloud model may charge; audio and explicitly approved images are sent outside Kelvin. Do not test sensitive content.')
    if input('Type LIVE to authorize a real provider connection: ').strip()!='LIVE':return
    model=input('Gemini Live model ID (from your Google AI Studio project): ').strip();voice=input('Voice name [Charon]: ').strip() or 'Charon'
    if not re.fullmatch(r'gemini-[A-Za-z0-9._-]{1,93}',model) or not re.fullmatch(r'[A-Za-z0-9_-]{1,40}',voice):raise SystemExit('Invalid model or voice')
    key=getpass.getpass('Restricted Gemini API key (hidden, never share it in chat): ').strip()
    if not key or any(ord(c)<33 or ord(c)>126 for c in key):raise SystemExit('Invalid key')
    with tempfile.TemporaryDirectory(prefix='kelvin-live-accept-') as t:
        root=Path(t);env=isolated_env(root);venv=root/'venv';req=root/'requirements.txt';req.write_text('\n'.join(lines)+'\n')
        command([uv,'--no-config','venv','--no-project','--python',sys.executable,str(venv)],env=env,cwd=root,timeout=600)
        python=str(venv/'bin/python')
        command([uv,'--no-config','pip','sync','--python',python,'--no-index','--no-build','--require-hashes',str(req)],env=env,cwd=root,timeout=600)
        command([uv,'--no-config','pip','check','--python',python],env=env,cwd=root,timeout=120)
        command([python,'-s',str(HERE/'resource_probe.py')],env=env,cwd=root,timeout=30)
        command([python,'-s','-m','unittest','test_gemini_direct'],env=env,cwd=HERE,timeout=60)
        runtime=root/'runtime';runtime.mkdir(mode=0o700)
        for sub in ('isolated-home','selected-storage','anchor-storage','source'):(runtime/sub).mkdir(mode=0o700)
        env.update(HOME=str(runtime/'isolated-home'),NEKO_STORAGE_SELECTED_ROOT=str(runtime/'selected-storage'),NEKO_STORAGE_ANCHOR_ROOT=str(runtime/'anchor-storage'),PYTHONNOUSERSITE='1')
        secret(root/'provider-secret',key);key='';token=secrets.token_urlsafe(48);secret(root/'relay-secret',token)
        # Ephemeral certificate for this exact bind address; never inserted into Keychain trust.
        cfg=root/'cert-config';cfg.write_text(f'[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ext\n[dn]\nCN={bind}\n[ext]\nsubjectAltName=IP:{bind}\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n')
        command(['/usr/bin/openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','1','-config',str(cfg),'-keyout',str(root/'relay-key'),'-out',str(root/'relay-cert')],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=20)
        (root/'relay-key').chmod(0o600)
        der=subprocess.check_output(['/usr/bin/openssl','x509','-in',str(root/'relay-cert'),'-outform','DER'],timeout=10);pin=hashlib.sha256(der).hexdigest()
        with socket.socket() as probe:probe.bind((bind,0));port=probe.getsockname()[1]
        params=[python,'-s',str(HERE/'direct_entry.py'),str(runtime),'--provider','gemini','--provider-key-file',str(root/'provider-secret'),'--token-file',str(root/'relay-secret'),'--cert',str(root/'relay-cert'),'--private-key',str(root/'relay-key'),'--model',model,'--voice',voice,'--bind',bind,'--port',str(port)]
        if allow_images:params.append('--allow-images')
        bridge=None;ui=None
        try:
            bridge=subprocess.Popen(params,env=env,cwd=root,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            for _ in range(100):
                if bridge.poll() is not None:raise RuntimeError('Relay stopped during startup')
                try:
                    with socket.create_connection((bind,port),timeout=.2):pass
                    break
                except OSError:time.sleep(.1)
            else:raise RuntimeError('Relay startup timeout')
            if args.iphone_lan:
                # The relay lives for 20 minutes; the code is temporary, not a persistent credential.
                expiry=int(time.time())+1200
                code=iphone_pairing(bind,port,token,pin,allow_images,expiry)
                print('iPhone relay ready. Open Kelvin > Live on the same trusted Wi-Fi.',flush=True)
                if input('Type COPY to copy the pairing code to the Mac clipboard (Universal Clipboard), or Enter to show it locally: ').strip()=='COPY':
                    command(['/usr/bin/pbcopy'],input=code,text=True)
                    print('Code copied. Paste it in Kelvin Live on iPhone. Clear your clipboard after pairing.',flush=True)
                else:
                    print('Private pairing code (do NOT share):\n'+code,flush=True)
                code=''
                deadline=time.monotonic()+max(0,expiry-time.time())
                print('Keep this terminal open; Ctrl-C ends the relay. Maximum 20-minute test.',flush=True)
                while bridge.poll() is None and time.monotonic()<deadline:time.sleep(.5)
                if bridge.poll() is not None:raise RuntimeError('Relay exited; restart the test to generate a new code.')
                return
            if args.current_account_voice_only:
                config=root/'voice-test-config.json'
                secret(config,json.dumps({'endpoint':f'wss://127.0.0.1:{port}/live','token':token,'pin':pin}))
                ui_env=dict(env,KELVIN_VOICE_TEST_CONFIG=str(config))
                print('Local relay ready. Connection parameters passed privately to the voice test. Enable microphone consent and click Start. Ctrl-C stops the test.',flush=True)
            else:
                ui_env=None
                print(f'\nEndpoint: wss://127.0.0.1:{port}/live\nToken: {token}\nCertificate SHA-256: {pin}\nDo not share a screenshot of this token. Enter the three values into the test app.\nQuit the app when the test is done (or Ctrl-C here).',flush=True)
            ui=subprocess.Popen([str(app)],env=ui_env,cwd=root)
            deadline=time.monotonic()+600
            while ui.poll() is None and bridge.poll() is None and time.monotonic()<deadline:time.sleep(.5)
            print('Acceptance session ended. Record whether greeting, Russian voice, interruption and microphone stop worked. Native UI and cloud interaction require manual judgment.',flush=True)
        except KeyboardInterrupt:print('Stopping test.')
        finally:stop(ui);stop(bridge)
    print('Temporary credentials, environment and relay removed (ordinary file deletion, not secure erasure).')

if __name__=='__main__':main()
