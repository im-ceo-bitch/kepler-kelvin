#!/usr/bin/env python3
"""Compare the unmodified input revision and the working tree on disposable simulators."""
import argparse
from contextlib import contextmanager
from pathlib import Path, PurePosixPath
import hashlib
import html
import json
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DRIVER = ROOT / "KelvinTests/run_native_smoke.py"
BASE = "21139879c298e4a4ff1b2dd019ddd4b5fb172b62"
DIGEST = "3907e02e54c77d0cd9631f96e267d02ff76b4982765fd647014ea6fef0c57c50"
NAMES = ("01_Entry", "02_Pass", "03_Vault", "04_ID", "05_Appearance", "06_Keyboard")
LABELS = ("Первый запуск", "Kelvin Pass", "Kelvin Vault", "Kelvin ID", "Оформление", "Ввод с клавиатурой")
ROOTS = ("Kelvin", "Kelvin.xcodeproj")
LIMIT = 128 * 1024 * 1024


def digest(root):
    files = {}
    for folder in ROOTS:
        for file in (root / folder).rglob("*"):
            if file.is_symlink():
                raise ValueError("Symbolic links in review source")
            if file.is_file():
                files[file.relative_to(root).as_posix()] = hashlib.sha256(file.read_bytes()).digest()
    return hashlib.sha256(b"".join((key + "\0").encode() + files[key] for key in sorted(files))).hexdigest()


def unpack(archive, target):
    """Only project and app sources from the pinned, pre-update repository."""
    total = 0
    seen = set()
    with zipfile.ZipFile(archive) as z:
        if len(z.infolist()) > 5000:
            raise ValueError("Unexpected source archive")
        for info in z.infolist():
            if info.is_dir():
                continue
            raw = info.filename
            parts = raw.split("/")
            if ("\\" in raw or any(p in ("", ".", "..") for p in parts)
                    or stat.S_IFMT(info.external_attr >> 16) not in (0, stat.S_IFREG)):
                raise ValueError("Invalid file in baseline")
            if parts[0] not in ROOTS:
                parts = parts[1:]
            if not parts or parts[0] not in ROOTS:
                continue
            name = PurePosixPath(*parts).as_posix().casefold()
            total += info.file_size
            if name in seen or total > LIMIT:
                raise ValueError("Duplicate path or oversized baseline")
            seen.add(name)
            file = target.joinpath(*parts)
            file.parent.mkdir(exist_ok=True, parents=True)
            with file.open("xb") as output:
                output.write(z.read(info))
    if digest(target) != DIGEST:
        raise ValueError("Baseline code differs from original Kelvin " + BASE)


@contextmanager
def baseline(source):
    with tempfile.TemporaryDirectory(prefix="kelvin-review-") as temp:
        root = Path(temp)
        if source is None:
            source = root / "original.zip"
            subprocess.run(["git", "archive", "--format=zip", "--output=" + str(source),
                            BASE, *ROOTS], cwd=ROOT, check=True)
        unpack(source, root)
        yield root


def rows(node):
    if isinstance(node, dict):
        if "exportedFileName" in node:
            yield node
        else:
            for child in node.values():
                yield from rows(child)
    elif isinstance(node, list):
        for child in node:
            yield from rows(child)


def collect(folder, destination):
    found = {}
    for item in rows(json.loads((folder / "manifest.json").read_text())):
        label = item.get("suggestedHumanReadableName") or item.get("name") or ""
        for name in NAMES:
            if not re.match(r"^KelvinReview_" + re.escape(name) + r"(?:[._ -]|$)", label):
                continue
            path = folder / item["exportedFileName"]
            if (path.is_symlink() or path.resolve().parent != folder.resolve()
                    or not path.is_file() or name in found):
                raise ValueError("Invalid or duplicate attachment " + name)
            with path.open("rb") as f:
                header = f.read(24)
            if len(header) != 24 or not header.startswith(b"\x89PNG\r\n\x1a\n") or header[12:16] != b"IHDR":
                raise ValueError("Expected a lossless PNG for " + name)
            found[name] = struct.unpack(">II", header[16:])
            shutil.copyfile(path, destination / (name + ".png"))
    if set(found) != set(NAMES):
        raise ValueError("Review captures missing: " + str(sorted(set(NAMES) - set(found))))
    return found


