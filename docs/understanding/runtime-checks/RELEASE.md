# Kelvin iOS launch regression: DYLD / llama.framework

Input: TestFlight build 2525.9.47, crash at launch on iPhone14,4, DYLD code 1, required `@rpath/llama.framework/llama`, loader attempted `/usr/lib/swift` but not `Kelvin.app/Frameworks`.

Base: uploaded `kepler-kelvin-main 6.zip` plus `kelvin-update-20261130-block01.zip` and `kelvin-update-20261130-block01-cloudkit-fix.zip`, applied in that order. Not independently fetched from GitHub. Only project settings, runtime packaging guard, and its documentation/tests are changed. The existing local model, package checksum, entitlements, signing identities, application sources, and workflows are unchanged.

Confirmed source defect: app Debug/Release have no LD_RUNPATH_SEARCH_PATHS. The earlier archive log shows SPM processing the iOS slice into BUILT_PRODUCTS_DIR/llama.framework. The crashing IPA itself is unavailable, so whether the framework was physically missing or only unreachable is unknown. Fix addresses both.

Changes:
- Both app configurations use inherited runpaths plus @executable_path/Frameworks.
- After linking, the app-target build phase verifies the link dependency and LC_RPATH, uses the SPM-selected framework, embeds it if absent, verifies the install name and architecture, strips development-only Headers/Modules, and signs nested code with the existing resolved identity (no app entitlements passed to framework). It fails on missing runtime or signing failure rather than releasing a known broken bundle. No downloads, credentials or network access in the phase. User script sandbox disabled for the app target to allow this conditional bundle write and signing; the script is versioned and limited to the known framework path.
- Portable tests use stand-ins for Apple tooling, not actual Apple signing or dyld.

## Native acceptance (not performed in Linux)

Archive once using the existing TestFlight workflow. For a separate final archive gate, insert this command after `python3 ci/verify-orientations.py "$app/Info.plist"` in **both existing** TestFlight workflows, before upload:

```bash
/bin/bash Kelvin/Build/ensure-llama-framework.sh --verify-app "$app"
```

The existing ZIP unpacker explicitly disallows `.github/` and `ci/`, so workflow changes are not included. The app build phase itself is included and runs before signing. The final archive verifier is independent and checks the exact signed `.app` when invoked.

Confirm that the build log contains `Kelvin embedded llama runtime verified`, that the signed archive passes the independent verifier, and that a fresh TestFlight build opens on the real iPhone, including an update over the existing build without deleting local data. Do not declare the runtime stable until device launch is confirmed. No native Xcode/archive/export/device test was run in this environment.
