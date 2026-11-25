// 调用 xcrun swiftc 做核心值类型安全检查；Process 在 iOS SDK 不存在。
#if os(macOS)
import Foundation
import SlashWODRepositoryTestSupport
import Testing

@Test("编译器保证核心度量单位与状态类型安全（裸数值、器械热量混用、缺省成功、可写派生时长不可编译）")
func invalidConstructionsDoNotCompile() throws {
    let sourceRoot = TestRepository.codeURL("SlashWODCore/Sources/SlashWODCore")
    let files = try #require(FileManager.default.enumerator(at: sourceRoot, includingPropertiesForKeys: nil))
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map(\.path).sorted()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("T02-compile-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func run(_ arguments: [String]) throws -> (Int32, String) {
        let log = directory.appendingPathComponent("compiler.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        let environment = ProcessInfo.processInfo.environment
        let constrained = environment["SLASHWOD_CONSTRAINED_BUILD"] == "1" || environment["CODEX_SANDBOX"] == "seatbelt"
        process.arguments = ["swiftc", "-swift-version", "6", "-module-cache-path", directory.appendingPathComponent("cache").path] + (constrained ? ["-disable-sandbox"] : []) + arguments
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        try handle.close()
        return (process.terminationStatus, try String(contentsOf: log, encoding: .utf8))
    }
    let build = try run(["-parse-as-library", "-emit-module", "-module-name", "ContractProbeModel"] + files +
        ["-emit-module-path", directory.appendingPathComponent("ContractProbeModel.swiftmodule").path])
    try #require(build.0 == 0, "Control module must compile: \(build.1)")
    let probe = directory.appendingPathComponent("Probe.swift")
    func typecheck(_ code: String) throws -> (Int32, String) {
        try ("import Foundation\nimport ContractProbeModel\n" + code).write(to: probe, atomically: true, encoding: .utf8)
        return try run(["-typecheck", "-I", directory.path, probe.path])
    }
    let control = try typecheck("let valid = try Weight(value: 155, unit: .lb); let ended = TrainingConclusion.ended(at: Date(), health: .notRequested); let performance = StrengthPerformance.repetitions(weight: valid, count: try RepetitionCount(1))")
    try #require(control.0 == 0, "Positive control must compile: \(control.1)")
    let invalid: [(String, String)] = [
        ("let invalid = TrainingConclusion.ended(at: Date(), health: .notApplicable)", "has no member 'notApplicable'"),
        ("let invalid = StrengthPerformance.repetitions(weight: try Weight(value: 60, unit: .kg), count: 0)", "cannot convert value"),
        ("let invalid = SkillLevel.duration(seconds: 0)", "cannot convert value"),
        ("let invalid: Weight = 155.0", "cannot convert value"),
        ("let invalid: EstimatedActiveEnergy = try MachineCalories(value: 20)", "cannot convert value"),
        ("let invalid = LocalSaveStatus()", "missing argument"),
        ("let invalid = WatchToPhoneSyncStatus()", "missing argument"),
        ("let invalid = HealthWriteStatus()", "missing argument"),
        ("func invalid(_ s: inout TimedSegment) { s.totalDuration = 20 }", "totalDuration")
    ]
    for (source, diagnostic) in invalid {
        let result = try typecheck(source)
        #expect(result.0 != 0 && result.1.contains(diagnostic), "Expected type error for \(source): \(result.1)")
    }
}
#endif
