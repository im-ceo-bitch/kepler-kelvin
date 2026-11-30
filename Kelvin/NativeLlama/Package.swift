// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "KelvinLlama",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name:"KelvinLlama", targets:["KelvinLlama"])],
    targets: [
        .binaryTarget(name:"llama-cpp", url:"https://github.com/ggml-org/llama.cpp/releases/download/b12774/llama-b12774-xcframework.zip", checksum:"034672ad21972aa0408930fe1d5ec5f78b7e2497a35d1df18f01aa987c54a07e"),
        .target(name:"KelvinLlama",dependencies:["llama-cpp"])
    ]
)
