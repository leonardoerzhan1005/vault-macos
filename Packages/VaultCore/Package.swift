// swift-tools-version: 6.0
import PackageDescription

// VaultCore: everything that is not UI. Shared later with the File Provider extension.
let package = Package(
    name: "VaultCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "VaultModels", targets: ["VaultModels"]),
        .library(name: "VaultStore", targets: ["VaultStore"]),
        .library(name: "VaultSecurity", targets: ["VaultSecurity"]),
        .library(name: "VaultImport", targets: ["VaultImport"]),
    ],
    targets: [
        .target(name: "VaultModels"),
        .target(name: "VaultStore", dependencies: ["VaultModels"]),
        .target(name: "VaultSecurity", dependencies: ["VaultModels"]),
        .target(name: "VaultImport", dependencies: ["VaultModels", "VaultSecurity"]),

        .testTarget(name: "VaultModelsTests", dependencies: ["VaultModels"]),
        .testTarget(name: "VaultSecurityTests", dependencies: ["VaultSecurity"]),
        .testTarget(name: "VaultImportTests", dependencies: ["VaultImport"]),
        .testTarget(name: "VaultStoreTests", dependencies: ["VaultStore"]),
    ],
    swiftLanguageModes: [.v6]
)
