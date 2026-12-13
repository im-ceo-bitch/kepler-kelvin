"""Regression for Apple Clang's explicit CommonCrypto submodule visibility.
On macOS, compile against the actual iPhoneOS SDK. On Linux, use minimal
synthetic headers with independent Clang modules (not an Apple SDK).
No signing, linking, network, or deployment takes place.
"""
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
BRIDGE = ROOT / 'Kelvin/KelvinPassKit/Sources/CKelvinCrypto'

class AppleCryptoBridge(unittest.TestCase):
    def test_commoncrypto_module_visibility(self):
        with tempfile.TemporaryDirectory() as d:
            tmp = pathlib.Path(d)
            flags = ['-fsyntax-only', '-fmodules', '-fimplicit-module-maps',
                     '-Xclang', '-fmodules-local-submodule-visibility',
                     '-fmodules-cache-path=' + str(tmp / 'cache'),
                     '-Werror=implicit-function-declaration', '-I', str(BRIDGE / 'include')]
            if sys.platform == 'darwin':
                sdk = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'], text=True).strip()
                cmd = ['xcrun', '--sdk', 'iphoneos', 'clang', '-target', 'arm64-apple-ios16.0', '-isysroot', sdk]
            else:
                clang = shutil.which('clang')
                self.assertIsNotNone(clang, 'clang is required to test the Apple branch')
                headers = tmp / 'CommonCrypto'
                headers.mkdir()
                (headers / 'CommonCryptoError.h').write_text('enum { kCCSuccess = 0 };\n')
                (headers / 'CommonKeyDerivation.h').write_text('''#include <stddef.h>
#include <stdint.h>
enum { kCCPBKDF2 = 2, kCCPRFHmacAlgSHA256 = 3 };
int CCKeyDerivationPBKDF(uint32_t, const char *, size_t, const uint8_t *, size_t, uint32_t, unsigned int, uint8_t *, size_t);
''')
                (headers / 'module.modulemap').write_text('''module CommonCrypto {
  explicit module Error { header "CommonCryptoError.h" export * }
  explicit module KDF { header "CommonKeyDerivation.h" export * }
}
''')
                cmd = [clang, '-D__APPLE__=1', '-U__linux__', '-I', str(tmp)]
            result = subprocess.run(cmd + flags + [str(BRIDGE / 'bridge.c')], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

if __name__ == '__main__':
    unittest.main()
