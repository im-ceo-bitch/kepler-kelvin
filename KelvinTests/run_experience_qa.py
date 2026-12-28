#!/usr/bin/env python3
"""One local command for an unmodified Release simulator build and two UI runs.
No credentials, deployment, App Store upload or modification of the release project.
"""
from pathlib import Path
import argparse
import datetime
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SMOKE = Path(__file__).with_name("run_native_smoke.py").resolve()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="New results directory, defaults to ~/Kelvin-QA-<timestamp>")
    parser.add_argument("--prepare-only", action="store_true", help="Validate only. Never launches Xcode.")
    parser.add_argument("--no-video", action="store_true", help="Omit dark-mode simulator video")
    args = parser.parse_args()
    if not args.prepare_only and not (sys.platform == "darwin" and shutil.which("xcrun") and shutil.which("xcodebuild")):
        parser.error("Run with Xcode 26 and iOS Simulator on macOS, or validate with --prepare-only")
    folder = (args.output or Path.home() / datetime.datetime.now().strftime("Kelvin-QA-%Y%m%d-%H%M%S")).resolve()
    if folder == ROOT or ROOT in folder.parents:
        parser.error("Choose a new directory outside the checkout to protect private results")
    folder.mkdir(mode=0o700, parents=True, exist_ok=False)
    print("Results:", folder, flush=True)
    report = {"mode": "preparation" if args.prepare_only else "simulator", "steps": {}}
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")

    def run(name, command, cwd):
        print("Starting", name, flush=True)
        with (folder / (name + ".log")).open("x") as log:
            status = subprocess.run(command, cwd=cwd, env=env, stdout=log, stderr=subprocess.STDOUT).returncode
        report["steps"][name] = status
        (folder / "results.json").write_text(json.dumps(report, indent=2) + "\n")
        print(name, "OK" if status == 0 else "FAILED (see log)", flush=True)

    # Release is built from the original tree, before the UI target and fixture exist.
    with tempfile.TemporaryDirectory(prefix="kelvin-release-") as temp:
        work = Path(temp)
        for name in ("Kelvin", "Kelvin.xcodeproj"):
            shutil.copytree(ROOT/name, work/name,
                            ignore=shutil.ignore_patterns(".build", "DerivedData", "xcuserdata", "__pycache__"))
        if (work / "Kelvin/App/KelvinStateLifecycle.swift").read_bytes() != (ROOT / "Kelvin/App/KelvinStateLifecycle.swift").read_bytes():
            raise RuntimeError("Release source mismatch")
        if args.prepare_only:
            if shutil.which("plutil"):
                run("release-project-lint", ["plutil", "-lint", "--", "Kelvin.xcodeproj/project.pbxproj",
                                             "Kelvin/Info.plist", "Kelvin/KelvinCloud.entitlements", "Kelvin/PrivacyInfo.xcprivacy"], work)
        else:
            run("xcode", ["xcodebuild", "-version"], work)
            run("release-simulator", ["xcodebuild", "-project", "Kelvin.xcodeproj", "-scheme", "Kelvin",
                "-configuration", "Release", "-destination", "generic/platform=iOS Simulator",
                "-derivedDataPath", str(work / "DerivedData"), "-resultBundlePath", str(folder / "Release.xcresult"),
                "-showBuildTimingSummary", "CODE_SIGNING_ALLOWED=NO", "build"], work)

    for name, size in (("light", "large"), ("dark", "accessibility-extra-large")):
        command = [sys.executable, str(SMOKE), "--appearance", name, "--content-size", size,
                   "--result", str(folder / (name + ".xcresult"))]
        if args.prepare_only:
            command.append("--prepare-only")
        if name == "dark":
            command.append("--functional-only")
            if not args.no_video:
                command.extend(["--video", str(folder / "dark.mp4")])
        else:
            command.extend(["--package-results", str(folder)])
        run(name, command, ROOT)
    if any(report["steps"].values()):
        raise SystemExit("One or more steps failed. Inspect results.json and logs.")
    if args.prepare_only:
        print("Preparation only. NO iOS build, tests, recordings or measurements executed.")
    else:
        print("Simulator checks completed. Physical-device review remains separate.")


if __name__ == "__main__":
    main()
