// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "NativeComposerKit", platforms: [.iOS(.v17)], products: [.library(name: "NativeComposerKit", targets: ["NativeComposerKit"])], targets: [.target(name: "NativeComposerKit"), .testTarget(name: "NativeComposerKitTests", dependencies: ["NativeComposerKit"])])
