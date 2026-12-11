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
        .library(name: "VaultCache", targets: ["VaultCache"]),
        .library(name: "VaultSFTP", targets: ["VaultSFTP"]),
        .library(name: "VaultLocal", targets: ["VaultLocal"]),
        .library(name: "VaultTransfers", targets: ["VaultTransfers"]),
        .library(name: "VaultAgent", targets: ["VaultAgent"]),
        .library(name: "VaultSyntax", targets: ["VaultSyntax"]),
        .library(name: "VaultAudit", targets: ["VaultAudit"]),
    ],
    dependencies: [
        // Pinned exactly: SSH is security-critical, upgrades are deliberate.
        .package(url: "https://github.com/orlandos-nl/Citadel.git", exact: "0.12.1"),
        // Citadel 0.12.1 points at a third-party fork of swift-nio-ssh; we pin the
        // maintainer's (Joannis) fork that Citadel's own Package.resolved uses.
        .package(url: "https://github.com/Joannis/swift-nio-ssh.git", "0.3.4"..<"0.4.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
    ],
    targets: [
        .target(name: "VaultModels"),
        .target(name: "VaultStore", dependencies: ["VaultModels"]),
        .target(name: "VaultSecurity", dependencies: ["VaultModels"]),
        .target(name: "VaultImport", dependencies: ["VaultModels", "VaultSecurity"]),
        .target(name: "VaultCache", dependencies: ["VaultModels"]),
        .target(name: "VaultLocal", dependencies: ["VaultModels"]),
        .target(name: "VaultTransfers", dependencies: ["VaultModels"]),
        .target(name: "VaultAgent", dependencies: ["VaultModels", "VaultSecurity"]),
        .target(name: "VaultSyntax"),
        .target(name: "VaultAudit"),
        .target(
            name: "VaultSFTP",
            dependencies: [
                "VaultModels", "VaultSecurity",
                .product(name: "Citadel", package: "Citadel"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]),

        .testTarget(name: "VaultModelsTests", dependencies: ["VaultModels"]),
        .testTarget(name: "VaultSecurityTests", dependencies: ["VaultSecurity"]),
        .testTarget(name: "VaultImportTests", dependencies: ["VaultImport"]),
        .testTarget(name: "VaultStoreTests", dependencies: ["VaultStore"]),
        .testTarget(name: "VaultCacheTests", dependencies: ["VaultCache"]),
        .testTarget(name: "VaultSFTPTests", dependencies: ["VaultSFTP", "VaultTransfers", "VaultLocal"]),
        .testTarget(name: "VaultLocalTests", dependencies: ["VaultLocal"]),
        .testTarget(name: "VaultTransfersTests", dependencies: ["VaultTransfers", "VaultLocal"]),
        .testTarget(name: "VaultAgentTests", dependencies: ["VaultAgent", "VaultSecurity", "VaultModels"]),
        .testTarget(name: "VaultSyntaxTests", dependencies: ["VaultSyntax"]),
        .testTarget(name: "VaultAuditTests", dependencies: ["VaultAudit"]),
    ],
    swiftLanguageModes: [.v6]
)
