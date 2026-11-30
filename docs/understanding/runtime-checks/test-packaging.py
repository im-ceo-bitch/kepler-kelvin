"""Portable shell-logic tests with simulated Apple tools. Not an Xcode/device test."""
import os, pathlib, shutil, subprocess, tempfile, unittest, re, json
ROOT=pathlib.Path(__file__).resolve().parents[3]
SCRIPT=ROOT/'Kelvin/Build/ensure-llama-framework.sh'
PROJECT=ROOT/'Kelvin.xcodeproj/project.pbxproj'
PHASE=json.loads(re.search(r'0000000000000000000000F5 = .*?shellScript = ("(?:\\.|[^"\\])*");',PROJECT.read_text()).group(1))
class Packaging(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.root=pathlib.Path(self.temp.name); self.tools=self.root/'tools'; self.tools.mkdir()
        self.products=self.root/'products'; self.products.mkdir()
        self.target=self.root/'target'; self.target.mkdir()
        self.app=self.target/'Kelvin.app'; self.app.mkdir(); (self.app/'Kelvin').write_text('app')
        self.source=self.products/'llama.framework'; self.source.mkdir(); (self.source/'llama').write_text('runtime'); (self.source/'Info.plist').write_text('plist')
        self.dest=self.app/'Frameworks'/'llama.framework'
        self.env=dict(os.environ, BUILT_PRODUCTS_DIR=str(self.products), TARGET_BUILD_DIR=str(self.target), EXECUTABLE_PATH='Kelvin.app/Kelvin', FRAMEWORKS_FOLDER_PATH='Kelvin.app/Frameworks', PLATFORM_NAME='iphoneos', CODE_SIGNING_ALLOWED='YES', EXPANDED_CODE_SIGN_IDENTITY='test-signing-identity', TEST_LOG=str(self.root/'tool.log'))
        mock='''#!/bin/bash
set -eu
case "$1:$2" in
  otool:-L) if [[ "${NO_LINK:-0}" == 0 ]]; then printf '  @rpath/llama.framework/llama (compatibility version 1.0.0)\\n'; fi ;;
  otool:-l) if [[ "${NO_RPATH:-0}" == 0 ]]; then printf 'Load command 1\\n          cmd LC_RPATH\\n      cmdsize 48\\n         path @executable_path/Frameworks (offset 12)\\n'; else printf '          cmd LC_RPATH\\n         path /usr/lib/swift (offset 12)\\n'; fi ;;
  otool:-D) if [[ "${WRONG_ID:-0}" == 0 ]]; then printf '@rpath/llama.framework/llama\\n'; else printf '/tmp/wrong.dylib\\n'; fi ;;
  lipo:*)
    if [[ "$#" == 3 && "$2" == -archs && -f "$3" ]]; then set -- lipo "$3" -archs; fi
    [[ "$#" == 3 && -f "$2" && "$3" == -archs ]] || { echo 'invalid lipo invocation: expected input_file -archs' >&2; exit 91; }
    if [[ "$2" == */llama ]]; then
      [[ "${LIPO_FRAMEWORK_FAIL:-0}" == 0 ]] || exit 92
      if [[ "${WRONG_ARCH:-0}" == 1 ]]; then printf 'arm64e\\n'; else printf '%s\\n' "${FRAMEWORK_ARCHS-arm64}"; fi
    else
      [[ "${LIPO_APP_FAIL:-0}" == 0 ]] || exit 93
      printf '%s\\n' "${APP_ARCHS-arm64}"
    fi ;;
  *) exit 90;;
esac
'''
        self.tool('xcrun',mock)
        self.tool('ditto','#!/bin/bash\nset -eu\necho copy >> "$TEST_LOG"\ncp -R "$1" "$2"\n')
        self.tool('codesign','#!/bin/bash\nset -eu\necho "$*" >> "$TEST_LOG"\n[[ "${SIGN_FAIL:-0}" == 0 ]]\n')
        s=SCRIPT.read_text()
        for name in ('xcrun','ditto','codesign'): s=s.replace('/usr/bin/'+name,str(self.tools/name))
        self.source_root=self.root/'checkout with spaces'
        self.script=self.source_root/'Kelvin/Build/ensure-llama-framework.sh'
        self.script.parent.mkdir(parents=True); self.script.write_text(s)
        self.env['SRCROOT']=str(self.source_root)
    def tool(self,name,body):
        path=self.tools/name; path.write_text(body); path.chmod(0o755)
    def run_phase(self,*args,**env):
        command=['/bin/bash',str(self.script),*args] if args else ['/bin/sh','-c',PHASE]
        return subprocess.run(command,env=self.env|env,text=True,capture_output=True)
    def success(self,result): self.assertEqual(result.returncode,0,result.stderr)
    def failure(self,result,reason): self.assertNotEqual(result.returncode,0); self.assertIn(reason,result.stderr)
    def test_missing_srcroot_fails_closed(self):
        self.failure(self.run_phase(SRCROOT=''),'SRCROOT is unset')
    def test_copies_missing_and_signs(self):
        self.success(self.run_phase()); self.assertTrue((self.dest/'llama').is_file()); self.assertIn('--force --sign test-signing-identity', (self.root/'tool.log').read_text())
    def test_existing_no_duplicate_copy(self):
        self.dest.parent.mkdir(); shutil.copytree(self.source,self.dest); self.success(self.run_phase()); self.assertNotIn('copy', (self.root/'tool.log').read_text())
    def test_missing_rpath(self):
        self.failure(self.run_phase(NO_RPATH='1'),'Missing LC_RPATH'); self.assertFalse(self.dest.exists())
    def test_missing_source(self):
        (self.source/'llama').unlink(); self.failure(self.run_phase(),'SPM did not produce')
    def test_wrong_arch(self): self.failure(self.run_phase(WRONG_ARCH='1'),'missing architecture')
    def test_wrong_install_name(self): self.failure(self.run_phase(WRONG_ID='1'),'Unexpected llama install name')
    def test_missing_link(self): self.failure(self.run_phase(NO_LINK='1'),'Expected linked llama runtime')
    def test_no_identity(self): self.failure(self.run_phase(EXPANDED_CODE_SIGN_IDENTITY=''),'No resolved signing identity')
    def test_simulator_ad_hoc(self):
        self.success(self.run_phase(PLATFORM_NAME='iphonesimulator',EXPANDED_CODE_SIGN_IDENTITY='')); self.assertIn('--sign - ', (self.root/'tool.log').read_text())
    def test_unsigned_simulator(self):
        self.success(self.run_phase(PLATFORM_NAME='iphonesimulator',CODE_SIGNING_ALLOWED='NO',EXPANDED_CODE_SIGN_IDENTITY='')); self.assertEqual((self.root/'tool.log').read_text(),'copy\n')
    def test_archive_rejects_missing_framework(self): self.failure(self.run_phase('--verify-app',str(self.app)),'Embedded llama.framework is incomplete')
    def test_archive_verifies(self):
        self.success(self.run_phase()); self.success(self.run_phase('--verify-app',str(self.app))); self.assertIn('--verify --deep --strict', (self.root/'tool.log').read_text())
    def test_sign_failure(self): self.assertNotEqual(self.run_phase(SIGN_FAIL='1').returncode,0)
    def test_incomplete_existing(self):
        self.dest.mkdir(parents=True); self.failure(self.run_phase(),'Embedded llama.framework is incomplete')
    def test_archs_read_failure_app(self): self.failure(self.run_phase(LIPO_APP_FAIL='1'),'Cannot read app architectures')
    def test_archs_read_failure_framework(self): self.failure(self.run_phase(LIPO_FRAMEWORK_FAIL='1'),'Cannot read llama framework architectures')
    def test_empty_app_archs(self): self.failure(self.run_phase(APP_ARCHS=''),'Empty Mach-O architecture list')
    def test_empty_framework_archs(self): self.failure(self.run_phase(FRAMEWORK_ARCHS=''),'Empty Mach-O architecture list')
    def test_multi_arch_success(self): self.success(self.run_phase(APP_ARCHS='arm64 x86_64',FRAMEWORK_ARCHS='x86_64 arm64'))
    def test_multi_arch_missing(self): self.failure(self.run_phase(APP_ARCHS='arm64 x86_64',FRAMEWORK_ARCHS='arm64'),'missing architecture x86_64')
    def test_whitespace_archs(self): self.success(self.run_phase(APP_ARCHS='arm64\tx86_64',FRAMEWORK_ARCHS='x86_64\narm64'))
    def test_arch_exact_match(self): self.failure(self.run_phase(APP_ARCHS='arm64',FRAMEWORK_ARCHS='arm64e'),'missing architecture arm64')
if __name__=='__main__': unittest.main(verbosity=2)
