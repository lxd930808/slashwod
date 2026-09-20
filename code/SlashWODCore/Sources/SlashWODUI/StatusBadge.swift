import SlashWODCore
import SwiftUI

/// 仅描述展示状态；外部功能必须先核实结果，再显式构造成功值。
public struct StatusBadge: View {
    public enum ConfirmedSuccess: CaseIterable, Sendable {
        case synced, savedToHealth, deleted
    }

    public enum State: Equatable, Sendable {
        case unconfirmed
        case failure
        case success(ConfirmedSuccess)
    }

    @Environment(\.colorScheme) private var colorScheme
    public let state: State

    public init(state: State) {
        self.state = state
    }

    public var text: String {
        switch state {
        case .unconfirmed: "未确认"
        case .failure: "失败"
        case .success(.synced): "已同步"
        case .success(.savedToHealth): "已保存到健康"
        case .success(.deleted): "已删除"
        }
    }

    public var semanticColor: SlashWODColor {
        switch state {
        case .unconfirmed: .unknown
        case .failure: .attention
        case .success: .confirmed
        }
    }

    public var symbolName: String {
        switch state {
        case .unconfirmed: "questionmark.circle"
        case .failure: "exclamationmark.circle"
        case .success: "checkmark.circle"
        }
    }

    public var body: some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(systemName: symbolName)
        }
        .font(.callout)
        .foregroundStyle(semanticColor.color(for: colorScheme))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(SlashWODColor.card.color(for: colorScheme), in: RoundedRectangle(cornerRadius: 16))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }
}
