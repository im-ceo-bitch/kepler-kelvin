// swift-tools-version: 5.9
import PackageDescription
#if os(Linux)
let cryptoSettings: [LinkerSetting] = [.linkedLibrary("crypto"), .linkedLibrary("dl")]
#else
// Apple uses CryptoKit and CommonCrypto. Argon2 requires separately reviewed vendor sources.
let cryptoSettings: [LinkerSetting] = []
#endif
let package = Package(
    name: "KelvinPassKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "KelvinPassKit", targets: ["KelvinPassKit"])],
    targets: [
        .target(name: "CKelvinCrypto", publicHeadersPath: "include", cSettings: [.headerSearchPath("vendor"), .headerSearchPath("vendor/include")], linkerSettings: cryptoSettings),
        .target(name: "KelvinPassKit", dependencies: ["CKelvinCrypto"], resources: [.process("Resources")]),
        .testTarget(name: "KelvinPassKitTests", dependencies: ["KelvinPassKit"])
    ]
)
