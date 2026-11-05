// 调用 xcrun swiftc 做类型检查，依赖宿主机仓库源码；Process 在 iOS SDK 不存在。
#if os(macOS)
import Foundation
import Testing

@Test("器械 cal 不得进入任何热量汇总；汇总不能作为裸 Double 展示")
func statisticsTypesRejectMachineCaloriesAndBareNumbers() throws {
    // 编译独立公共模块，再检查真实调用方代码的类型。
    // 正向对照须先编译成功，避免把环境或编译器失败误当负例通过。
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let sourceRoot = package.appendingPathComponent("Sources/SlashWODCore")
    let files = try #require(FileManager.default.enumerator(at: sourceRoot, includingPropertiesForKeys: nil))
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map(\.path).sorted()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("T04-compile-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func run(_ arguments: [String]) throws -> (Int32, String) {
        let log = directory.appendingPathComponent("compiler.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        // 与 code/scripts/check.sh 相同的受限环境开关；宏子进程也需关闭嵌套沙箱。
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
    let control = try typecheck("let sample = try EstimatedActivitySample(interval: RecordedInterval(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 60)), kilocalories: 10); let result: ActiveEnergySummary = try TrainingStatistics.activeEnergy(samples: [sample], during: sample.interval, pauses: [], coverage: .complete)")
    try #require(control.0 == 0, "Positive control must compile: \(control.1)")
    let invalid: [(String, String)] = [
        ("func invalid(_ cal: MachineCalories, _ interval: RecordedInterval) throws { _ = try TrainingStatistics.activeEnergy(samples: [cal], during: interval, pauses: [], coverage: .complete) }", "cannot convert value"),
        ("func invalid(_ cal: MachineCalories, _ interval: RecordedInterval) throws { _ = try EstimatedActivitySample(interval: interval, kilocalories: cal) }", "cannot convert value"),
        ("func invalid(_ result: ActiveEnergySummary) { let _: Double = result }", "cannot convert value"),
        ("func invalid(_ result: HeartRateSummary) { let _: Double = result }", "cannot convert value"),
        ("func invalid(_ result: MonthlySummary) { let _: Double = result }", "cannot convert value")
    ]
    for (source, diagnostic) in invalid {
        let result = try typecheck(source)
        #expect(result.0 != 0 && result.1.contains(diagnostic), "Expected type error for \(source): \(result.1)")
    }
}
#endif
