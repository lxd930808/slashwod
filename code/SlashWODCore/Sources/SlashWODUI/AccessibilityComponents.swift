import SlashWODCore
import SwiftUI

/// 辅助字号用单列，保持源码/朗读顺序一致；普通字号仍保留横向布局。
public struct AdaptiveRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    private let spacing: CGFloat
    private let content: Content
    public init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing; self.content = content()
    }
    public var body: some View {
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(spacing: spacing))
        layout { content }.fixedSize(horizontal: false, vertical: true)
    }
}

/// 最小尺寸放在 label 内部，扩大真实命中区域，而不是只给 Button 外部留白。
public struct AccessibleButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    private let minimum: CGFloat
    private let bordered: Bool
    public init(minimum: CGFloat = 44, bordered: Bool = false) {
        self.minimum = minimum; self.bordered = bordered
    }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: minimum, minHeight: minimum, alignment: .leading)
            .padding(.horizontal, bordered ? 12 : 0)
            .background {
                if bordered { RoundedRectangle(cornerRadius: 16).fill(SlashWODColor.card.color(for: scheme)) }
            }
            .overlay {
                if bordered { RoundedRectangle(cornerRadius: 16).strokeBorder(SlashWODColor.accent.color(for: scheme), lineWidth: 1) }
            }
            .contentShape(Rectangle())
            .foregroundStyle(SlashWODColor.accent.color(for: scheme))
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.65 : 1)
    }
}

public struct RecordSyncStatusLabel: View {
    public let status: WatchToPhoneSyncStatus
    public init(_ status: WatchToPhoneSyncStatus) { self.status = status }
    public var accessibilityText: String {
        switch status {
        case .notRequested: "未同步到手机，记录已保留"
        case .awaitingAcknowledgement: "同步待确认，记录已保留"
        case .failed: "未同步到手机，交付失败，记录已保留，可重试"
        case .acknowledged: "已同步到手机"
        }
    }
    public var body: some View {
        Group {
            if status == .acknowledged { Label(accessibilityText, systemImage: "checkmark.circle") }
            else { ReviewNotice(accessibilityText) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityText))
    }
}

/// 两端复用的完成状态；训练/数据/同步按此顺序朗读，按钮保持独立可操作。
public struct TrainingRecordStatusView: View {
    public let record: TrainingRecord
    public init(_ record: TrainingRecord) { self.record = record }
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if record.conclusion.isInterrupted { ReviewNotice("训练中断，仅保留至最后可靠时点") }
            if record.isDataIncomplete { ReviewNotice("数据不完整") }
            RecordSyncStatusLabel(record.phoneSync)
        }.fixedSize(horizontal: false, vertical: true)
    }
}

public struct WatchRecordDeliveryView: View {
    public let record: TrainingRecord
    public let status: WatchToPhoneSyncStatus
    private let retry: () -> Void
    public init(record: TrainingRecord, status: WatchToPhoneSyncStatus, retry: @escaping () -> Void) {
        self.record = record; self.status = status; self.retry = retry
    }
    public var body: some View {
        ReviewCard {
            Text(record.startedAt, format: .dateTime.month().day().hour().minute()).font(.headline).monospacedDigit()
            if record.conclusion.isInterrupted { ReviewNotice("训练中断 · 数据不完整") }
            else { Text("训练记录已保留") }
            EnergySummaryView((try? TrainingStatistics.activeEnergy(for: record)) ?? .noData(completeness: .missingSamples))
            RecordSyncStatusLabel(status)
            if status != .acknowledged {
                Button("重试同步到手机", action: retry).buttonStyle(AccessibleButtonStyle(minimum: 52))
            }
        }
    }
}
