// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "KelvinEngine", platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10), .tvOS(.v17)], products: [.library(name: "KelvinEngine", targets: ["KelvinEngine"])], targets: [.target(name: "KelvinEngine"), .testTarget(name: "KelvinEngineTests", dependencies: ["KelvinEngine"])])
