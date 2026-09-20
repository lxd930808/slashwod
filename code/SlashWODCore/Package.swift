// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SlashWODCore",
    platforms: [.iOS(.v26), .watchOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "SlashWODCore", targets: ["SlashWODCore"]),
        .library(name: "SlashWODUI", targets: ["SlashWODUI"]),
        .library(name: "SlashWODPersistence", targets: ["SlashWODPersistence"]),
        .library(name: "SlashWODPersistenceTestSupport", targets: ["SlashWODPersistenceTestSupport"])
    ],
    targets: [
        .target(name: "SlashWODCore"),
        .target(name: "SlashWODPersistence", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODPersistenceTestSupport", dependencies: ["SlashWODCore", "SlashWODPersistence"]),
        .target(name: "SlashWODUI", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODCoreTests", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODUITests", dependencies: ["SlashWODUI"]),
        .testTarget(name: "SlashWODPersistenceTests", dependencies: ["SlashWODPersistence", "SlashWODPersistenceTestSupport"])
    ],
    swiftLanguageModes: [.v6]
)
