// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SlashWODCore",
    platforms: [.iOS(.v26), .watchOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "SlashWODCore", targets: ["SlashWODCore"]),
        .library(name: "SlashWODUI", targets: ["SlashWODUI"]),
        .library(name: "SlashWODPersistence", targets: ["SlashWODPersistence"]),
        .library(name: "SlashWODPersistenceTestSupport", targets: ["SlashWODPersistenceTestSupport"]),
        .library(name: "SlashWODConnectivity", targets: ["SlashWODConnectivity"]),
        .library(name: "SlashWODSyncTestSupport", targets: ["SlashWODSyncTestSupport"])
    ],
    targets: [
        .target(name: "SlashWODCore"),
        .target(name: "SlashWODConnectivity", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODSyncTestSupport", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODSyncTests", dependencies: ["SlashWODCore", "SlashWODSyncTestSupport", "SlashWODPersistenceTestSupport"]),
        .target(name: "SlashWODPersistence", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODPersistenceTestSupport", dependencies: ["SlashWODCore", "SlashWODPersistence"]),
        .target(name: "SlashWODUI", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODCoreTests", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODUITests", dependencies: ["SlashWODUI"]),
        .testTarget(name: "SlashWODPersistenceTests", dependencies: ["SlashWODPersistence", "SlashWODPersistenceTestSupport"])
    ],
    swiftLanguageModes: [.v6]
)
