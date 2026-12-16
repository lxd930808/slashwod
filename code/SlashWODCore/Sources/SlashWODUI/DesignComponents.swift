import SlashWODCore
import SwiftUI

/// 设计稿的页面标题；日期在标题上方，不占用系统大标题的第二行。
public struct DesignPageTitle<Trailing: View>: View {
    private let title: String
    private let subtitle: String?
    private let trailing: Trailing
    public init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing()
    }
    public var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                if let subtitle { Text(subtitle).font(.system(.footnote, weight: .semibold)).foregroundStyle(.secondary) }
                Text(title).font(.largeTitle.bold()).tracking(-0.6)
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

public struct DesignSectionTitle: View {
    @Environment(\.colorScheme) private var scheme
    private let title: String
    public init(_ title: String) { self.title = title }
    public var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(SlashWODColor.accent.color(for: scheme)).frame(width: 4, height: 16)
            Text(title).font(.headline)
        }
    }
}

public struct DesignButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    private let primary: Bool
    private let accent: SlashWODColor
    public init(primary: Bool = true, accent: SlashWODColor = .accent) { self.primary = primary; self.accent = accent }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(.body, weight: .semibold))
            .multilineTextAlignment(.center).padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(!enabled ? SlashWODColor.disabledText.color(for: scheme) : primary ? (scheme == .dark ? SlashWODColor.background.color(for: .dark) : .white) : SlashWODColor.textPrimary.color(for: scheme))
            .background(!enabled ? SlashWODColor.disabledBackground.color(for: scheme) : primary ? accent.color(for: scheme) : SlashWODColor.card.color(for: scheme), in: RoundedRectangle(cornerRadius: 17))
            .overlay { if !primary { RoundedRectangle(cornerRadius: 17).strokeBorder(SlashWODColor.unknown.color(for: scheme).opacity(0.2)) } }
            .contentShape(RoundedRectangle(cornerRadius: 17))
            .opacity(configuration.isPressed && enabled ? 0.7 : 1)
    }
}

public struct SlashBrandMark: View {
    public init() {}
    public var body: some View {
        Path { path in
            for offset in [CGFloat(0), 9] {
                path.move(to: CGPoint(x: offset + 2, y: 16))
                path.addLine(to: CGPoint(x: offset + 8, y: 0))
            }
        }.stroke(lineWidth: 4).frame(width: 19, height: 16).accessibilityHidden(true)
    }
}

public struct V3CircleHeaderButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.title3)
            .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
            .frame(width: 44, height: 44)
            .background(SlashWODColor.card.color(for: scheme), in: Circle())
            .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.65 : 1)
    }
}

public struct V3HeroCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    private let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        ReviewCard(background: .heroSurface) { content }
            .foregroundStyle(SlashWODColor.heroTextPrimary.color(for: scheme),
                             SlashWODColor.heroTextSecondary.color(for: scheme))
            .tint(SlashWODColor.heroAccent.color(for: scheme))
    }
}

public struct V3SectionTitle: View {
    @Environment(\.colorScheme) private var scheme
    private let title: String

    public init(_ title: String) { self.title = title }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            SlashBrandMark().foregroundStyle(SlashWODColor.accent.color(for: scheme))
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
        }.accessibilityAddTraits(.isHeader)
    }
}
