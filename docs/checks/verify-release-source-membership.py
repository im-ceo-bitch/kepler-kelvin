"""Static project checks and signing checks shared by local audit and CI."""
import argparse
import datetime
import fnmatch
import hashlib
import json
import plistlib
import re
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

TEAM = "HVT4U96286"
BUNDLE = "com.kelvin.ac"
APP_ID = f"{TEAM}.{BUNDLE}"
CONTAINER = "iCloud.com.kelvin.ac"
PROJECT = Path("Kelvin.xcodeproj")
ENTITLEMENTS = Path("Kelvin/KelvinCloud.entitlements")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def plist(path):
    return plistlib.loads(Path(path).read_bytes())


def project():
    data = json.loads(subprocess.check_output(
        ["plutil", "-convert", "json", "-o", "-", str(PROJECT / "project.pbxproj")]))
    objects = data["objects"]
    root = objects[data["rootObject"]]
    targets = [(i, objects[i]) for i in root["targets"] if objects[i]["name"] == "Kelvin"]
    require(len(targets) == 1, "Expected one Kelvin target")
    target_id, target = targets[0]
    require(target["productType"] == "com.apple.product-type.application", "Wrong target type")
    scheme = ET.parse(PROJECT / "xcshareddata/xcschemes/Kelvin.xcscheme")
    refs = scheme.findall(".//BuildableReference")
    require(refs and all(r.get("BlueprintIdentifier") == target_id and
            r.get("ReferencedContainer") == "container:Kelvin.xcodeproj" for r in refs),
            "Shared scheme points to the wrong target")
    require(scheme.find("ArchiveAction").get("buildConfiguration") == "Release" and
            scheme.find(".//BuildActionEntry").get("buildForArchiving") == "YES", "Invalid archive action")
    configs = [objects[i] for i in objects[target["buildConfigurationList"]]["buildConfigurations"]]
    require({c["name"] for c in configs} >= {"Debug", "Release"}, "Missing configuration")
    for config in configs:
        s = config["buildSettings"]
        for key, value in {"PRODUCT_BUNDLE_IDENTIFIER": BUNDLE, "DEVELOPMENT_TEAM": TEAM,
                           "CODE_SIGN_ENTITLEMENTS": str(ENTITLEMENTS), "INFOPLIST_FILE": "Kelvin/Info.plist",
                           "IPHONEOS_DEPLOYMENT_TARGET": "17.0"}.items():
            require(s.get(key) == value, f"Unexpected {key} in {config['name']}")
        require(re.fullmatch(r"[0-9]+(\.[0-9]+){0,2}", s["MARKETING_VERSION"]), "Invalid version")
    sources = [objects[objects[f]["fileRef"]]["path"] for phase in target["buildPhases"]
               if objects[phase]["isa"] == "PBXSourcesBuildPhase" for f in objects[phase]["files"]]
    require(len(sources) == len(set(sources)), "Duplicate source in iOS target")
    required_sources = {str(p) for p in Path("Kelvin/Sources/KelvinEngine").glob("*.swift")}
    # The legacy App/KelvinStore.swift is not the active application state.
    required_sources |= {str(p) for p in Path("Kelvin/App").glob("*.swift") if p.name != "KelvinStore.swift"}
    require(required_sources <= set(sources), f"Disconnected active source(s): {sorted(required_sources - set(sources))}")
    require(all(Path(p).is_file() for p in sources), "Missing source file in target")
    require(not any(p.startswith(("Kelvin/Features/", "Kelvin/Design/", "Kelvin/Core/")) or p == "Kelvin/App/KelvinStore.swift" for p in sources),
            "Legacy parallel app architecture was compiled into target")
    resources = [objects[objects[f]["fileRef"]]["path"] for phase in target["buildPhases"]
                 if objects[phase]["isa"] == "PBXResourcesBuildPhase" for f in objects[phase]["files"]]
    require("Kelvin/PrivacyInfo.xcprivacy" in resources, "Missing privacy manifest in target")
    plist("Kelvin/PrivacyInfo.xcprivacy")
    require(BUNDLE + ".memory" in [d["UTTypeIdentifier"] for d in plist("Kelvin/Info.plist")
                                   ["UTExportedTypeDeclarations"]], "Unexpected exported UTType")
    ent = plist(ENTITLEMENTS)
    require(ent.get("com.apple.developer.icloud-container-identifiers") == [CONTAINER] and
            ent.get("com.apple.developer.icloud-services") == ["CloudKit"], "Unexpected CloudKit settings")
    require(not list(Path(".").glob("kelvin-update-*.zip")), "Wait for the ZIP unpacker to finish")
    require(subprocess.run(["git", "grep", "-q", "-F", "com.kepler.kelvin", "--", "Kelvin", str(PROJECT)]).returncode == 1,
            "Stale release identifiers or git search error")


def permits(grant, requested):
    if isinstance(requested, list):
        return all(permits(grant, item) for item in requested)
    if isinstance(grant, list):
        return any(permits(item, requested) for item in grant)
    if isinstance(grant, str) and isinstance(requested, str):
        return fnmatch.fnmatchcase(requested, grant)
    return type(grant) is type(requested) and grant == requested


def verify_profile(path):
    profile = plist(path)
    grants = profile["Entitlements"]
    require(profile["Name"] == "Kelvin iOS App Store" and profile["TeamIdentifier"] == [TEAM]
            and grants["application-identifier"] == APP_ID and grants["com.apple.developer.team-identifier"] == TEAM,
            "Unexpected profile identity")
    require("iOS" in profile["Platform"] and not profile.get("ProvisionsAllDevices")
            and "ProvisionedDevices" not in profile and grants.get("beta-reports-active") is True
            and grants.get("get-task-allow") is False, "An iOS App Store distribution profile is required")
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    require(profile["CreationDate"] <= now < profile["ExpirationDate"], "Profile outside validity period")
    require("group.com.kelvin.ac" in grants.get("com.apple.security.application-groups", []),
            "Profile missing Kelvin App Group")
    for key, value in plist(ENTITLEMENTS).items():
        require(permits(grants.get(key), value), f"Profile does not grant {key}")
    return profile


def select_identity(profile, keychain):
    identities = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning", keychain], text=True)
    certs = [hashlib.sha1(c).hexdigest().upper() for c in profile["DeveloperCertificates"]]
    matches = [h for h in certs if re.search(h + r' "Apple Distribution:', identities)]
    require(len(matches) == 1, "Expected one valid matching distribution identity")
    print(matches[0])


if __name__ == "__main__":
    args = argparse.ArgumentParser()
    args.add_argument("--profile")
    args.add_argument("--keychain")
    args.add_argument("--signed-entitlements")
    args = args.parse_args()
    project()
    if args.profile:
        profile = verify_profile(args.profile)
        if args.keychain:
            select_identity(profile, args.keychain)
        if args.signed_entitlements:
            signed = plist(args.signed_entitlements)
            require(signed.get("application-identifier") == APP_ID and
                    signed.get("com.apple.developer.team-identifier") == TEAM and
                    signed.get("get-task-allow", False) is False and
                    signed.get("com.apple.developer.icloud-container-environment") == "Production",
                    "Signed identity or distribution entitlements mismatch")
            require(all(signed.get(k) == v for k, v in plist(ENTITLEMENTS).items()),
                    "Signed app lost a requested entitlement")
            for key, value in signed.items():
                require(permits(profile["Entitlements"].get(key), value), f"Signed entitlement outside profile: {key}")
