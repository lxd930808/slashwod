import SlashWODCore
import SlashWODUI
import SwiftUI

struct ShareImportContent {
    let text: String
    let images: [SharedCourseEntry.Image]
    let hasImageRecognition: Bool
}

struct ShareImportView: View {
    let load: @MainActor () async throws -> ShareImportContent
    let cancel: @MainActor () -> Void
    let complete: @MainActor () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var destination = SharedCourseDestination.tomorrow
    @State private var content: ShareImportContent?
    @State private var stages: [WorkoutStage] = []
    @State private var text = ""
    @State private var failure: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ReviewPage {
                if let content {
                    ReviewCard {
                        if content.hasImageRecognition {
                            Label("本机白板识别 · 请核对", systemImage: "text.viewfinder").font(.subheadline.bold())
                        } else if !content.images.isEmpty {
                            ReviewNotice("未识别到白板文字，可以手动填写。")
                        }
                        ForEach(stages) { stage in
                            VStack(alignment: .leading, spacing: 6) {
                                AdaptiveRow {
                                    Text(stage.title).font(.subheadline.bold())
                                    if let timer = stage.timer {
                                        Text(timer.todayLabel).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                                            .background(SlashWODColor.accent.color(for: scheme).opacity(0.12), in: Capsule())
                                    }
                                }
                                Text(stage.text).font(.subheadline).textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        DisclosureGroup(stages.isEmpty ? "填写课表文字" : "修改课表文字") {
                            TextEditor(text: $text).frame(minHeight: 110).accessibilityLabel("课表文字")
                        }
                    }
                    ReviewCard {
                        Text("排入哪一天？").font(.headline)
                        AdaptiveRow(spacing: 10) {
                            ForEach(SharedCourseDestination.allCases, id: \.self) { option in
                                Button(option.title) { destination = option }
                                    .buttonStyle(DesignButtonStyle(primary: destination == option))
                                    .accessibilityAddTraits(destination == option ? .isSelected : [])
                            }
                        }
                    }
                } else if failure == nil {
                    ProgressView("正在读取分享内容")
                }
                if let failure { ReviewNotice(failure) }
            }
            .safeAreaInset(edge: .bottom) {
                if content != nil {
                    Button(destination == .tomorrow ? "保存到明日排期" : "保存为今日待练", action: save)
                        .buttonStyle(DesignButtonStyle())
                        .disabled(saving || !stages.contains(where: { !$0.isWarmup }))
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .background(SlashWODColor.background.color(for: scheme))
                }
            }
            .navigationTitle("导入到 SlashWOD")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) } }
            .tint(SlashWODColor.accent.color(for: scheme))
        }
        .task {
            do {
                let loaded = try await load()
                content = loaded
                text = loaded.text
                stages = CourseStageParser.stages(in: loaded.text, targetDay: try? destination.targetDay())
            } catch { failure = "未能读取分享内容。请重新分享白板图片或纯文字。" }
        }
        .onChange(of: text) { _, value in
            stages = CourseStageParser.stages(in: value, targetDay: try? destination.targetDay())
        }
        .onChange(of: destination) { _, value in
            stages = CourseStageParser.stages(in: text, targetDay: try? value.targetDay())
        }
    }

    private func save() {
        guard !saving, let content else { return }
        saving = true
        do {
            let inbox = try SharedCourseInbox.system()
            guard inbox.canDeliverFromExtension else {
                failure = "共享目录不可用。请打开 SlashWOD 后使用粘贴课表或相册录入。"
                saving = false
                return
            }
            let entry = try SharedCourseEntry(destination: destination, content: .fromStages(stages), images: content.images)
            try inbox.enqueue(entry)
            complete()
        } catch {
            failure = "未能保存到分享收件箱，请重试。"
            saving = false
        }
    }
}
