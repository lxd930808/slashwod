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

    public init(content: TrainingContent, recommendations: RecommendationSet?, track: ScalingAssistant.ReadinessTrack,
                onPlate: ((WorkoutStage) -> Void)? = nil) {
        self.content = content
        self.recommendations = recommendations
        self.track = track
        self.onPlate = onPlate
    }

    public var body: some View {
        let stages = content.effectiveStages
        let warmups = stages.filter(\.isWarmup)
        let formal = stages.filter { !$0.isWarmup }
        if !warmups.isEmpty {
            ReviewCard {
                Button {
                    warmupExpanded.toggle()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("热身参考 · 不计入时长").font(.caption.bold()).foregroundStyle(.secondary)
                            Text(warmups.map(\.title).joined(separator: " · ")).font(.subheadline.bold())
                        }
                        Spacer()
                        Image(systemName: warmupExpanded ? "chevron.up" : "chevron.down")
                            .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(warmupExpanded ? "已展开" : "已折叠")
                if warmupExpanded {
                    ForEach(warmups) { Text($0.text).font(.subheadline) }
                }
            }
        }
        if let introduction = recommendations?.introduction { ReviewNotice(introduction) }
        if recommendations?.freshness == .outdated { ReviewNotice("建议依据已变化，请核对当前能力资料。") }
        if track == .adjusted && recommendations == nil {
            ReviewNotice(ScalingAssistant.adjustmentDescription)
        }
        ForEach(Array(formal.enumerated()), id: \.element.id) { index, stage in
            stageCard(stage, index: index, showsAdvice: stage.partRole != nil &&
                formal.first(where: { $0.partRole == stage.partRole })?.id == stage.id)
        }
    }

    private func stageCard(_ stage: WorkoutStage, index: Int, showsAdvice: Bool) -> some View {
        ReviewCard {
            AdaptiveRow {
                Text("Part \(Self.partLetter(index)) · \(stage.title)")
                    .font(.caption.bold())
                    .padding(7)
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    .background(SlashWODColor.accent.color(for: scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityAddTraits(.isHeader)
                if let timer = stage.timer ?? StageTimerSpec.infer(from: stage.text) {
                    Text(timer.todayLabel)
                        .font(.caption.bold()).monospacedDigit()
                        .padding(7)
                        .background(SlashWODColor.background.color(for: scheme), in: Capsule())
                }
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
    let onCamera: () -> Void
    let onPaste: () -> Void
    let onBox: () -> Void
    let onLibrary: () -> Void

    public init(onCamera: @escaping () -> Void, onPaste: @escaping () -> Void,
                onBox: @escaping () -> Void, onLibrary: @escaping () -> Void) {
        self.onCamera = onCamera
        self.onPaste = onPaste
        self.onBox = onBox
        self.onLibrary = onLibrary
    }

    public var body: some View {
        ReviewCard {
            Text("今天怎么练？").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 9) {
                tile("拍白板", "本机识字后核对课表", icon: "camera", primary: true, action: onCamera)
                tile("粘微信课表", "粘贴文本后核对", icon: "doc.on.clipboard", action: onPaste)
                tile("同馆频道 / 口令", "同馆班次、扫码与 6 位口令", icon: "person.2", action: onBox)
                tile("经典 Benchmark", "Fran / Murph 与个人最佳", icon: "trophy", action: onLibrary)
            }
        }
    }

    private func tile(_ title: String, _ subtitle: String, icon: String, primary: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                Image(systemName: icon).font(.body.weight(.semibold))
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme)).accessibilityHidden(true)
                Text(title).font(.subheadline.bold())
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .padding(12).frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
            .background((primary ? SlashWODColor.accent.color(for: scheme).opacity(0.12) :
                SlashWODColor.background.color(for: scheme)), in: RoundedRectangle(cornerRadius: 15))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

}
