#!/usr/bin/env python3
"""Verify the exact installed Kelvin 2.0 overlay, including separately supplied workflows."""
from pathlib import Path, PurePosixPath
import argparse
import hashlib
import json
import re

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = "docs/updates/Kelvin-2.0-SHA256.json"
WORKFLOWS = {f".github/workflows/testflight-{arch}.yml" for arch in ("intel", "mac-intel", "apple-silicon")}


def compare(root, manifest, source_only=False):
    groups = [manifest["overlay"]]
    if set(manifest["workflows"]) != WORKFLOWS or not groups[0]:
        raise ValueError("Invalid release inventory")
    if not source_only:
        groups.append(manifest["workflows"])
    errors = []
    seen = set()
    for group in groups:
        for path, expected in group.items():
            parts = PurePosixPath(path).parts
            if (not parts or ".." in parts or "\\" in path or path.casefold() in seen
                    or not re.fullmatch("[0-9a-f]{64}", expected)
                    or (group is groups[0] and parts[0] not in {"Kelvin", "KelvinTests", "Kelvin.xcodeproj", "docs"})):
                raise ValueError("Unexpected entry in release inventory")
            seen.add(path.casefold())
            file = root.joinpath(*parts)
            if not file.is_file() or file.resolve() != file:
                errors.append("Missing or linked: " + path)
            elif hashlib.sha256(file.read_bytes()).hexdigest() != expected:
                errors.append("Different bytes: " + path)
    return errors


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-only", action="store_true", help="Check the ZIP content before installing the workflow files")
    args = parser.parse_args()
    data = json.loads((ROOT / MANIFEST).read_text())
    problems = compare(ROOT, data, args.source_only)
    if problems:
        raise SystemExit("\n".join(problems))
    print("Source files match the update:", len(data["overlay"]))
    print("Workflows not checked" if args.source_only else "All three workflows match")
