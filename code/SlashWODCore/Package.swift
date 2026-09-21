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
        .library(name: "SlashWODSyncTestSupport", targets: ["SlashWODSyncTestSupport"]),
        .library(name: "SlashWODWorkout", targets: ["SlashWODWorkout"]),
        .library(name: "SlashWODHealthKit", targets: ["SlashWODHealthKit"])
    ],
    targets: [
        .target(name: "SlashWODCore", resources: [.process("Abilities/Resources")]),
        .target(name: "SlashWODHealthTestSupport", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODWorkout", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODHealthKit", dependencies: ["SlashWODWorkout", "SlashWODCore"]),
        .target(name: "SlashWODWorkoutTestSupport", dependencies: ["SlashWODWorkout", "SlashWODCore"]),
        .testTarget(name: "SlashWODWorkoutTests", dependencies: ["SlashWODConnectivity", "SlashWODUI", "SlashWODWorkout", "SlashWODWorkoutTestSupport", "SlashWODPersistence", "SlashWODPersistenceTestSupport", "SlashWODSyncTestSupport", "SlashWODHealthTestSupport"]),
        .target(name: "SlashWODConnectivity", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODSyncTestSupport", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODSyncTests", dependencies: ["SlashWODCore", "SlashWODSyncTestSupport", "SlashWODPersistenceTestSupport"]),
        .target(name: "SlashWODPersistence", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODPersistenceTestSupport", dependencies: ["SlashWODCore", "SlashWODPersistence"]),
        .target(name: "SlashWODUI", dependencies: ["SlashWODCore", "SlashWODWorkout"]),
        .testTarget(name: "SlashWODCoreTests", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODUITests", dependencies: ["SlashWODConnectivity", "SlashWODUI", "SlashWODWorkoutTestSupport", "SlashWODPersistenceTestSupport"]),
        .testTarget(name: "SlashWODPersistenceTests", dependencies: ["SlashWODPersistence", "SlashWODPersistenceTestSupport", "SlashWODSyncTestSupport", "SlashWODHealthTestSupport"])
    ],
    swiftLanguageModes: [.v6]
)