def export(result, dest):
    dest.mkdir()
    with tempfile.TemporaryDirectory(prefix="kelvin-captures-") as temp:
        folder = Path(temp) / "export"
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
                        "--output-path", str(folder)], check=True)
        return collect(folder, dest)


def page(directory, device, profiles):
    parts = ['''<!doctype html><html lang="ru"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' file:; style-src 'unsafe-inline'">
<title>Kelvin · Сравнение версий</title>
<style>html{color-scheme:light dark}body{font:16px system-ui;max-width:950px;margin:auto;padding:1.1rem}
section{display:grid;grid-template-columns:1fr 1fr;gap:1.2rem}figure{margin:0}
h1{font-size:1.8rem}h2{margin-top:2.4rem}h3{font-weight:500;margin-top:2rem}
a{color:inherit}img{width:100%;height:auto}figcaption{margin-bottom:.6rem}
@media print{section{break-inside:avoid}img{max-height:78vh;object-fit:contain}}</style>
<body><h1>Kelvin · Сравнение версий</h1>''', "<p>" + html.escape(device) +
             " · Локальный профиль. Для просмотра в исходном размере откройте кадр.</p>"]
    for label, appearance, size in profiles:
        parts.append("<h2>" + ("Светлая тема" if appearance == "light" else "Тёмная тема") +
                     " · " + ("Стандартный текст" if size == "large" else "Увеличенный текст") + "</h2>")
        for name, title in zip(NAMES, LABELS):
            parts.append("<h3>" + title + "</h3><section>")
            for stage, version in (("before", "До · " + BASE[:8]), ("after", "После · 2.0")):
                link = f"{label}/{stage}/{name}.png"
                parts.append(f'<figure><figcaption>{version}</figcaption><a href="{link}">'
                             f'<img loading="lazy" src="{link}" alt="{title} · {version}"></a></figure>')
            parts.append("</section>")
    (directory / "index.html").write_text("\n".join(parts) + "</body></html>", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before", type=Path, help="Original kepler-kelvin-main ZIP. Otherwise use the pinned Git revision.")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--device", default="iPhone 17")
    parser.add_argument("--matrix", action="store_true")
    parser.add_argument("--prepare-only", action="store_true")
    args = parser.parse_args()
    output = args.output.resolve()
    if output.exists() or output == ROOT or ROOT in output.parents:
        parser.error("Choose a new folder outside the repository")
    if not args.prepare_only and (sys.platform != "darwin" or not shutil.which("xcodebuild")):
        parser.error("Run on Mac with Xcode or use --prepare-only")
    profiles = [("light", "light", "large"), ("dark-ax", "dark", "accessibility-extra-large")]
    if args.matrix:
        profiles += [("dark", "dark", "large"), ("light-ax", "light", "accessibility-extra-large")]
    with baseline(args.before) as before:
        output.mkdir(mode=0o700, parents=True)
        status = dict(base=BASE, source=digest(ROOT), device=args.device, profiles=profiles,
                      mode="preparation" if args.prepare_only else "simulator", completed=[])
        report = output / "review.json"
        report.write_text(json.dumps(status, indent=2))
        for label, appearance, size in profiles:
            parent = output / label
            parent.mkdir()
            dimensions = []
            for stage, tree in (("before", before), ("after", ROOT)):
                result = parent / (stage + ".xcresult")
                cmd = [sys.executable, str(DRIVER), "--device", args.device, "--appearance", appearance,
                       "--content-size", size, "--comparison-source", str(tree), "--result", str(result)]
                if args.prepare_only:
                    cmd.append("--prepare-only")
                with (parent / (stage + ".log")).open("x") as log:
                    subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT,
                                   env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"), check=True)
                if not args.prepare_only:
                    dimensions.append(export(result, parent / stage))
            if dimensions and dimensions[0] != dimensions[1]:
                raise ValueError("Capture dimensions do not match")
            if digest(ROOT) != status["source"]:
                raise RuntimeError("Kelvin source changed during comparison")
            status["completed"].append(label)
            report.write_text(json.dumps(status, indent=2))
            print(label, status["mode"], "OK", flush=True)
        if args.prepare_only:
            print("No build, simulator, screenshots or visual comparison performed.")
        else:
            page(output, args.device, profiles)
            print("Review the paired screenshots in", output / "index.html")


if __name__ == "__main__":
    main()
