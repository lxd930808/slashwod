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
    public let summary: ActiveEnergySummary
    private let showCompleteness: Bool
    public init(_ summary: ActiveEnergySummary, showCompleteness: Bool = true) {
        self.summary = summary; self.showCompleteness = showCompleteness
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            EstimatedTitleLabel("活动热量").font(.caption)
            switch summary {
            case .noData: NoDataLabel()
            case .available(let energy):
                if let value = energy.kilocalories { Text("\(ReviewText.kilocalories(value)) kcal").monospacedDigit().font(.title3.bold()) }
                else { NoDataLabel() }
            }
            if showCompleteness, let message = ReviewText.energyCompleteness(summary.completeness) { ReviewNotice(message) }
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
                    if health == .needsAuthorization { Text("请到系统设置 → 健康 → 数据访问与设备开启权限。再次请求不会重新弹出已拒绝的授权。").font(.caption) }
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
        self.content = content; self.recommendations = recommendations; self.catalog = catalog; self.frozen = frozen
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if recommendations.freshness == .outdated { ReviewNotice("依据未更新") }
            switch recommendations.generation {
            case .failed(let failure): ReviewNotice("建议生成失败：\(ReviewText.failure(failure))")
            case .generating: Text(frozen ? "开练时建议仍在生成，未补入晚到结果" : "正在生成个人建议…").font(.footnote)
            case .notRequested: Text("暂未提供个性化建议").font(.footnote)
            case .insufficientInformation: ReviewNotice("资料不足，暂未提供完整个人建议")
            case .completed: EmptyView()
            }
            if let text = recommendations.introduction {
                ReviewCard {
                    Label("个人建议", systemImage: "bolt").font(.headline)
                    Text(text).lineSpacing(5)
                    Text("AI 建议，仅供参考").font(.caption)
                }
            }
            ForEach(TrainingPart.allCases, id: \.self) { part in
                if !content[part].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ReviewCard {
                        DesignSectionTitle(ReviewText.part(part))
                        Text("场馆原要求").font(.caption)
                        Text(content[part].text).font(.system(size: 16)).lineSpacing(5)
                        if content[part].unitStatus == .unspecified { ReviewNotice("单位未明确") }
                        ForEach(Array(recommendations.items.filter { $0.part == part }.enumerated()), id: \.offset) { _, item in
                            Divider()
                            Text("个人建议 · 仅供参考").font(.caption.bold())
                            Text(item.text)
                            Text("依据：\(ReviewText.basis(item.basis, catalog: catalog))").font(.footnote)
                        }
                        ForEach(Array(recommendations.insufficient.filter { $0.part == part }.enumerated()), id: \.offset) { _, item in
                            ReviewNotice("\(item.subject)：资料不足\(item.reason.map { " · \($0)" } ?? "")")
                        }
                    }
                }
            }
        }
    }
}
