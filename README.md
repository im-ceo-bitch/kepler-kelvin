# kelvin. — Personal Intelligence

Cumulative iOS engineering preview (Blocks 01–03), not a production release. Xcode project version 0.2.0, build 2; iOS 17 minimum; Bundle ID `com.kelvin.ac` (Team HVT4U96286; `com.kepler.kelvin` is obsolete).

Upload `kelvin-update-003.zip` to the repository root on `main`. The existing unpack workflow accepts the contents and removes the uploaded archive after unpacking. It does not compile the app. Use a separate macOS CI workflow or Xcode for compilation and signing.

This archive includes the entire iOS source tree, portable tests, and technical documentation; it excludes the separate Cloudflare backend and Core source trees, workflow files, signing credentials and secrets. No production server URL or model keys are configured.

The three engineering blocks remain incomplete. See `docs/block-03-acceptance.md` for implemented features, test evidence and outstanding requirements. The archive is intended for integration and build testing, not public distribution.

Portable core checks:

```sh
swiftc Kelvin/Core/Domain.swift Kelvin/Core/Provider.swift Kelvin/Core/MemoryPackage.swift Kelvin/Core/ExecutionDomain.swift KelvinTests/CoreChecks.swift -o /tmp/kelvin-checks
/tmp/kelvin-checks
```

For a simulator build on macOS:

```sh
xcodebuild -project Kelvin.xcodeproj -scheme Kelvin -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
