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
        // Each direct .copy dereferences its symlink. A parent directory containing links would
        // preserve those links and break on Xcode Cloud's source-free test runners.
        .target(name: "SlashWODRepositoryTestSupport", resources: [
            .copy("Resources/Prompts"),
            .copy("Resources/T10"),
            .copy("Resources/ai-parse-025"),
            .copy("Resources/ai-movements-027"),
            .copy("Resources/strength-log-057"),
            .copy("Resources/jev-053"),
            .copy("Resources/model-energy-035"),
            .copy("Resources/ai-ability-034"),
            .copy("Resources/ability-partial-058"),
            .copy("Resources/ai-advice-029"),
            .copy("Resources/advice-043"),
            .copy("Resources/threshold-cases.json"),
            .copy("Resources/内置动作库.md"),
            .copy("Resources/SlashWODCore"),
            .copy("Resources/SlashWODUI"),
            .copy("Resources/SlashWODWorkout"),
            .copy("Resources/Capture"),
            .copy("Resources/Flows"),
            .copy("Resources/Settings"),
            .copy("Resources/SlashWODApp.swift"),
            .copy("Resources/Watch-SlashWODWatchApp.swift"),
            .copy("Resources/Watch-WatchWorkoutRuntime.swift"),
            .copy("Resources/Watch-WorkoutIntents.swift")
        ]),
        .target(name: "SlashWODCore", resources: [.process("Abilities/Resources")]),
        .target(name: "SlashWODHealthTestSupport", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODWorkout", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODHealthKit", dependencies: ["SlashWODWorkout", "SlashWODCore"]),
        .target(name: "SlashWODWorkoutTestSupport", dependencies: ["SlashWODWorkout", "SlashWODCore"]),
        .testTarget(name: "SlashWODWorkoutTests", dependencies: ["SlashWODRepositoryTestSupport", "SlashWODConnectivity", "SlashWODUI", "SlashWODWorkout", "SlashWODWorkoutTestSupport", "SlashWODPersistence", "SlashWODPersistenceTestSupport", "SlashWODSyncTestSupport", "SlashWODHealthTestSupport"]),
        .target(name: "SlashWODConnectivity", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODSyncTestSupport", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODSyncTests", dependencies: ["SlashWODCore", "SlashWODSyncTestSupport", "SlashWODPersistenceTestSupport"]),
        .target(name: "SlashWODPersistence", dependencies: ["SlashWODCore"]),
        .target(name: "SlashWODPersistenceTestSupport", dependencies: ["SlashWODCore", "SlashWODPersistence"]),
        .target(name: "SlashWODUI", dependencies: ["SlashWODCore", "SlashWODWorkout"]),
        .testTarget(name: "SlashWODCoreTests", dependencies: ["SlashWODRepositoryTestSupport", "SlashWODCore"]),
        .testTarget(name: "SlashWODUITests", dependencies: ["SlashWODRepositoryTestSupport", "SlashWODConnectivity", "SlashWODUI", "SlashWODWorkoutTestSupport", "SlashWODPersistenceTestSupport"]),
        .testTarget(name: "SlashWODPersistenceTests", dependencies: ["SlashWODPersistence", "SlashWODPersistenceTestSupport", "SlashWODSyncTestSupport", "SlashWODHealthTestSupport"])
    ],
    swiftLanguageModes: [.v6]
)
