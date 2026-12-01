#!/usr/bin/env python3
"""Build-time asset conversion only. No remote code is executed, no font is shipped.
The published package digest is checked against the version metadata. If network access
is unavailable, fail safely to the original native SF symbols and print a warning.
"""
import hashlib, io, json, os, pathlib, re, shutil, subprocess, sys, tarfile, tempfile, urllib.request
HERE = pathlib.Path(__file__).resolve().parent
VERSION = "1.0.9"
FLUTTER_TAG = "3.38.0"
PACKAGE = f"https://pub.dev/api/packages/cupertino_icons/versions/{VERSION}"
ARCHIVE = f"https://pub.dev/api/archives/cupertino_icons-{VERSION}.tar.gz"
DART = f"https://raw.githubusercontent.com/flutter/flutter/{FLUTTER_TAG}/packages/flutter/lib/src/cupertino/icons.dart"
ALIASES = {
    "magnifyingglass": "search", "square.and.pencil": "square_pencil", "gearshape": "gear_alt",
    "bubble.left": "chat_bubble", "bubble.left.fill": "chat_bubble_fill",
    "bubble.left.and.bubble.right": "chat_bubble_2", "square.and.arrow.up": "square_arrow_up",
    "square.on.square": "square_on_square", "slider.horizontal.3": "slider_horizontal_3",
    "line.3.horizontal": "line_horizontal_3", "line.3.horizontal.decrease": "line_horizontal_3_decrease",
    "checklist": "list_bullet", "paintpalette": "paintbrush", "doc.on.doc": "doc_on_doc",
    "speaker.wave.2": "speaker_2", "speaker.wave.2.fill": "speaker_2_fill", "gearshape.2": "gear_alt",
}
# Do not substitute an unrelated icon when the upstream set lacks an exact equivalent.
# The explicitly selected native system symbols remain native in SwiftUI.
def fetch(url, limit):
    req = urllib.request.Request(url, headers={"User-Agent": "Kelvin-Cupertino-AssetBuilder/1.0"})
    with urllib.request.urlopen(req, timeout=8) as response:
        if not response.geturl().startswith("https://"):
            raise ValueError("Non-HTTPS asset source")
        blob = response.read(limit + 1)
        if len(blob) > limit: raise ValueError("Oversized source")
        return blob

def parse_icons(text):
    return {name: int(code, 16) for name, code in re.findall(r"static\s+const\s+IconData\s+([A-Za-z0-9_]+)\s*=\s*IconData\(\s*0x([0-9a-fA-F]+)", text)}

def archive_assets(blob):
    font = license_text = None
    with tarfile.open(fileobj=io.BytesIO(blob), mode="r:gz") as tar:
        for member in tar:
            name = member.name.removeprefix("./")
            if name not in {"assets/CupertinoIcons.ttf", "LICENSE"}: continue
            if not member.isfile() or not 0 < member.size < 2_000_000: raise ValueError("Invalid package asset")
            value = tar.extractfile(member).read()
            if name == "LICENSE": license_text = value
            else: font = value
    if not font or not license_text or font[:4] not in {b"\x00\x01\x00\x00", b"OTTO"}: raise ValueError("Missing Cupertino assets")
    return font, license_text

def run(destination, cache):
    destination = pathlib.Path(destination); cache = pathlib.Path(cache)
    stamp = hashlib.sha256(b"".join((HERE / name).read_bytes() for name in ("prepare-cupertino-icons.py", "render-cupertino.swift", "cupertino-symbols.json"))).hexdigest()
    def valid(folder):
        try:
            m = json.loads((folder / "manifest.json").read_text())
            return m.get("stamp") == stamp and len(m.get("generated", [])) >= 10 and all(re.fullmatch(r"[A-Za-z0-9._-]+", x) and (folder / (x + ".png")).is_file() for x in m["generated"])
        except (OSError, ValueError, TypeError): return False
    if not valid(cache):
        meta = json.loads(fetch(PACKAGE, 300_000))
        if meta.get("version") != VERSION or meta.get("archive_url") != ARCHIVE or not re.fullmatch(r"[a-fA-F0-9]{64}", meta.get("archive_sha256", "")):
            raise ValueError("Unexpected package metadata")
        blob = fetch(ARCHIVE, 4_000_000)
        if hashlib.sha256(blob).hexdigest() != meta["archive_sha256"].lower(): raise ValueError("Cupertino package digest mismatch")
        font, license_text = archive_assets(blob)
        definitions = parse_icons(fetch(DART, 2_000_000).decode("utf-8"))
        if len(definitions) < 500: raise ValueError("Incomplete Flutter icon definitions")
        symbols = json.loads((HERE / "cupertino-symbols.json").read_text())
        resolved = {s: definitions[ALIASES.get(s, s.replace(".", "_"))] for s in symbols if ALIASES.get(s, s.replace(".", "_")) in definitions}
        # The user-approved system fallbacks are not silently replaced by approximations.
        if len(resolved) < 10: raise ValueError("Insufficient icon coverage")
        with tempfile.TemporaryDirectory(prefix="kelvin-cupertino-") as directory:
            d = pathlib.Path(directory); (d / "icon.ttf").write_bytes(font); (d / "map.json").write_text(json.dumps(resolved))
            output = d / "output"
            sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True, timeout=8).strip()
            env = dict(os.environ, SDKROOT=sdk)
            subprocess.run(["/usr/bin/xcrun", "--sdk", "macosx", "swift", "-sdk", sdk, str(HERE / "render-cupertino.swift"), str(d / "icon.ttf"), str(d / "map.json"), str(output)], check=True, timeout=40, env=env)
            generated = json.loads((output / "generated.json").read_text())
            if len(generated) < 10: raise ValueError("Insufficient glyph output")
            (output / "LICENSE.txt").write_bytes(license_text)
            (output / "manifest.json").write_text(json.dumps({"version": VERSION, "flutter": FLUTTER_TAG, "archive_sha256": meta["archive_sha256"], "stamp": stamp, "generated": generated, "fallback": sorted(set(symbols)-set(generated))}, indent=2))
            cache.parent.mkdir(parents=True, exist_ok=True)
            if cache.exists(): shutil.rmtree(cache)
            shutil.copytree(output, cache)
    if destination.exists(): shutil.rmtree(destination)
    shutil.copytree(cache, destination)
    print(f"Kelvin: official Cupertino glyphs installed ({len(json.loads((destination/'manifest.json').read_text())['generated'])}); native fallback for other symbols.")

if __name__ == "__main__":
    if len(sys.argv) != 3: sys.exit("Usage: prepare-cupertino-icons.py destination cache")
    try: run(sys.argv[1], sys.argv[2])
    except (OSError, ValueError, KeyError, TypeError, tarfile.TarError, subprocess.SubprocessError) as error:
        # Keep an existing valid app buildable; no false claim of Cupertino coverage.
        print(f"warning: Kelvin Cupertino asset preparation unavailable ({type(error).__name__}); using native SF Symbols.", file=sys.stderr)
        destination = pathlib.Path(sys.argv[1])
        if destination.exists(): shutil.rmtree(destination)
        sys.exit(0)
