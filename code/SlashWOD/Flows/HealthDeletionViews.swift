import SwiftUI
import SlashWODCore
import SlashWODUI

struct DeletionResultView: View {
    let services: CaptureServices
    let id: SessionID
    @Environment(\.dismiss) private var dismiss
    private var status: HealthDeletionStatus? {
        services.repository.snapshot().contents.deletedTrainings.first { $0.id == id }?.healthDeletion
    }
    var body: some View {
        NavigationStack {
            ReviewPage {
                if let status {
                    ReviewCard {
                        V3SectionTitle("App 记录已删除")
                        Text("该次训练已从月历与汇总移除，独立能力记录仍保留。")
                    }
                    ReviewCard { Text(TrainingDeletionText.healthResult(status)) }
                    if services.health.pendingDeletions.contains(where: { $0.id == id }) {
                        Text("可以现在处理，也可以稍后到设置 → 健康删除待处理继续。")
                        NavigationLink("处理健康删除") { HealthDeletionQueueView(services: services) }
                            .buttonStyle(DesignButtonStyle())
                        Button("稍后处理") { dismiss() }
                    } else { Button("完成") { dismiss() } }
                } else { ReviewNotice("删除状态未能读取，请返回设置核对。"); Button("返回") { dismiss() } }
            }.navigationTitle("本次删除结果")
        }
    }
}

struct HealthDeletionQueueView: View {
    let services: CaptureServices
    @State private var issue: String?
    @State private var retrying: Set<SessionID> = []
    @State private var completed: [SessionID: HealthDeletionStatus] = [:]
    var body: some View {
        ReviewPage {
            Text("App 记录已删除并排除统计；以下健康删除尚未完成。")
            Text("请连接原来的 Watch 后重试").font(.footnote)
            NavigationLink("查看系统设置步骤") { HealthPermissionHelpView() }
            ForEach(services.health.pendingDeletions, id: \.id) { deleted in
                ReviewCard {
                    Text("删除任务 · \(deleted.id.rawValue.uuidString.prefix(8))").font(.caption)
                    Text(TrainingDeletionText.healthResult(deleted.healthDeletion))
                    if case .retryPending(_, let failure) = deleted.healthDeletion { Text(ReviewText.failure(failure)) }
                    Button(retrying.contains(deleted.id) ? "正在核对删除" : "重试健康删除") {
                        retrying.insert(deleted.id)
                        Task {
                            do {
                                try await services.health.retryDeletion(deleted.id); issue = nil
                                if let result = services.repository.snapshot().contents.deletedTrainings.first(where: { $0.id == deleted.id }),
                                   !services.health.pendingDeletions.contains(where: { $0.id == deleted.id }) {
                                    completed[deleted.id] = result.healthDeletion
                                }
                            } catch { issue = "删除结果仍未确认，请稍后重试。" }
                            retrying.remove(deleted.id)
                        }
                    }.buttonStyle(DesignButtonStyle(primary: false)).disabled(retrying.contains(deleted.id))
                }
            }
            ForEach(completed.keys.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }, id: \.self) { id in
                ReviewCard {
                    Text("删除任务 · \(id.rawValue.uuidString.prefix(8))")
                    Text("App 记录已删除")
                    Text(TrainingDeletionText.healthResult(completed[id]!))
                }
            }
            if services.health.pendingDeletions.isEmpty { Text("没有待处理的健康删除") }
            if let issue { ReviewNotice(issue) }
        }.navigationTitle("健康删除待处理")
    }
}
