// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SlashWODCore",
    platforms: [.iOS(.v26), .watchOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "SlashWODCore", targets: ["SlashWODCore"]),
        .library(name: "SlashWODUI", targets: ["SlashWODUI"])
    ],
    targets: [
        .target(name: "SlashWODCore"),
        .target(name: "SlashWODUI", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODCoreTests", dependencies: ["SlashWODCore"]),
        .testTarget(name: "SlashWODUITests", dependencies: ["SlashWODUI"])
    ],
    swiftLanguageModes: [.v6]
)
