// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "KelvinUnderstanding", platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10), .tvOS(.v17)], products: [.library(name: "KelvinUnderstanding", targets: ["KelvinUnderstanding"])], targets: [.target(name: "KelvinUnderstanding"), .testTarget(name: "KelvinUnderstandingTests", dependencies: ["KelvinUnderstanding"])])
