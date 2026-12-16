import Foundation
import SlashWODCore
import SwiftUI

public struct TodayWorkoutCards: View {
    public let content: TrainingContent
    public let recommendations: RecommendationSet?
    public let track: ScalingAssistant.ReadinessTrack
    private let hero: Bool
    public var onPlate: ((WorkoutStage) -> Void)?

    @Environment(\.colorScheme) private var scheme
    @State private var warmupExpanded = false
    @State private var cooldownExpanded = false

    public init(content: TrainingContent, recommendations: RecommendationSet?, track: ScalingAssistant.ReadinessTrack,
                hero: Bool = false, onPlate: ((WorkoutStage) -> Void)? = nil) {
        self.content = content
        self.recommendations = recommendations
        self.track = track
        self.hero = hero
        self.onPlate = onPlate
    }

    public var body: some View {
        let stages = content.effectiveStages
        let reference = stages.filter(\.isWarmup)
        let top = reference.filter { $0.resolvedKind != .cooldown }
        let bottom = reference.filter { $0.resolvedKind == .cooldown }
        let formal = stages.filter { !$0.isWarmup }
        referenceCard(top, expanded: $warmupExpanded)
        if let introduction = recommendations?.introduction { adviceText(introduction) }
        if recommendations?.freshness == .outdated { adviceText("建议依据已变化，请核对当前能力资料。") }
        if track == .adjusted && recommendations == nil {
            adviceText(ScalingAssistant.adjustmentDescription)
        }
        ForEach(Array(formal.enumerated()), id: \.element.id) { index, stage in
            stageCard(stage, index: index, showsAdvice: stage.partRole != nil &&
                formal.first(where: { $0.partRole == stage.partRole })?.id == stage.id)
        }
        referenceCard(bottom, expanded: $cooldownExpanded)
    }

