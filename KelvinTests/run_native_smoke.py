#!/usr/bin/env python3
"""Build and run the real app in a new, disposable iOS simulator.

No changes are made to the production Xcode project, signing, deployment
workflow, existing simulator or account. Use --result to choose a fresh .xcresult path.
Requires macOS, Xcode 26 and an installed iOS 26+ simulator runtime.
"""
from pathlib import Path
import argparse
import json
import os
import re
import signal
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PREFIX = "A762000000000000000000"
def ident(n):
    return PREFIX + f"{n:02X}"

def prepare(copy, comparison=None):
    """Create a UI-test-only target in a private copy, not the release project."""
    source_root = comparison or ROOT
    for name in ("Kelvin", "Kelvin.xcodeproj"):
        shutil.copytree(source_root / name, copy / name,
                        ignore=shutil.ignore_patterns(".build", "DerivedData", "xcuserdata", "__pycache__", ".swiftpm"))
    (copy / "KelvinTests").mkdir()
    driver = "KelvinVisualReview.swift" if comparison else "KelvinNavigationSmoke.swift"
    shutil.copyfile(ROOT / "KelvinTests" / driver, copy / "KelvinTests/KelvinNavigationSmoke.swift")
    lifecycle = copy / "Kelvin/App/KelvinStateLifecycle.swift"
    text = lifecycle.read_text()
    marker = '                initialRestoreComplete = true; cloudStatus = "Stored on this device"'
    if text.count(marker) != 1:
        raise RuntimeError("Cannot safely identify the local-account test insertion point")
    fixture = r'''
                #if targetEnvironment(simulator)
                // Only injected by the disposable UI test harness after local onboarding.
                // Seed through the same encrypted store used for an ordinary private turn.
                if ProcessInfo.processInfo.arguments.contains("-KelvinUITestHistory"),
                   let space = await loaded.workspaces().first,
                   try await loaded.unifiedPass(space.id).messages.isEmpty {
                    for n in 0..<80 {
                        let user = Message(role: .user, text: "Fixture question " + String(n))
                        let code = "\n\n```swift\nlet value = " + String(n) + "\n```"
                        let body = n % 10 == 0
                            ? String(repeating: "This **local** paragraph contains `code`, Arabic نص and Russian текст.\n\n", count: 24)
                            : "A short synthetic answer in **Markdown**."
                        var answer = Message(role: .assistant, text: body + code)
                        answer.replyToID = user.id
                        answer.passTopicID = n == 40 ? UUID(uuidString: "686E45BF-E2FD-4B10-8369-23E41D707AE8") : user.id
                        answer.passTopicTitle = n == 40 ? "Orchard" : "Sample thread " + String(n)
                        _ = try await loaded.appendVaultExchange(user: user, assistant: answer, conversation: nil,
                                                                workspace: space.id, privateChat: true)
                    }
                }
                #endif
'''
    if comparison is None:
        lifecycle.write_text(text.replace(marker, fixture + marker, 1))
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

