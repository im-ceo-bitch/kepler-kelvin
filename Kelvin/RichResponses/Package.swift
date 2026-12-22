// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "KelvinRichResponses", platforms: [.iOS(.v26)], products: [.library(name: "KelvinRichResponses", targets: ["KelvinRichResponses"])], dependencies: [.package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0")], targets: [.target(name: "KelvinRichResponses", dependencies: [.product(name: "Markdown", package: "swift-markdown")], resources: [.process("Resources")]), .testTarget(name: "KelvinRichResponsesTests", dependencies: ["KelvinRichResponses"])])
