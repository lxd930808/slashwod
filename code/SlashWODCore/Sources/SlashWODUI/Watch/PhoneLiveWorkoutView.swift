import SwiftUI
import SlashWODCore
import SlashWODWorkout

/// Live / LivePaused / EndConfirm；阶段只读，所有手机控制由有限的 controls 列表生成。
public struct PhoneLiveWorkoutView: View {
    @ObservedObject private var model: PhoneLiveWorkout
    public init(model: PhoneLiveWorkout) { self.model = model }
    public var body: some View {
        ReviewPage {
            if let state = model.state {
                Text(state.phase == .finished ? "训练已结束" : state.timing == .paused ? "已暂停 · 不计入时长" : "训练中")
                    .font(.headline)
                if let part = state.currentPart { Text(WatchWorkoutPresentation.title(part)).font(.largeTitle.bold()) }
                Text(WatchWorkoutPresentation.duration((try? state.recordedDuration()) ?? 0)).font(.largeTitle.bold())
                if model.disconnected { ReviewNotice("手机暂时联系不上 Watch。阶段与计时停留在最近核实状态，请在手表操作暂停、继续或结束。恢复连接后不会自动执行失败操作。") }
                ReviewCard {
                    Text("心率").font(.headline)
                    Text(model.heartRateNotice)
                    if let sample = model.heartRate {
                        Text("最近读数 \(sample.beatsPerMinute, format: .number.precision(.fractionLength(0))) bpm")
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("采样于 \(sample.timestamp.formatted(date: .omitted, time: .standard)) · 距今 \(max(0, Int(context.date.timeIntervalSince(sample.timestamp)))) 秒")
                                .font(.caption)
                        }
                    }
                    EstimatedTitleLabel("活动热量")
                    if let energy = model.energy, let value = energy.kilocalories {
                        Text("\(ReviewText.decimal(value)) kcal")
                        if let message = ReviewText.energyCompleteness(energy.completeness) { Text(message).font(.caption) }
                    } else { NoDataLabel() }
                }
                if let snapshot = state.snapshot {
                    ForEach(state.availableParts, id: \.self) { part in
                        ReviewCard {
                            Text(WatchWorkoutPresentation.title(part)).font(.headline)
                            Text(snapshot.content[part].text)
                            ForEach(Array(snapshot.recommendations.items.filter { $0.part == part }.enumerated()), id: \.offset) { _, item in
                                Text("开练时建议：\(item.text)")
                            }
                        }
                    }
                    if snapshot.recommendations.freshness == .outdated { Text("建议依据未更新") }
                    if snapshot.recommendations.items.isEmpty { Text("开练时暂无个人建议，按原课表训练。") }
                    Text("建议仅供参考，保持开练时状态。阶段切换请在 Watch 操作。").font(.caption)
                }
                ForEach(model.controls, id: \.self) { control in
                    Button(title(control)) { model.perform(control) }
                        .accessibilityIdentifier("PhoneLive.\(control.rawValue)")
                }
                if let notice = model.notice { ReviewNotice(notice) }
                if model.connection == .awaitingAlignment { Button("重新核对连接") { model.retryAlignment() } }
            } else { Text("等待 Watch 镜像训练状态"); Button("重新核对连接") { model.retryAlignment() } }
        }
        .navigationTitle("训练中")
        .accessibilityIdentifier(model.state?.timing == .paused ? "LivePaused" : "Live")
        .preferredColorScheme(.dark)
        .confirmationDialog("确认结束这次训练？", isPresented: Binding(get: { model.endConfirmation }, set: { if !$0 { model.cancelEnd() } }), titleVisibility: .visible) {
            Button("确认结束", role: .destructive) { model.confirmEnd() }
            Button("取消", role: .cancel) { model.cancelEnd() }
        } message: {
            Text(model.state?.timing == .paused ? "保持暂停；确认后才结束，取消后仍暂停。" : "计时仍在继续，点击确认结束才结束。")
        }
    }
    private func title(_ control: PhoneLiveWorkout.Control) -> String {
        switch control { case .pause: "暂停训练"; case .resume: "继续训练"; case .requestEnd: "结束训练" }
    }
}
