#!/bin/bash
# CI build only. Nothing is installed on the end user's machine by this script.
set -euo pipefail
umask 077
[[ "$(uname -s)" = Darwin ]]
[[ "$(uname -m)" = x86_64 ]] || { echo 'This workflow is for Intel Macs'; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
engine="$repo/Kelvin/EngineRust"
out="${1:?Provide the CI artifact output directory}"
[[ -n "${RUNNER_TEMP:-}" && "$out" = "$RUNNER_TEMP/"* ]] || { echo 'Output must be in the CI temporary directory'; exit 1; }
[[ ! -e "$out" ]]
version="${KELVIN_DESKTOP_VERSION:-1.1}"
[[ "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]
build="${GITHUB_RUN_NUMBER:-1}"
[[ "$build" =~ ^[1-9][0-9]*$ ]]
for k in KELVIN_DEVELOPER_ID_P12_BASE64 KELVIN_DEVELOPER_ID_P12_PASSWORD ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY_BASE64; do
  [[ -n "${!k:-}" ]] || { echo "Missing GitHub secret: $k"; exit 1; }
done
stage="$(mktemp -d "$RUNNER_TEMP/kelvin-desktop.XXXXXX")"
kc="$stage/signing.keychain-db"
cleanup(){ /usr/bin/security delete-keychain "$kc" >/dev/null 2>&1 || true; rm -rf "$stage"; }
trap cleanup EXIT
# Review test suite on the CI Mac before signing.
python3 -B -m unittest discover -s "$engine/operator/tests" -p 'test_*.py'
python3 -B -m unittest discover -s "$engine/migration/tests" -p 'test_*.py'
python3 -B -m unittest discover -s "$engine/desktop/tests" -p 'test_*.py'
export MACOSX_DEPLOYMENT_TARGET=14.0
cd "$engine"
cargo test
cargo build --release
# Assemble the native SwiftUI target. The existing iOS project and signing settings are untouched.
cd "$repo"
xcodebuild -project Kelvin.xcodeproj -scheme KelvinMac -configuration Release   -destination 'generic/platform=macOS' -derivedDataPath "$stage/derived"   CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO   MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" build
app="$stage/KelvinMac.app"
/usr/bin/ditto "$stage/derived/Build/Products/Release/KelvinMac.app" "$app"
/usr/libexec/PlistBuddy -c 'Add :KelvinDistribution string desktop' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :KelvinEngineVersion string 1.0.0' "$app/Contents/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = com.kelvin.ac.mac
bin="$app/Contents/Resources/KelvinRuntime/bin"
mkdir -p "$bin/operator" "$bin/migration" "$bin/desktop" "$app/Contents/Library/LaunchAgents"
/usr/bin/install -m 755 "$engine/target/release/kelvin-engine" "$bin/kelvin-engine"
xcrun swiftc -O -target x86_64-apple-macos14.0 "$engine/scripts/mac-tools.swift" -o "$bin/kelvin-mac-tools"
for f in "$engine"/operator/kelvin_*.py; do /usr/bin/install -m 644 "$f" "$bin/operator/$(basename "$f")"; done
for f in "$engine"/migration/*.py; do /usr/bin/install -m 644 "$f" "$bin/migration/$(basename "$f")"; done
/usr/bin/install -m 644 "$engine/operator/operator-config.example.json" "$bin/operator/operator-config.example.json"
/usr/bin/install -m 644 "$here/desktop_setup.py" "$bin/desktop/desktop_setup.py"
/usr/bin/install -m 644 "$here/ac.kelvin.desktop.worker.plist" "$app/Contents/Library/LaunchAgents/ac.kelvin.desktop.worker.plist"
# Portable Python & every native Python dependency are installed in CI only.
python3 "$here/fetch_python.py" x86_64 "$stage/portable"
mv "$stage/portable/python" "$bin/python"
py="$bin/python/bin/python3"
"$py" -B -E -s -m pip install --disable-pip-version-check --no-cache-dir --only-binary=:all: --no-deps -r "$here/requirements.txt"
"$py" -B -E -s -m pip check
"$py" -B -E -s -c 'import ssl,sqlite3,certifi,jsonschema,playwright; ssl.create_default_context(cafile=certifi.where())'
# Check relocatability BEFORE signing and remove generated caches from signed contents.
find "$bin" -type d -name __pycache__ -prune -exec rm -rf {} +
# Test every runtime entry point from the embedded installation; no provider or network calls.
"$bin/kelvin-engine" --version
"$py" -B -E -s "$bin/desktop/desktop_setup.py" --self-test
"$py" -B -E -s -m playwright --version
test "$(/usr/bin/lipo -archs "$app/Contents/MacOS/KelvinMac")" = x86_64
test "$(/usr/bin/lipo -archs "$bin/kelvin-engine")" = x86_64
# Ensure end users can read the installed application, without allowing other users to write it.
find "$app" -type d -exec chmod 755 {} +
find "$app" -type f -exec chmod a+r,go-w {} +
find "$app" -type f -perm -100 -exec chmod a+x {} +
# Developer ID Application identity, not App Store distribution certificate.
python3 - "$stage" <<'PY'
import base64,os,pathlib,re,sys,uuid
d=pathlib.Path(sys.argv[1]);uuid.UUID(os.environ["ASC_ISSUER_ID"])
if not re.fullmatch(r"[A-Za-z0-9]+",os.environ["ASC_KEY_ID"]):raise SystemExit("Invalid ASC key ID")
for var,name in (("KELVIN_DEVELOPER_ID_P12_BASE64","developer.p12"),("ASC_PRIVATE_KEY_BASE64","AuthKey.p8")):
    b=base64.b64decode("".join(os.environ[var].split()),validate=True)
    if name.endswith(".p8") and not b.startswith(b"-----BEGIN PRIVATE KEY-----"):raise SystemExit("Invalid private key format")
    (d/name).write_bytes(b)
PY
pw="$(openssl rand -hex 32)"
echo "::add-mask::$pw"
/usr/bin/security create-keychain -p "$pw" "$kc"
/usr/bin/security set-keychain-settings -lut 21600 "$kc"
/usr/bin/security unlock-keychain -p "$pw" "$kc"
/usr/bin/security import "$stage/developer.p12" -P "$KELVIN_DEVELOPER_ID_P12_PASSWORD" -t agg -f pkcs12 -T /usr/bin/codesign -k "$kc" >/dev/null
rm -f "$stage/developer.p12"
/usr/bin/security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$kc" >/dev/null
/usr/bin/security list-keychains -d user -s "$kc"
identity="$(/usr/bin/security find-identity -v -p codesigning "$kc" | python3 -c 'import re,sys; x=set(re.findall(r"\b([A-F0-9]{40})\b\s+\"Developer ID Application: [^\n]+\(HVT4U96286\)\"",sys.stdin.read())); assert len(x)==1,"Expected one Developer ID Application identity for Kelvin team"; print(next(iter(x)))')"
# Sign all Mach-O leaves individually, then the app. Never use --deep to sign.
python3 - "$app" "$identity" "$kc" "$here/node-jit.entitlements" <<'PY'
import pathlib,subprocess,sys
app=pathlib.Path(sys.argv[1]);identity,kc,jit=sys.argv[2:]
base=["/usr/bin/codesign","--force","--sign",identity,"--keychain",kc,"--timestamp","--options","runtime"]
for p in sorted(app.rglob("*"),key=lambda v:len(v.parts),reverse=True):
    if p.is_symlink() or not p.is_file():continue
    desc=subprocess.check_output(["/usr/bin/file","-b",p],text=True)
    if "Mach-O" not in desc:continue
    if p==app/"Contents/MacOS/KelvinMac":continue
    extra=["--entitlements",jit] if p.name=="node" and "playwright" in p.parts else []
    subprocess.run([*base,*extra,str(p)],check=True)
# Portable Python uses Mach-O files, not unsigned framework/app bundles.
# If future packages introduce nested bundles, require explicit signing review.
for p in app.rglob("*"):
    if p.is_dir() and p.suffix in {".app",".framework",".xpc",".appex"}:
        raise SystemExit("Unexpected nested native bundle; explicit review required")
subprocess.run([*base,str(app)],check=True)
PY
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/codesign -dv --verbose=4 "$app" 2>"$stage/signature.txt"
grep -Fx 'TeamIdentifier=HVT4U96286' "$stage/signature.txt"
# Signed DMG with a drag-to-Applications link. No root service or custom installer script.
mkdir "$stage/disk"
/usr/bin/ditto "$app" "$stage/disk/KelvinMac.app"
ln -s /Applications "$stage/disk/Applications"
dmg="$stage/Kelvin-Desktop-Intel.dmg"
/usr/bin/hdiutil create -volname "Kelvin Desktop" -srcfolder "$stage/disk" -format UDZO -ov "$dmg"
/usr/bin/codesign --force --sign "$identity" --keychain "$kc" --timestamp "$dmg"
xcrun notarytool submit "$dmg" --key "$stage/AuthKey.p8" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait --timeout 25m --output-format json >"$stage/notary.json"
python3 - "$stage/notary.json" <<'PY'
import json,sys
r=json.load(open(sys.argv[1]));print("Notarization:",r.get("status"),r.get("id"))
if r.get("status")!="Accepted":raise SystemExit("Notarization did not succeed; no artifact released")
PY
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
/usr/sbin/spctl --assess --type open --context context:primary-signature --verbose "$dmg"
mkdir "$out"
mv "$dmg" "$out/Kelvin-Desktop-Intel.dmg"
(cd "$out"; shasum -a 256 Kelvin-Desktop-Intel.dmg > SHA256SUMS.txt)
cp "$engine/Cargo.lock" "$out/Cargo.lock"
echo 'Signed, notarized Intel Desktop artifact ready for review.'
