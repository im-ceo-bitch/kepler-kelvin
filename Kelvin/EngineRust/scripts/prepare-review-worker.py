#!/usr/bin/env python3
"""Generate a review LaunchAgent plist; does NOT register or run a service."""
import argparse
import os
import pathlib
import plistlib
import subprocess
import sys

LABEL = "ac.kelvin.background.review"
def prepare(app, output):
    app = app.resolve(strict=True)
    if app.suffix != ".app":
        raise ValueError("Select built KelvinMac.app")
    with (app / "Contents/Info.plist").open("rb") as f:
        info = plistlib.load(f)
    if info.get("CFBundleIdentifier") != "com.kelvin.ac.mac":
        raise ValueError("Not the Kelvin macOS target")
    name = info.get("CFBundleExecutable")
    if not isinstance(name,str) or name != "KelvinMac":
        raise ValueError("Unexpected executable identity")
    binary = app / "Contents/MacOS" / name
    if binary.is_symlink() or not binary.is_file() or not os.access(binary, os.X_OK):
        raise ValueError("Missing executable")
    if sys.platform != "darwin":
        raise ValueError("Review signing must be verified on the actual Mac")
    subprocess.run(["/usr/bin/codesign","--verify","--strict",str(app)],check=True,
                   stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    plist = {
        "Label": LABEL,
        "ProgramArguments": [str(binary), "--kelvin-background-review"],
        "RunAtLoad": True,
        "KeepAlive": {"SuccessfulExit": False},
        "ThrottleInterval": 30,
        "ProcessType": "Background",
        "LimitLoadToSessionType": "Aqua",
    }
    # Never create in a registered LaunchAgents path; explicit separate operator deployment.
    if any(p in {"LaunchAgents","LaunchDaemons"} for p in output.parent.resolve().parts):
        raise ValueError("Generate into private review directory, never directly into launchd")
    fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os,"O_NOFOLLOW",0),0o600)
    with os.fdopen(fd,"wb") as f:
        plistlib.dump(plist,f)
        f.flush(); os.fsync(f.fileno())
    return plist

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--app",required=True,type=pathlib.Path)
    p.add_argument("--output",required=True,type=pathlib.Path)
    args=p.parse_args()
    try:
        prepare(args.app,args.output)
    except (OSError,ValueError,subprocess.CalledProcessError) as e:
        p.exit(1,f"Preparation failed: {type(e).__name__}\n")
    print("Review plist generated; not installed, not launched.")
if __name__=="__main__":main()
