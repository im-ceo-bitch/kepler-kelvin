#!/usr/bin/env python3
"""Fail-closed release gate. No signing, upload, live accounts, or production data.
Run with --apple-runner on the selected Xcode 26 runner, or --portable locally.
"""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
CORE = [f'Kelvin/Core/{name}.swift' for name in ('Domain','Provider','MemoryPackage','ExecutionDomain')]
ENGINE = 'Kelvin/Sources/KelvinEngine/'
VAULT = [ENGINE+'VaultItem.swift']
STORE = ['-I','Kelvin/Sources/CSQLite',ENGINE+'Store.swift',ENGINE+'EncryptedMemoryDatabase.swift']
APP = 'Kelvin/App/'
TESTS = 'KelvinTests/'
# Each check is compiled separately: the files have independent @main entry points.
SWIFT_CHECKS = {
    'CoreChecks': CORE,
    'ActivityDraftChecks': CORE+STORE,
    'ActivityLedgerChecks': [APP+'KelvinOperationLedger.swift'],
    'VaultChecks': CORE+VAULT,
    'PassDocumentChecks': CORE+VAULT,
    'PassSecureCardChecks': CORE+VAULT,
    'KelvinIDTransferChecks': CORE+VAULT,
    'PassOfflineStoreChecks': CORE+VAULT+STORE,
    'CloudMemoryChecks': CORE+STORE,
    'ConversationFoundationChecks': CORE+STORE,
    'NativeChatChecks': CORE+STORE,
    'MemoryCloudImportChecks': CORE+STORE,
    'CleanMemoryChecks': CORE+STORE,
    'InfiniteContextChecks': CORE+STORE+[APP+'SpyderPassChatGPTClient.swift'],
    'MemoryIntelligenceChecks': CORE+STORE+[APP+'SpyderPassChatGPTClient.swift'],
    'PassIntelligentNavigationChecks': CORE+VAULT+STORE+[APP+'KelvinDrawerPhysics.swift'],
    'NativeUI7Checks': [APP+'SpyderPassChatGPTClient.swift',APP+'KelvinDrawerPhysics.swift'],
    'KelvinMailOAuthChecks': [APP+'KelvinMailOAuth.swift'],
    'LocalizationEngineChecks': [APP+'KelvinLanguage.swift'],
    'FormaChecks': CORE+[APP+'KelvinFormaState.swift'],
}


def run(name, command, timeout=240):
    print(f'\n=== {name} ===', flush=True)
    start = time.monotonic()
    subprocess.run(command, cwd=ROOT, check=True, timeout=timeout)
    print(f'PASS {name} ({time.monotonic()-start:.1f}s)', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--portable', action='store_true')
    mode.add_argument('--apple-runner', action='store_true')
    args = parser.parse_args()
    os.environ['PYTHONDONTWRITEBYTECODE'] = '1'
    # Never silently downgrade Apple verification to a portable run.
    if args.apple_runner:
        sdk = subprocess.check_output(['xcrun','--sdk','iphoneos','--show-sdk-version'], text=True).strip()
        if sdk.split('.')[0] != '26': raise RuntimeError('iOS 26 SDK required')
    with tempfile.TemporaryDirectory(prefix='kelvin-gate-') as temp:
        run('Backend syntax', ['node','--check','backend/src/index.mjs'])
        run('Backend regression and concurrent requests', ['node','--test',*map(str,sorted((ROOT/'backend/tests').glob('*.test.mjs')))])
        run('Identity service', [sys.executable,'-m','unittest','discover','-s','backend/spyder','-p','test_*.py','-v'])
        run('Client Python/Swift integration', [sys.executable,TESTS+'run_strict_unittest.py'], timeout=1200)
        for name, sources in SWIFT_CHECKS.items():
            binary = str(Path(temp)/name)
            run(name+' compile', ['swiftc','-swift-version','5',*sources,TESTS+name+'.swift','-o',binary], timeout=150)
            run(name, [binary]+(['Kelvin/App'] if name=='LocalizationEngineChecks' else []), timeout=90)
        for package, config in [('KelvinPassKit','debug'),('KelvinPassKit','release'),('NativeComposerKit','debug'),('SpyderIdentityKit','debug')]:
            run(package+' '+config, ['swift','test','--package-path','Kelvin/'+package,'-c',config,'--jobs','4'], timeout=900)
        for config in ('debug','release'):
            run('Native transfer '+config, ['bash',TESTS+'run-native-transfer-checks.sh',config], timeout=600)
        run('Swift syntax', ['swiftc','-frontend','-parse',*map(str,sorted((ROOT/'Kelvin/App').glob('*.swift'))),*map(str,sorted((ROOT/'Kelvin/Core').glob('*.swift'))),*map(str,sorted((ROOT/ENGINE).glob('*.swift')))])
        run('Orientations', [sys.executable,'ci/verify-orientations.py','Kelvin/Info.plist'])
        if args.apple_runner:
            run('Apple project and plist lint', ['plutil','-lint','--','Kelvin.xcodeproj/project.pbxproj','Kelvin/Info.plist','Kelvin/KelvinCloud.entitlements','Kelvin/PrivacyInfo.xcprivacy'])
    print('AUTOMATED GATE PASSED; signed archive and device QA are separate requirements.',flush=True)

if __name__ == '__main__':
    try: main()
    except (subprocess.CalledProcessError,subprocess.TimeoutExpired,OSError,RuntimeError) as exc:
        print(f'PRODUCTION GATE FAILED: {type(exc).__name__}',file=sys.stderr)
        sys.exit(1)
