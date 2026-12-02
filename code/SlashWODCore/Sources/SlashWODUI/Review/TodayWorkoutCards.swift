import Foundation
import SlashWODCore
import SwiftUI

public struct TodayWorkoutCards: View {
    public let content: TrainingContent
    public let recommendations: RecommendationSet?
    public let track: ScalingAssistant.ReadinessTrack
    public var onPlate: ((WorkoutStage) -> Void)?

    @Environment(\.colorScheme) private var scheme
    @State private var warmupExpanded = false
    @State private var cooldownExpanded = false

    public init(content: TrainingContent, recommendations: RecommendationSet?, track: ScalingAssistant.ReadinessTrack,
                onPlate: ((WorkoutStage) -> Void)? = nil) {
        self.content = content
        self.recommendations = recommendations
        self.track = track
        self.onPlate = onPlate
    }

    public var body: some View {
        let stages = content.effectiveStages
        let reference = stages.filter(\.isWarmup)
        let top = reference.filter { $0.resolvedKind != .cooldown }
        let bottom = reference.filter { $0.resolvedKind == .cooldown }
        let formal = stages.filter { !$0.isWarmup }
        referenceCard(top, expanded: $warmupExpanded)
        if let introduction = recommendations?.introduction { ReviewNotice(introduction) }
        if recommendations?.freshness == .outdated { ReviewNotice("建议依据已变化，请核对当前能力资料。") }
        if track == .adjusted && recommendations == nil {
            ReviewNotice(ScalingAssistant.adjustmentDescription)
        }
        ForEach(Array(formal.enumerated()), id: \.element.id) { index, stage in
            stageCard(stage, index: index, showsAdvice: stage.partRole != nil &&
                formal.first(where: { $0.partRole == stage.partRole })?.id == stage.id)
        }
        referenceCard(bottom, expanded: $cooldownExpanded)
    }

