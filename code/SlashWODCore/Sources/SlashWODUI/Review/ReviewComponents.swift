import SlashWODCore
import SwiftUI

public struct ReviewCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    private let content: Content
    private let background: SlashWODColor
    public init(background: SlashWODColor = .card, @ViewBuilder content: () -> Content) {
        self.background = background; self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(background.color(for: scheme), in: RoundedRectangle(cornerRadius: 20))
    }
}

public struct ReviewPage<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    private let content: Content
    private let topPadding: CGFloat
    public init(topPadding: CGFloat = 20, @ViewBuilder content: () -> Content) {
        self.topPadding = topPadding; self.content = content()
    }
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(.horizontal, 20).padding(.top, topPadding).padding(.bottom, 20)
        }
        .background(SlashWODColor.background.color(for: scheme))
        .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
        .tint(SlashWODColor.accent.color(for: scheme))
        .buttonStyle(AccessibleButtonStyle())
        .monospacedDigit()
    }
}

public struct ReviewNotice: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    public init(_ text: String) { self.text = text }
    public var accessibilityText: String { text }
    public var body: some View {
        Label(text, systemImage: "exclamationmark.circle").font(.footnote)
            .foregroundStyle(SlashWODColor.attention.color(for: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: accessibilityText))
    }
}

public struct EnergySummaryView: View {
    @Environment(\.dynamicTypeSize) private var size
    @State private var showingExplanation = false
    public let summary: ActiveEnergySummary
    private let showCompleteness: Bool
    private let showsUnit: Bool
    private let valueFont: Font
    private let emptyMonth: Bool
    public init(_ summary: ActiveEnergySummary, showCompleteness: Bool = true, showsUnit: Bool = false, valueFont: Font = .title3.bold(), emptyMonth: Bool = false) {
        self.summary = summary; self.showCompleteness = showCompleteness
        self.showsUnit = showsUnit; self.valueFont = valueFont; self.emptyMonth = emptyMonth
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("活动热量").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(showsUnit ? nil : 1).minimumScaleFactor(showsUnit ? 1 : 0.75)
                Button { showingExplanation = true } label: {
                    Image(systemName: "info.circle").font(.caption)
                        .frame(width: 20, height: 24)
                }
                .buttonStyle(.plain)
                .contentShape(.interaction, Rectangle().inset(by: -10))
                .accessibilityLabel("活动热量估算与忽略说明")
            }
            if emptyMonth {
                // 真正没有训练的月份按设计显示零，不构造虚假的活动能量领域值。
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("0").font(valueFont)
                    Text("kcal").font(.caption.bold()).foregroundStyle(.secondary)
                }
            } else {
                switch summary {
                case .noData: NoDataLabel()
                case .available(let energy):
                    if let value = energy.kilocalories {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(ReviewText.kilocalories(value)).monospacedDigit().font(valueFont)
                            if showsUnit { Text("kcal").font(.caption.bold()).foregroundStyle(.secondary) }
                        }
                        .lineLimit(showsUnit && !size.isAccessibilitySize ? 1 : nil)
                        .minimumScaleFactor(showsUnit && !size.isAccessibilitySize ? 0.7 : 1)
                    } else { NoDataLabel() }
                }
            }
            if showCompleteness, let message = ReviewText.energyCompleteness(summary.completeness) { ReviewNotice(message) }
        }
        .alert("活动热量说明", isPresented: $showingExplanation) {
            Button("知道了", role: .cancel) {}
        } message: {
            #if os(watchOS)
            Text("单位：kcal（千卡）。活动热量是估算值。主动暂停期间，以及无法可靠区分训练与暂停的热量会被忽略；缺失数据不会补算。")
            #else
            Text("估算值，不含暂停期间")
            #endif
        }
    }
}

public struct DurationSummaryView: View {
    let summary: RecordedDurationSummary
    let showCompleteness: Bool
    public init(_ summary: RecordedDurationSummary, showCompleteness: Bool = true) {
        self.summary = summary; self.showCompleteness = showCompleteness
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch summary {
            case .noData: NoDataLabel()
            case .available(let seconds, let completeness):
                Text(ReviewText.duration(seconds)).monospacedDigit()
                if showCompleteness, completeness == .incomplete { ReviewNotice("时长数据不完整") }
            }
        }
    }
}

