"""Validate Kelvin's source or processed Info.plist before TestFlight upload."""
import plistlib
import sys
from pathlib import Path

path = Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
base = "UISupportedInterfaceOrientations"
phone = {"UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft",
         "UIInterfaceOrientationLandscapeRight"}
ipad = phone | {"UIInterfaceOrientationPortraitUpsideDown"}


def check(key, expected):
    values = info.get(key)
    if not isinstance(values, list) or len(values) != len(expected) or set(values) != expected:
        sys.exit(f"{path}: {key} must contain {', '.join(sorted(expected))}")


# A device-qualified entry overrides the base entry on that device.
check(base + "~iphone" if base + "~iphone" in info else base, phone)
check(base + "~ipad", ipad)
if info.get("UIRequiresFullScreen~ipad", info.get("UIRequiresFullScreen", False)) is not False:
    sys.exit(f"{path}: full-screen-only mode disables iPad multitasking")