    @ViewBuilder private func referenceCard(_ stages: [WorkoutStage], expanded: Binding<Bool>) -> some View {
        if !stages.isEmpty {
            ReviewCard {
                Button {
                    expanded.wrappedValue.toggle()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("仅作参考 · 不计入时长").font(.caption.bold()).foregroundStyle(.secondary)
                            Text(stages.map(\.title).joined(separator: " · ")).font(.subheadline.bold())
                        }
                        Spacer()
                        Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(expanded.wrappedValue ? "已展开" : "已折叠")
                if expanded.wrappedValue {
                    ForEach(stages) { stage in
                        Text(stage.text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func stageCard(_ stage: WorkoutStage, index: Int, showsAdvice: Bool) -> some View {
        ReviewCard {
            AdaptiveRow {
                Text(stage.title.hasPrefix("Part ") ? stage.title : "Part \(Self.partLetter(index)) · \(stage.title)")
                    .font(.caption.bold())
                    .padding(7)
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    .background(SlashWODColor.accent.color(for: scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityAddTraits(.isHeader)
                Text((stage.timer ?? StageTimerSpec.infer(from: stage.text) ?? .free).todayLabel)
                    .font(.caption.bold()).monospacedDigit()
                    .padding(7)
                    .background(SlashWODColor.background.color(for: scheme), in: Capsule())
            }
            Text(stage.text).font(.subheadline.weight(.semibold)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if stage.partRole == .strengthAndSkill, let onPlate {
                if track == .adjusted, recommendations == nil,
                   let target = PlateCalculator.prescribedTargetKg(in: stage.text),
                   let load = ScalingAssistant.targetLoad(standardKg: target, track: .adjusted),
                   load.totalKg <= target {
                    ReviewNotice("今日配重约 \(load.totalKg) kg（20 kg 杆）")
                }
                Button { onPlate(stage) } label: {
                    Label("配片速查", systemImage: "chevron.right").font(.subheadline.bold())
                        .frame(minHeight: 44)
                }
                .tint(SlashWODColor.accent.color(for: scheme))
            }
            if showsAdvice, let part = stage.partRole {
                let items = recommendations?.items.filter { $0.part == part } ?? []
                if let text = recommendations?.partTexts?[part] { ReviewNotice(text) }
                else {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in ReviewNotice(item.text) }
                }
            }
        }
    }

    private static func partLetter(_ index: Int) -> String {
        index < 26 ? String(UnicodeScalar(65 + index)!) : String(index + 1)
    }
}

public extension StageTimerSpec {
    var todayLabel: String {
        switch self {
        case .free: return "自由计时"
        case .amrap(let minutes): return "\(minutes)′ AMRAP"
        case .forTime(let cap): return cap.map { "For Time · Cap \($0)′" } ?? "For Time"
        case .emom(let seconds, let rounds):
            let interval = seconds == 60 ? "EMOM" : seconds % 60 == 0 ? "E\(seconds / 60)MOM" : "每 \(seconds) 秒"
            return "\(interval) × \(rounds)"
        case .tabata(let work, let rest, let rounds): return "Tabata · \(work)/\(rest) 秒 × \(rounds)"
        case .restCountdown(let seconds): return "休息 · \(seconds) 秒"
        }
    }
}

public struct TodayReadinessCard: View {
    let result: ReadinessResult?
    let track: ScalingAssistant.ReadinessTrack?
    let onTrack: (ScalingAssistant.ReadinessTrack) -> Void
    let onDetails: () -> Void
    @Environment(\.colorScheme) private var scheme

    public init(result: ReadinessResult?, track: ScalingAssistant.ReadinessTrack? = nil,
                onTrack: @escaping (ScalingAssistant.ReadinessTrack) -> Void = { _ in },
                onDetails: @escaping () -> Void) {
        self.result = result
        self.track = track
        self.onTrack = onTrack
        self.onDetails = onDetails
    }

    public var body: some View {
        let offersAdjustment = ScalingAssistant.offersAdjustment(for: result)
        let signalColor: SlashWODColor = offersAdjustment ? .attention :
            (result?.availability == .complete || result?.availability == .partial ? .confirmed : .textSecondary)
        ReviewCard {
            Button(action: onDetails) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(offersAdjustment ? "准备状态：建议降强度" : "准备状态：\(result?.level.title ?? "暂无数据")",
                              systemImage: "circle.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(signalColor.color(for: scheme))
                        let summary = signalSummary
                        if !summary.isEmpty { Text(summary).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("查看准备状态详情")
            if offersAdjustment, let track {
                AdaptiveRow(spacing: 4) {
                    trackButton("按今日状态调降 (−10%)", .adjusted, selection: track)
                    trackButton("标准能力档 (1RM)", .standard, selection: track)
                }
                .padding(4)
                .background(SlashWODColor.background.color(for: scheme), in: RoundedRectangle(cornerRadius: 13))
            }
        }
    }

    private var signalSummary: String {
        guard let result else { return "" }
        let sleep = result.lastNightSleepHours.map {
            "昨晚睡眠 \($0.formatted(.number.precision(.fractionLength(0...1)))) 小时"
        }
        let hrv = result.hrv.deviation.map {
            "HRV \($0.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always())))"
        }
        let signals = [sleep, hrv].compactMap { $0 }
        return signals.isEmpty ? result.basis : signals.joined(separator: " · ")
    }

    private func trackButton(_ label: String, _ value: ScalingAssistant.ReadinessTrack,
                             selection: ScalingAssistant.ReadinessTrack) -> some View {
        Button { onTrack(value) } label: {
            Text(label).font(.caption.bold()).multilineTextAlignment(.center)
                .padding(.horizontal, 7).frame(maxWidth: .infinity, minHeight: 44)
                .background(selection == value ? SlashWODColor.card.color(for: scheme) : .clear,
                            in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == value ? [.isSelected] : [])
    }
}

public struct TodayEmptyActions: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    let onRecord: () -> Void
    let onBox: () -> Void
    let onLibrary: () -> Void
    let onFree: () -> Void

    public init(onRecord: @escaping () -> Void, onBox: @escaping () -> Void,
                onLibrary: @escaping () -> Void, onFree: @escaping () -> Void) {
        self.onRecord = onRecord
        self.onBox = onBox
        self.onLibrary = onLibrary
        self.onFree = onFree
    }

    public var body: some View {
        ReviewCard {
            Text("今天怎么练？").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 9) {
                tile("录入课表", "手动分段、图片或粘贴解析", icon: "square.and.pencil", action: onRecord)
                tile("使用馆里的计划", "主场馆日课、排期与口令", icon: "person.2", action: onBox)
                tile("经典 Benchmark", "Fran / Murph 与个人最佳", icon: "trophy", action: onLibrary)
                tile("无课表开练", "自由计时和心率记录", icon: "timer", action: onFree)
            }
        }
    }

    private func tile(_ title: String, _ subtitle: String, icon: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                Image(systemName: icon).font(.body.weight(.semibold))
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme)).accessibilityHidden(true)
                Text(title).font(.subheadline.bold())
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .padding(12).frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
            .background(SlashWODColor.background.color(for: scheme), in: RoundedRectangle(cornerRadius: 15))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

}