/// 只接受结论，不接受外部布尔“已保存”；中断分支没有成功徽标路径。
public struct TrainingHealthStatusView: View {
    public let conclusion: TrainingConclusion
    public init(_ conclusion: TrainingConclusion) { self.conclusion = conclusion }
    public var text: String {
        switch conclusion {
        case .interrupted: "中断记录仅保留在 App，不写入健康"
        case .ended(_, let health):
            switch health {
            case .saved: "已保存到健康"
            case .notRequested: "尚未保存到健康"
            case .awaitingConfirmation: "健康保存结果待确认"
            case .retryPending: "健康尚未保存，待补存"
            case .needsAuthorization: "健康保存需要授权"
            }
        }
    }
    public var body: some View {
        switch conclusion {
        case .interrupted: ReviewNotice(text)
        case .ended(_, let health):
            switch health {
            case .saved: StatusBadge(state: .success(.savedToHealth))
            case .retryPending(let failure):
                VStack(alignment: .leading) { StatusBadge(state: .failure); Text("\(text)：\(ReviewText.failure(failure))") }
            case .notRequested, .awaitingConfirmation, .needsAuthorization:
                VStack(alignment: .leading) {
                    StatusBadge(state: .unconfirmed); Text(text)
                    if health == .needsAuthorization {
                        #if os(watchOS)
                        Text("请到系统设置 → 健康 → 数据访问与设备开启权限。再次请求不会重新弹出已拒绝的授权。").font(.caption)
                        #else
                        Text("健康 → 数据访问与设备 → SlashWOD").font(.caption)
                        #endif
                    }
                }
            }
        }
    }
}

public struct CourseAdviceView: View {
    public let content: TrainingContent
    public let recommendations: RecommendationSet
    private let catalog: MovementCatalog?
    private let frozen: Bool
    public init(content: TrainingContent, recommendations: RecommendationSet, catalog: MovementCatalog?, frozen: Bool) {
        self.content = content; self.recommendations = recommendations; self.catalog = catalog
        self.frozen = frozen
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AdviceStatusView(recommendations: recommendations, frozen: frozen)
            if let text = recommendations.introduction {
                ReviewCard {
                    Label("个人建议", systemImage: "bolt").font(.headline)
                    Text(text).lineSpacing(5)
                    Text("AI 建议，仅供参考").font(.caption)
                }
            }
            ForEach(TrainingPart.allCases, id: \.self) { part in
                if !content[part].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ReviewCard { section(part) }
                }
            }
        }
    }
    @ViewBuilder private func section(_ part: TrainingPart) -> some View {
        DesignSectionTitle(ReviewText.part(part))
        Text("场馆原要求").font(.caption)
        Text(content[part].text).font(.body).lineSpacing(5)
        if let unitNote = content[part].weightUnitNote { ReviewNotice(unitNote) }
        PartAdviceView(recommendations: recommendations, part: part, catalog: catalog)
    }
}

/// 整份课表的状态只展示一次，供首页和详情共用。
struct AdviceStatusView: View {
    let recommendations: RecommendationSet
    let frozen: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if recommendations.freshness == .outdated { ReviewNotice("依据未更新") }
            switch recommendations.generation {
            case .failed(let failure): ReviewNotice("建议生成失败：\(ReviewText.failure(failure))")
            case .generating: Text(frozen ? "开练时建议仍在生成，未补入晚到结果" : "正在生成个人建议…").font(.footnote)
            case .notRequested: Text("暂未提供个性化建议").font(.footnote)
            case .insufficientInformation:
                if recommendations.insufficient.isEmpty { ReviewNotice("资料不足，暂未提供完整个人建议") }
            case .completed: EmptyView()
            }
        }
    }
}

struct PartAdviceView: View {
    @Environment(\.colorScheme) private var scheme
    let recommendations: RecommendationSet
    let part: TrainingPart
    let catalog: MovementCatalog?
    var body: some View {
        let text = recommendations.partTexts?[part]
        let items = recommendations.items.filter { $0.part == part }
        let insufficient = recommendations.insufficient.filter { $0.part == part }
        if text != nil || !items.isEmpty || !insufficient.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("个人建议 · 仅供参考").font(.caption.bold())
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                if let text { Text(text).lineSpacing(5) }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text(item.text).lineSpacing(5)
                    Text("依据：\(ReviewText.basis(item.basis, catalog: catalog))").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(Array(insufficient.enumerated()), id: \.offset) { _, item in
                    ReviewNotice("\(item.subject)：资料不足\(item.reason.map { " · \($0)" } ?? "")")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(SlashWODColor.accent.color(for: scheme).opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// 普通字号左右对齐；辅助字号依朗读顺序折行，不把 Spacer 带进竖排。
struct ReviewAlignedRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    let alignment: VerticalAlignment
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        if size.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) { leading(); trailing() }
        } else {
            HStack(alignment: alignment, spacing: 8) {
                leading()
                Spacer(minLength: 4)
                trailing().fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}
