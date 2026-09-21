import SlashWODCore
import SwiftUI

/// 标题与估算说明合成同一个文本，没有隐藏估算说明的参数。
public struct EstimatedTitleLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    private let title: String

    public init(_ title: String) {
        var normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("（估算）") {
            normalized.removeLast("（估算）".count)
            normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.title = normalized
    }

    public var text: String { "\(title)（估算）" }

    public var accessibilityText: String { text }

    public var body: some View {
        Text(verbatim: text)
            .foregroundStyle(SlashWODColor.textPrimary.color(for: colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(verbatim: accessibilityText))
    }
}
