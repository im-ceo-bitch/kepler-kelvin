#!/usr/bin/env python3
"""Build and run the real app in a new, disposable iOS simulator.

No changes are made to the production Xcode project, signing, deployment
workflow, existing simulator or account. Results remain outside the checkout.
Requires macOS, Xcode 26 and an installed iOS 26+ simulator runtime.
"""
from pathlib import Path
import argparse
import json
import os
import re
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PREFIX = "A762000000000000000000"
def ident(n):
    return PREFIX + f"{n:02X}"

def prepare(copy):
    """Create a UI-test-only target in a private copy, not the release project."""
    for name in ("Kelvin", "Kelvin.xcodeproj", "KelvinTests"):
        shutil.copytree(ROOT / name, copy / name, ignore=shutil.ignore_patterns(".build", "DerivedData", "xcuserdata", "__pycache__"))
    project = copy / "Kelvin.xcodeproj/project.pbxproj"
    src = project.read_text()
    target, source, buildfile, product, sources, frameworks, resources, configs, debug, release, proxy, dependency = [ident(i) for i in range(1, 13)]
    assert len(target) == 24 and PREFIX not in src
    main = "000000000000000000000007"
    proj = "000000000000000000000008"
    objects = f"""
        {source} = {{ isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "KelvinTests/KelvinNavigationSmoke.swift"; sourceTree = SOURCE_ROOT; }};
        {buildfile} = {{ isa = PBXBuildFile; fileRef = {source}; }};
        {product} = {{ isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = KelvinNavigationSmoke.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};
        {sources} = {{ isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({buildfile}); runOnlyForDeploymentPostprocessing = 0; }};
        {frameworks} = {{ isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};
        {resources} = {{ isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};
        {proxy} = {{ isa = PBXContainerItemProxy; containerPortal = {proj}; proxyType = 1; remoteGlobalIDString = {main}; remoteInfo = Kelvin; }};
        {dependency} = {{ isa = PBXTargetDependency; target = {main}; targetProxy = {proxy}; }};
        {target} = {{ isa = PBXNativeTarget; buildConfigurationList = {configs}; buildPhases = ({sources}, {frameworks}, {resources}); buildRules = (); dependencies = ({dependency}); name = KelvinNavigationSmoke; productName = KelvinNavigationSmoke; productReference = {product}; productType = "com.apple.product-type.bundle.ui-testing"; }};
        {configs} = {{ isa = XCConfigurationList; buildConfigurations = ({debug}, {release}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; }};
"""
    for config, name in ((debug, "Debug"), (release, "Release")):
        objects += f"""
        {config} = {{ isa = XCBuildConfiguration; name = {name}; buildSettings = {{ PRODUCT_BUNDLE_IDENTIFIER = com.kelvin.ac.NavigationSmoke; PRODUCT_NAME = "$(TARGET_NAME)"; GENERATE_INFOPLIST_FILE = YES; IPHONEOS_DEPLOYMENT_TARGET = 26.0; SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = "1,2"; SUPPORTED_PLATFORMS = iphonesimulator; TEST_TARGET_NAME = Kelvin; CODE_SIGNING_ALLOWED = NO; SKIP_INSTALL = YES; LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks"); }}; }};
"""
    assert src.count("objects = {") == 1
    src = src.replace("objects = {", "objects = {" + objects, 1)
    def add(group_id, field, new_id):
        nonlocal src
        pattern = rf"({group_id} = \{{[^\n]*?{field} = \()"
        src, count = re.subn(pattern, rf"\g<1>{new_id}, ", src, count=1)
        assert count == 1, (group_id, field)
    add("000000000000000000000001", "children", source)
    add("000000000000000000000002", "children", product)
    add(proj, "targets", target)
    # XCTest identifies the target application through the project's target attributes.
    src, count = re.subn(r"(LastUpgradeCheck = 2600;)", rf"\g<1> TargetAttributes = {{ {target} = {{ TestTargetID = {main}; }}; }};", src, count=1)
    assert count == 1
    project.write_text(src)
    scheme = ET.parse(copy / "Kelvin.xcodeproj/xcshareddata/xcschemes/Kelvin.xcscheme")
    root = scheme.getroot()
    def reference(parent):
        ET.SubElement(parent, "BuildableReference", BuildableIdentifier="primary", BlueprintIdentifier=target, BuildableName="KelvinNavigationSmoke.xctest", BlueprintName="KelvinNavigationSmoke", ReferencedContainer="container:Kelvin.xcodeproj")
    entry = ET.SubElement(root.find("BuildAction/BuildActionEntries"), "BuildActionEntry", buildForTesting="YES", buildForRunning="NO", buildForProfiling="NO", buildForArchiving="NO", buildForAnalyzing="NO")
    reference(entry)
    testing = root.find("TestAction")
    testing.set("selectedDebuggerIdentifier", "Xcode.DebuggerFoundation.Debugger.LLDB")
    testing.set("selectedLauncherIdentifier", "Xcode.DebuggerFoundation.Launcher.LLDB")
    testing.set("shouldUseLaunchSchemeArgsEnv", "YES")
    reference(ET.SubElement(ET.SubElement(testing, "Testables"), "TestableReference", skipped="NO", parallelizable="NO"))
    scheme.write(copy / "Kelvin.xcodeproj/xcshareddata/xcschemes/KelvinSmoke.xcscheme", encoding="UTF-8", xml_declaration=True)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare-only", action="store_true", help="Verify isolated project injection without launching Xcode")
    parser.add_argument("--result", type=Path, default=Path.cwd() / "KelvinNavigationSmoke.xcresult")
    args = parser.parse_args()
    if not args.prepare_only and (not shutil.which("xcodebuild") or not shutil.which("xcrun")):
        parser.error("Native execution unavailable: macOS Xcode 26 required")
    result = args.result.absolute()
    if not args.prepare_only and result.exists():
        parser.error("Choose a fresh result path; existing results will not be overwritten")
    with tempfile.TemporaryDirectory(prefix="kelvin-ui-smoke-") as directory:
        copy = Path(directory) / "project"; copy.mkdir()
        prepare(copy)
        if args.prepare_only:
            print("Isolated smoke target and scheme prepared; NO native tests executed.")
            return
        subprocess.run(["plutil", "-lint", str(copy / "Kelvin.xcodeproj/project.pbxproj")], check=True)
        runtimes = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "-j"]))["runtimes"]
        available = [r for r in runtimes if r.get("isAvailable") and r["identifier"].split(".")[-1].startswith("iOS-") and int(r["version"].split(".")[0]) >= 26]
        if not available:
            raise SystemExit("No available iOS 26+ simulator runtime")
        runtime = max(available, key=lambda r: tuple(map(int, r["version"].split("."))))
        types = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devicetypes", "-j"]))["devicetypes"]
        phones = [d for d in types if d["name"] == "iPhone 17"] or [d for d in types if d["name"].startswith("iPhone 16")]
        if not phones:
            raise SystemExit("No compatible iPhone device type installed")
        udid = subprocess.check_output(["xcrun", "simctl", "create", "Kelvin isolated smoke", phones[0]["identifier"], runtime["identifier"]], text=True).strip()
        try:
            subprocess.run(["xcrun", "simctl", "boot", udid], check=True)
            subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True)
            env = os.environ.copy(); env.pop("SPYDER_REQUIRE_LIGHT_NODE", None)
            subprocess.run(["xcodebuild", "-project", str(copy / "Kelvin.xcodeproj"), "-scheme", "KelvinSmoke", "-destination", "platform=iOS Simulator,id=" + udid, "-derivedDataPath", str(Path(directory) / "DerivedData"), "-resultBundlePath", str(result), "-parallel-testing-enabled", "NO", "CODE_SIGNING_ALLOWED=NO", "test"], cwd=copy, env=env, check=True)
        finally:
            subprocess.run(["xcrun", "simctl", "shutdown", udid], check=False)
            subprocess.run(["xcrun", "simctl", "delete", udid], check=False)
    print("Native UI smoke passed:", result)

if __name__ == "__main__":
    main()
