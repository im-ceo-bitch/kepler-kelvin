// swift-tools-version: 5.9
import PackageDescription
var products: [Product] = [.library(name: "DesktopCore", targets: ["DesktopCore"])]
var targets: [Target] = [.target(name: "DesktopCore"), .testTarget(name: "DesktopCoreTests", dependencies: ["DesktopCore"])]
#if os(macOS)
products.append(.executable(name: "KelvinDesktop", targets: ["KelvinDesktop"]))
targets.append(.executableTarget(name: "KelvinDesktop", dependencies: ["DesktopCore"]))
#endif
let package = Package(name: "KelvinDesktop", platforms: [.macOS(.v14)], products: products, targets: targets)
