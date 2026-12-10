// swift-tools-version: 5.9
import PackageDescription
import Foundation
#if os(macOS)
let dependencies: [Package.Dependency] = [.package(url: "https://github.com/devdasx/bip39-mnemonic-kit.git", exact: "2.0.1")]
let coreDependencies: [Target.Dependency] = [.product(name: "BIP39MnemonicKit", package: "bip39-mnemonic-kit")]
#else
// Portable wire tests only; Apple cryptography and Keychain require Apple SDKs.
let dependencies: [Package.Dependency] = []
let coreDependencies: [Target.Dependency] = []
#endif
let binaryPath = "LightNode/SpyderIdentityLightFFI.xcframework"
let hasBinary = FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(binaryPath).path)
if ProcessInfo.processInfo.environment["SPYDER_REQUIRE_LIGHT_NODE"] == "1" && !hasBinary {
    fatalError("Missing Light Node XCFramework; run Scripts/build-light-node.sh first")
}
let binaryDependencies: [Target.Dependency] = hasBinary ? [.target(name: "SpyderIdentityLightFFI")] : []
let binaryTargets: [Target] = hasBinary ? [.binaryTarget(name: "SpyderIdentityLightFFI", path: binaryPath)] : []
let package = Package(name: "SpyderIdentityKit", platforms: [.iOS(.v17), .macOS(.v14)], products: [.library(name: "SpyderIdentityKit", targets: ["SpyderIdentityKit"])], dependencies: dependencies, targets: [.target(name: "SpyderIdentityKit", dependencies: coreDependencies + binaryDependencies), .testTarget(name: "SpyderIdentityKitTests", dependencies: ["SpyderIdentityKit"] + binaryDependencies)] + binaryTargets)
