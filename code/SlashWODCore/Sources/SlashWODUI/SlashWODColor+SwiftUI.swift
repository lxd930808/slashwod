import SlashWODCore
import SwiftUI

extension SlashWODColor {
    public func color(for colorScheme: ColorScheme) -> Color {
        let rgb = value(for: colorScheme == .dark ? .dark : .light)
        return Color(
            .sRGB,
            red: Double(rgb.red) / 255,
            green: Double(rgb.green) / 255,
            blue: Double(rgb.blue) / 255,
            opacity: 1
        )
    }
}
