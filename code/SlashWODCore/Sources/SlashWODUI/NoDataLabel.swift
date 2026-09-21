import SlashWODCore
import SwiftUI

/// 缺失标签不接受数值或自定义替代文案，不能回退为 0。
public struct NoDataLabel: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var text: String { "暂无数据" }

    public var accessibilityText: String { text }

    public var body: some View {
        Text(verbatim: text)
            .foregroundStyle(SlashWODColor.unknown.color(for: colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(verbatim: accessibilityText))
    }
}
