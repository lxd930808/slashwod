import AppIntents

enum SlashWODWorkoutStyle: String, AppEnum {
    case prepared
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "训练" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] { [.prepared: "已同步训练"] }
}

struct StartSlashWODWorkoutIntent: StartWorkoutIntent {
    static var title: LocalizedStringResource { "开始 SlashWOD 训练" }
    @Parameter(title: "训练") var workoutStyle: SlashWODWorkoutStyle
    static var suggestedWorkouts: [Self] { [Self(style: .prepared)] }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "已同步训练") }
    @MainActor func perform() async throws -> some IntentResult {
        try await WatchWorkoutRuntime.shared.start()
        return .result(actionButtonIntent: NextTrainingPartIntent())
    }
}

struct NextTrainingPartIntent: AppIntent {
    static var title: LocalizedStringResource { "切换到下一训练阶段" }
    @MainActor func perform() async throws -> some IntentResult {
        try await WatchWorkoutRuntime.shared.switchPart()
        return .result(actionButtonIntent: NextTrainingPartIntent())
    }
}
