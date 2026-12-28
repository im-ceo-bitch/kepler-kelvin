// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KelvinEngine",
    platforms: [.iOS("26.0"), .macOS(.v14)],
    products: [.library(name: "KelvinEngine", targets: ["KelvinEngine"])],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3",
                       providers: [.apt(["libsqlite3-dev"]), .brew(["sqlite3"])]),
        // The engine spans Core and Sources. Avoid walking the app's localized
        // resources and nested packages as part of this Foundation-only target.
        .target(name: "KelvinEngine", dependencies: ["CSQLite"], path: ".",
                exclude: ["App", "EngineRust", "Forma", "KelvinPassKit", "Mac",
                          "NativeComposerKit", "QuickWidgets", "RichResponses", "Shared",
                          "SpyderIdentityKit", "Sources/CSQLite", "Info.plist",
                          "KelvinCloud.entitlements", "PrivacyInfo.xcprivacy", "SpyderIdentityNetwork.json"],
                sources: ["Core/Domain.swift", "Core/Provider.swift", "Core/MemoryPackage.swift",
                          "Core/ExecutionDomain.swift", "Core/KelvinBoundedFile.swift",
                          "Sources/KelvinEngine/Store.swift", "Sources/KelvinEngine/EncryptedMemoryDatabase.swift",
                          "Sources/KelvinEngine/AppleVault.swift", "Sources/KelvinEngine/VaultItem.swift"])
    ]
)