def compatible_pair(available, types, preferred):
    versions = sorted(available, key=lambda r: tuple(map(int, r["version"].split("."))), reverse=True)
    for name in preferred:
        for runtime in versions:
            supported = {entry.get("identifier") if isinstance(entry, dict) else entry
                         for entry in runtime.get("supportedDeviceTypes", [])}
            for phone in types:
                if (name.startswith("iPhone ") and phone["name"] == name and
                        (not supported or phone["identifier"] in supported)):
                    return runtime, phone
    raise SystemExit("No compatible iOS 26+ runtime for " + ", ".join(preferred))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare-only", action="store_true", help="Verify isolated project injection without launching Xcode")
    parser.add_argument("--result", type=Path, default=Path.cwd() / "KelvinNavigationSmoke.xcresult")
    parser.add_argument("--device", help="Exact installed iPhone model. Reject unavailable models instead of substituting.")
    parser.add_argument("--appearance", choices=("light", "dark"), default="light")
    parser.add_argument("--content-size", choices=("large", "accessibility-extra-large"), default="large")
    parser.add_argument("--video", type=Path, help="Optional new MP4 of the disposable simulator. Keep off during performance tests.")
    parser.add_argument("--functional-only", action="store_true", help="Exclude launch and scroll benchmarks")
    parser.add_argument("--package-results", type=Path, help="Also run the editor and renderer package tests in this simulator")
    parser.add_argument("--comparison-source", type=Path, help="Isolated local review of a trusted Kelvin source tree")
    args = parser.parse_args()
    if args.comparison_source and (args.package_results or args.video):
        parser.error("Comparison captures run separately from package and video tests")
    packages = ("NativeComposerKit", "KelvinRichResponses")
    if args.package_results:
        args.package_results = args.package_results.resolve()
        if not args.package_results.is_dir() or any((args.package_results / (name + ".xcresult")).exists() for name in packages):
            parser.error("Choose an existing directory with unused package result names")

    if args.video and not args.functional_only:
        parser.error("Record only functional runs to avoid biasing benchmarks")
    if args.video and (args.video.exists() or args.video.suffix.lower() != ".mp4"):
        parser.error("Choose a new .mp4 path")

    if not args.prepare_only and (not shutil.which("xcodebuild") or not shutil.which("xcrun")):
        parser.error("Native execution unavailable: macOS Xcode 26 required")
    result = args.result.absolute()
    if not args.prepare_only and result.exists():
        parser.error("Choose a fresh result path; existing results will not be overwritten")
    with tempfile.TemporaryDirectory(prefix="kelvin-ui-smoke-") as directory:
        copy = Path(directory) / "project"; copy.mkdir()
        prepare(copy, args.comparison_source)
        checked = ET.parse(copy / "Kelvin.xcodeproj/xcshareddata/xcschemes/KelvinSmoke.xcscheme")
        entry = checked.find("TestAction/Testables/TestableReference/BuildableReference")
        if entry is None or entry.get("BlueprintName") != "KelvinNavigationSmoke":
            raise RuntimeError("No runnable smoke test target in generated scheme")
        if shutil.which("plutil") or not args.prepare_only:
            subprocess.run(["plutil", "-lint", "--", str(copy / "Kelvin.xcodeproj/project.pbxproj")], check=True)
        if shutil.which("swiftc"):
            subprocess.run(["swiftc", "-frontend", "-parse", "-target", "arm64-apple-ios26.0",
                            str(copy / "KelvinTests/KelvinNavigationSmoke.swift"),
                            str(copy / "Kelvin/App/KelvinStateLifecycle.swift")], check=True)
        if args.prepare_only:
            print("Isolated smoke target and scheme prepared; NO native tests executed.")
            return
        runtimes = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "-j"]))["runtimes"]
        available = [r for r in runtimes if r.get("isAvailable") and r["identifier"].split(".")[-1].startswith("iOS-") and int(r["version"].split(".")[0]) >= 26]
        if not available:
            raise SystemExit("No available iOS 26+ simulator runtime")
        types = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devicetypes", "-j"]))["devicetypes"]
        preferred = [args.device] if args.device else ["iPhone 17", "iPhone 16", "iPhone 16 Pro"]
        runtime, phone = compatible_pair(available, types, preferred)
        phones = [phone]
        print("Selected", phones[0]["name"], runtime["identifier"], args.appearance, args.content_size, flush=True)
        udid = subprocess.check_output(["xcrun", "simctl", "create", "Kelvin isolated smoke", phones[0]["identifier"], runtime["identifier"]], text=True).strip()
        try:
            subprocess.run(["xcrun", "simctl", "boot", udid], check=True)
            subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True)
            subprocess.run(["xcrun","simctl","ui",udid,"appearance",args.appearance], check=True)
            subprocess.run(["xcrun","simctl","ui",udid,"content_size",args.content_size], check=True)
            env = os.environ.copy(); env.pop("SPYDER_REQUIRE_LIGHT_NODE", None)
            package_failures = []
            if args.package_results:
                for name in packages:
                    path = copy / "Kelvin" / ("RichResponses" if name == "KelvinRichResponses" else name)
                    package = subprocess.run(["xcodebuild", "-scheme", name,
                        "-destination", "platform=iOS Simulator,id=" + udid,
                        "-derivedDataPath", str(Path(directory) / (name + "-derived")),
                        "-resultBundlePath", str(args.package_results / (name + ".xcresult")),
                        "-parallel-testing-enabled", "NO", "CODE_SIGNING_ALLOWED=NO", "test"],
                        cwd=path, env=env)
                    if package.returncode:
                        package_failures.append(name)
            cmd = ["xcodebuild", "-project", str(copy / "Kelvin.xcodeproj"), "-scheme", "KelvinSmoke",
                   "-destination", "platform=iOS Simulator,id=" + udid,
                   "-derivedDataPath", str(Path(directory) / "DerivedData"),
                   "-parallel-testing-enabled", "NO", "CODE_SIGNING_ALLOWED=NO"]
            subprocess.run([*cmd, "build-for-testing"], cwd=copy, env=env, check=True)
            skips = []
            if args.functional_only:
                skips = ["-skip-testing:KelvinNavigationSmoke/KelvinNavigationSmoke/" + test
                         for test in ("testLaunchMeasurement", "testSettingsScrollMeasurement")]
            recorder = None
            try:
                if args.video:
                    recorder = subprocess.Popen(["xcrun", "simctl", "io", udid, "recordVideo", str(args.video.absolute())])
                subprocess.run([*cmd, "-resultBundlePath", str(result), *skips, "test-without-building"],
                               cwd=copy, env=env, check=True)
            finally:
                if recorder:
                    if recorder.poll() is None:
                        recorder.send_signal(signal.SIGINT)
                    try:
                        recorder.wait(timeout=30)
                    except subprocess.TimeoutExpired:
                        recorder.kill()
                        recorder.wait()
                        raise
            summary = json.loads(subprocess.check_output(
                ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)]))
            required = 1 if args.comparison_source else len(re.findall(r"func test\w+\(",
                (copy / "KelvinTests/KelvinNavigationSmoke.swift").read_text())) - len(skips)
            if (required < 1 or summary.get("passedTests", 0) < required or
                    summary.get("failedTests", 0) or summary.get("skippedTests", 0)):
                raise RuntimeError(f'Incomplete XCTest run. Expected {required} successful tests.')
            print("Verified successful UI tests:", summary["passedTests"])
            if args.video and (not args.video.is_file() or not args.video.stat().st_size):
                raise RuntimeError("Simulator video missing")
            if package_failures:
                raise RuntimeError("Failed iOS package tests: " + ", ".join(package_failures))
        finally:
            subprocess.run(["xcrun", "simctl", "shutdown", udid], check=False)
            subprocess.run(["xcrun", "simctl", "delete", udid], check=False)
    print("Native UI smoke passed:", result)

if __name__ == "__main__":
    main()
