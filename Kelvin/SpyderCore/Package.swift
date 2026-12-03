// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "SpyderCore", platforms: [.iOS(.v17), .macOS(.v14)], products: [.library(name: "SpyderCore", targets: ["SpyderCore"])], dependencies: [.package(url: "https://github.com/devdasx/bip39-mnemonic-kit.git", exact: "2.0.1")], targets: [.target(name: "SpyderCore", dependencies: [.product(name: "BIP39MnemonicKit", package: "bip39-mnemonic-kit")]), .testTarget(name: "SpyderCoreTests", dependencies: ["SpyderCore"])])