    @ViewBuilder private func adviceText(_ text: String) -> some View {
        if hero {
            Text(text).font(.footnote).foregroundStyle(SlashWODColor.heroTextSecondary.color(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        } else { ReviewNotice(text) }
    }

    @ViewBuilder private func referenceCard(_ stages: [WorkoutStage], expanded: Binding<Bool>) -> some View {
        if !stages.isEmpty {
            stageSurface {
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

    @ViewBuilder private func stageSurface<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if hero {
            Divider().overlay(SlashWODColor.heroTextSecondary.color(for: scheme).opacity(0.35))
            VStack(alignment: .leading, spacing: 10, content: content)
        } else { ReviewCard(content: content) }
    }

    private func stageCard(_ stage: WorkoutStage, index: Int, showsAdvice: Bool) -> some View {
        stageSurface {
            AdaptiveRow {
                Text(stage.title.hasPrefix("Part ") ? stage.title : "Part \(Self.partLetter(index)) · \(stage.title)")
                    .font(.caption.bold())
                    .padding(7)
                    .foregroundStyle((hero ? SlashWODColor.heroAccent : .accent).color(for: scheme))
                    .background((hero ? SlashWODColor.heroAccent : .accent).color(for: scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityAddTraits(.isHeader)
                Text((stage.timer ?? StageTimerSpec.infer(from: stage.text) ?? .free).todayLabel)
                    .font(.caption.bold()).monospacedDigit()
                    .padding(7)
                    .background((hero ? SlashWODColor.heroTextSecondary : .background).color(for: scheme).opacity(hero ? 0.16 : 1), in: Capsule())
            }
            Text(stage.text).font(.subheadline.weight(.semibold)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if let onPlate, StagePlates.offersAssistant(stage) {
                if stage.partRole == .strengthAndSkill, track == .adjusted, recommendations == nil,
                   let target = PlateCalculator.prescribedTargetKg(in: stage.text),
                   let load = ScalingAssistant.targetLoad(standardKg: target, track: .adjusted),
                   load.totalKg <= target {
                    adviceText("今日配重约 \(load.totalKg) kg（20 kg 杆）")
                }
                Button { onPlate(stage) } label: {
                    Label(stage.partRole == .wod ? "WOD 配重" : "配重助手", systemImage: "chevron.right").font(.subheadline.bold())
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle((hero ? SlashWODColor.heroAccent : .accent).color(for: scheme))
            }
            if showsAdvice, let part = stage.partRole {
                let items = recommendations?.items.filter { $0.part == part } ?? []
                if let text = recommendations?.partTexts?[part] { adviceText(text) }
                else {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in adviceText(item.text) }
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
    let summary: ReadinessCheckInSummary
    let onCheckIn: () -> Void
    let onDetails: () -> Void
    @Environment(\.colorScheme) private var scheme

    public init(summary: ReadinessCheckInSummary, onCheckIn: @escaping () -> Void, onDetails: @escaping () -> Void) {
        self.summary = summary
        self.onCheckIn = onCheckIn
        self.onDetails = onDetails
    }

    public var body: some View {
        let feeling = summary.checkIn?.feeling
        let caution = ScalingAssistant.offersAdjustment(for: summary.result) || feeling == .tired
        let signal: SlashWODColor = caution ? .attention :
            (summary.result?.availability == .complete ? .confirmed : .textSecondary)
        ReviewCard {
            AdaptiveRow(spacing: 8) {
                Button(action: onDetails) {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(feeling.map { "练前自评 · " + $0.label } ?? summary.systemEstimate,
                              systemImage: caution ? "arrow.down.right.circle.fill" : "waveform.path.ecg")
                            .font(.subheadline.bold()).foregroundStyle(signal.color(for: scheme))
                        Text(feeling == nil ? "查看准备详情 ›" : summary.systemEstimate + " ›")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("查看准备状态详情")
                Button(action: onCheckIn) {
                    Text(feeling == nil ? "说说体感 ›" : "修改 ›").font(.subheadline.bold())
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(SlashWODColor.accent.color(for: scheme))
            }
        }
    }
}

public struct TodayEmptyActions: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    let allTools: (() -> Void)?
    let onRecord: () -> Void
    let onBox: () -> Void
    let onLibrary: () -> Void
    let onFree: () -> Void

    public init(onRecord: @escaping () -> Void, onBox: @escaping () -> Void,
                onLibrary: @escaping () -> Void, onFree: @escaping () -> Void, allTools: (() -> Void)? = nil) {
        self.allTools = allTools
        self.onRecord = onRecord
        self.onBox = onBox
        self.onLibrary = onLibrary
        self.onFree = onFree
    }

    public var body: some View {
        ReviewCard {
            AdaptiveRow {
                SlashBrandMark().foregroundStyle(SlashWODColor.accent.color(for: scheme))
                Text(allTools == nil ? "今天怎么练？" : "训练工具").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if let allTools {
                    Spacer(minLength: 0)
                    Button("全部工具 ›", action: allTools)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 9) {
                tile("录入课表", "手动分段、图片或粘贴解析", icon: "square.and.pencil", action: onRecord)
                tile("馆里计划", "主场馆日课、排期与口令", icon: "person.2", action: onBox)
                tile("经典 Benchmark", "Fran / Murph 与个人最佳", icon: "trophy", action: onLibrary)
                tile("自由开练", "自由计时和心率记录", icon: "timer", action: onFree)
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
                    .lineLimit(2...)
            }
            .padding(12).frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
            .background(SlashWODColor.background.color(for: scheme), in: RoundedRectangle(cornerRadius: 15))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

}

#if os(iOS) || os(macOS)
public struct TodayHeroWorkoutCard<Extras: View, Management: View>: View {
    let title: String
    let content: TrainingContent
    let track: ScalingAssistant.ReadinessTrack
    let recommendations: RecommendationSet?
    let preview: Bool
    let plate: (WorkoutStage) -> Void
    let advice: () -> Void
    let adjust: () -> Void
    let start: () -> Void
    let delete: () -> Void
    let extras: Extras
    let management: Management
    @Environment(\.colorScheme) private var scheme

    public init(title: String, content: TrainingContent, track: ScalingAssistant.ReadinessTrack,
                recommendations: RecommendationSet?, preview: Bool, plate: @escaping (WorkoutStage) -> Void,
                advice: @escaping () -> Void, adjust: @escaping () -> Void, start: @escaping () -> Void,
                delete: @escaping () -> Void, @ViewBuilder extras: () -> Extras, @ViewBuilder management: () -> Management) {
        self.title = title
        self.content = content
        self.track = track
        self.recommendations = recommendations
        self.preview = preview
        self.plate = plate
        self.advice = advice
        self.adjust = adjust
        self.start = start
        self.delete = delete
        self.extras = extras()
        self.management = management()
    }

    private var primaryAction: some View {
        Button(action: start) {
            Label(preview ? "设为今日待练" : "开始训练", systemImage: preview ? "calendar" : "play.fill")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 54)
                .foregroundStyle(SlashWODColor.heroActionText.color(for: scheme))
                .background(SlashWODColor.heroAccent.color(for: scheme), in: RoundedRectangle(cornerRadius: 17))
        }.buttonStyle(.plain)
    }

    public var body: some View {
        V3HeroCard {
            HStack {
                SlashBrandMark()
                Text(preview ? "WOD / PREVIEW" : "WOD / TODAY").font(.caption.bold()).tracking(1.4)
            }.foregroundStyle(SlashWODColor.heroAccent.color(for: scheme))
            Text(title).font(title.count > 16 ? .title2.bold() : .largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if preview { primaryAction }
            TodayWorkoutCards(content: content, recommendations: recommendations, track: track, hero: true, onPlate: plate)
            extras
            if !preview {
                AdaptiveRow(spacing: 8) {
                    Button(action: advice) { Text("✦ 个人建议").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                    Button(action: adjust) { Text("调整方案").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                    management.frame(maxWidth: .infinity, minHeight: 44)
                }.font(.footnote.bold()).buttonStyle(.borderless)
                primaryAction
            } else {
                Button(role: .destructive, action: delete) {
                    Text("删除排期").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.borderless)
            }
        }
    }
}
#endif
