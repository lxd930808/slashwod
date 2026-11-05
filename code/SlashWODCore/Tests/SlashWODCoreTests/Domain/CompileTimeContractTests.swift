// 调用 xcrun swiftc 做类型检查，依赖宿主机仓库源码；Process 在 iOS SDK 不存在。
#if os(macOS)
import Foundation
import Testing

@Test("编译器拒绝第四类、裸重量、热量混用、缺省成功、可写时长和文本依据")
func invalidConstructionsDoNotCompile() throws {
    // 编译独立公共模块，再检查真实调用方代码的类型。
    // 正向对照须先编译成功，避免把环境或编译器失败误当负例通过。
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let sourceRoot = package.appendingPathComponent("Sources/SlashWODCore")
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
    let control = try typecheck("let valid = try Weight(value: 155, unit: .lb); let ended = TrainingConclusion.ended(at: Date(), health: .notRequested); let performance = StrengthPerformance.repetitions(weight: valid, count: try RepetitionCount(1))")
    try #require(control.0 == 0, "Positive control must compile: \(control.1)")
    let invalid: [(String, String)] = [
        // T09：公共模块的真实编译失败证据，无任意 payload／健康数据／历史上传口。
        ("func invalid(_ r: inout AdviceRequest) { r.body = [:] }", "let"),
        ("func invalid(_ r: inout AdviceRequest) { r.abilities = [] }", "let"),
        ("func invalid(_ r: AdviceRequest) { _ = r.heartRate }", "has no member 'heartRate'"),
        ("func invalid(_ r: AdviceRequest) { _ = r.activeEnergy }", "has no member 'activeEnergy'"),
        ("func invalid(_ r: AdviceRequest) { _ = r.history }", "has no member 'history'"),
        ("func invalid(_ r: WorkoutParseRequest) { _ = r.images }", "has no member 'images'"),
        ("func invalid(_ r: AIAdviceInput) throws { _ = try JSONEncoder().encode(r) }", "Encodable"),
        ("@MainActor func invalid(_ g: any AIGateway, _ r: AdviceRequest) { g.recommend(r) { _ in } }", "cannot convert value"),
        ("@MainActor func invalid(_ g: any AIGateway, _ data: Data) { g.send(data) }", "has no member 'send'"),
        ("let invalid = WorkoutParseRequest(sources: [])", "missing arguments"),
        ("let invalid = AdviceRequest()", "missing arguments"),
        ("let invalid = AIRequestID()", "inaccessible"),
        ("let invalid: any AIBackend", "cannot find type 'AIBackend'"),
        ("let invalid = TrainingConclusion.ended(at: Date(), health: .notApplicable)", "has no member 'notApplicable'"),
        ("let invalid = StrengthPerformance.repetitions(weight: try Weight(value: 60, unit: .kg), count: 0)", "cannot convert value"),
        ("let invalid = SkillLevel.duration(seconds: 0)", "cannot convert value"),
        ("let invalid = TrainingPart.warmup", "has no member 'warmup'"),
        ("let invalid: Weight = 155.0", "cannot convert value"),
        ("let invalid: EstimatedActiveEnergy = try MachineCalories(value: 20)", "cannot convert value"),
        ("let invalid = LocalSaveStatus()", "missing argument"),
        ("let invalid = WatchToPhoneSyncStatus()", "missing argument"),
        ("let invalid = HealthWriteStatus()", "missing argument"),
        ("func invalid(_ s: inout TimedSegment) { s.totalDuration = 20 }", "totalDuration"),
        ("func invalid(_ e: inout EstimatedActiveEnergy) { e.isEstimated = false }", "get-only property"),
        ("let invalid: SkillMastery = false", "cannot convert value"),
        ("let invalid = try RecommendationBasis(usedMaterials: [\"因为你很强\"])", "UsedMaterial")
    ]
    for (source, diagnostic) in invalid {
        let result = try typecheck(source)
        #expect(result.0 != 0 && result.1.contains(diagnostic), "Expected type error for \(source): \(result.1)")
    }
}
#endif
