import Foundation

/// Read-only repository inputs for tests. Only this test-support target bundles them;
/// neither App target depends on it. Relative symlinks keep the repository as the single source.
public enum TestRepository {
    private static let locations: [(path: String, resource: String)] = [
        ("code/Prompts", "Prompts"),
        ("code/Fixtures/T10", "T10"),
        ("code/Fixtures/Evaluations/ai-parse-025", "ai-parse-025"),
        ("code/Fixtures/Evaluations/ai-movements-027", "ai-movements-027"),
        ("code/Fixtures/Evaluations/strength-log-057", "strength-log-057"),
        ("code/Fixtures/Evaluations/jev-053", "jev-053"),
        ("code/Fixtures/Evaluations/model-energy-035", "model-energy-035"),
        ("code/Fixtures/Evaluations/ai-ability-034", "ai-ability-034"),
        ("code/Fixtures/Evaluations/ability-partial-058", "ability-partial-058"),
        ("code/Fixtures/Evaluations/ai-advice-029", "ai-advice-029"),
        ("code/Fixtures/Evaluations/advice-043", "advice-043"),
        ("code/Fixtures/Readiness/threshold-cases.json", "threshold-cases.json"),
        ("需求文档/内置动作库.md", "内置动作库.md"),
        ("code/SlashWODCore/Sources/SlashWODCore", "SlashWODCore"),
        ("code/SlashWODCore/Sources/SlashWODUI", "SlashWODUI"),
        ("code/SlashWODCore/Sources/SlashWODWorkout", "SlashWODWorkout"),
        ("code/SlashWOD/Capture", "Capture"),
        ("code/SlashWOD/Flows", "Flows"),
        ("code/SlashWOD/Settings", "Settings"),
        ("code/SlashWOD/SlashWODApp.swift", "SlashWODApp.swift"),
        ("code/SlashWODWatch/SlashWODWatchApp.swift", "Watch-SlashWODWatchApp.swift"),
        ("code/SlashWODWatch/WatchWorkoutRuntime.swift", "Watch-WatchWorkoutRuntime.swift"),
        ("code/SlashWODWatch/WorkoutIntents.swift", "Watch-WorkoutIntents.swift"),
    ]

    private static let sourceRoot: URL = {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return root
    }()

    /// Prefer the built snapshot so test-without-building needs no checkout or working directory.
    /// Unbundled files fall back to the checkout; missing required inputs still fail when read.
    public static func url(_ path: String) -> URL {
        for location in locations {
            guard path == location.path || path.hasPrefix(location.path + "/") else { continue }
            let suffix = String(path.dropFirst(location.path.count))
            let candidate = Bundle.module.resourceURL!
                .appendingPathComponent(location.resource + suffix)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return sourceRoot.appendingPathComponent(path)
    }

    public static func codeURL(_ path: String) -> URL {
        url("code/" + path)
    }
}
