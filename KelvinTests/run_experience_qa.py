#!/usr/bin/env python3
"""One local command for an unmodified Release simulator build and isolated UI passes.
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
    parser.add_argument("--matrix", action="store_true", help="Cross both appearances with both text sizes.")
    parser.add_argument("--device", help="Exact simulated iPhone model. Defaults to iPhone 17 with iPhone 16 fallback.")
    parser.add_argument("--no-video", action="store_true", help="Omit dark-mode simulator video")
    args = parser.parse_args()
    if not args.prepare_only and not (sys.platform == "darwin" and shutil.which("xcrun") and shutil.which("xcodebuild")):
        parser.error("Run with Xcode 26.2+ and iOS Simulator on macOS, or validate with --prepare-only")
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

    if not args.prepare_only:
        run("autofill", ["bash", "KelvinTests/check-autofill.sh", "--checks-only"], ROOT)
        if report["steps"]["autofill"]:
            raise SystemExit("Vault checks failed. Inspect autofill.log.")
        run("interaction-policies", [sys.executable, str(ROOT / "KelvinTests/test_motion_interactions.py"), "-v"], ROOT)
        if report["steps"]["interaction-policies"]:
            raise SystemExit("Interaction checks failed. Inspect interaction-policies.log.")

        for suite in ("test_responsiveness", "test_vault_scope06", "test_pass_interactions06",
                      "test_pass_submission", "test_pass_session", "test_stream_rendering", "test_pass_commit"):
            run(suite, [sys.executable, "-m", "unittest", "discover", "-v", "-s", "KelvinTests", "-p", suite + ".py"], ROOT)
            if report["steps"][suite]:
                raise SystemExit("Checks failed. Inspect " + suite + ".log")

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
                                             "Kelvin/Info.plist", "Kelvin/KelvinCloud.entitlements", "Kelvin/PrivacyInfo.xcprivacy",
                                             "Kelvin/AutoFill/Info.plist", "Kelvin/AutoFill/Provider.entitlements",
                                             "Kelvin/AutoFill/PrivacyInfo.xcprivacy"], work)
        else:
            run("xcode", ["xcodebuild", "-version"], work)
            run("release-simulator", ["xcodebuild", "-project", "Kelvin.xcodeproj", "-scheme", "Kelvin",
                "-configuration", "Release", "-destination", "generic/platform=iOS Simulator",
                "-derivedDataPath", str(work / "DerivedData"), "-resultBundlePath", str(folder / "Release.xcresult"),
                "-showBuildTimingSummary", "CODE_SIGNING_ALLOWED=NO", "build"], work)

    configurations = [("light", "light", "large"), ("dark", "dark", "accessibility-extra-large")]
    if args.matrix:
        configurations.extend([("dark-standard", "dark", "large"), ("light-accessible", "light", "accessibility-extra-large")])
    report["device"] = args.device or "automatic"
    report["profiles"] = {name: {"appearance": mode, "text": size} for name, mode, size in configurations}
    for name, mode, size in configurations:
        command = [sys.executable, str(SMOKE), "--appearance", mode, "--content-size", size,
                   "--result", str(folder / (name + ".xcresult"))]
        if args.device:
            command.extend(["--device", args.device])
        if args.prepare_only:
            command.append("--prepare-only")
        if name != "light":
            command.append("--functional-only")
            if name == "dark" and not args.no_video:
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
