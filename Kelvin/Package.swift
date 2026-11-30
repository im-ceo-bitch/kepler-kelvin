// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "KelvinEngine", platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10), .tvOS(.v17)], products: [.library(name: "KelvinEngine", targets: ["KelvinEngine"])], targets: [.systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"]), .brew(["sqlite3"])]), .target(name: "KelvinEngine", dependencies: ["CSQLite"]), .testTarget(name: "KelvinEngineTests", dependencies: ["KelvinEngine"])])
