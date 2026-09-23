/// 色值只在此定义；界面通过语义名称选择颜色。
public enum SlashWODColor: CaseIterable, Sendable {
    case background, card, textPrimary, textSecondary
    case accent, attention, confirmed, unknown
    case disabledBackground, disabledText, fieldBackground, border
    case watchBackground, watchCard, watchText, watchSecondary

    public enum Appearance: CaseIterable, Sendable {
        case light, dark
    }

    /// 不带平台依赖的 sRGB 通道，范围为 0…255。
    public struct RGB: Equatable, Sendable {
        public let red: UInt8
        public let green: UInt8
        public let blue: UInt8

        public var hex: UInt32 {
            UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
        }

        fileprivate init(hex: UInt32) {
            red = UInt8((hex >> 16) & 0xFF)
            green = UInt8((hex >> 8) & 0xFF)
            blue = UInt8(hex & 0xFF)
        }
    }

    public func value(for appearance: Appearance) -> RGB {
        let pair: (light: UInt32, dark: UInt32)
        switch self {
        case .background: pair = (0xF4F2EE, 0x0B0B0D)
        case .card: pair = (0xFFFFFF, 0x17171A)
        case .textPrimary: pair = (0x16150F, 0xF5F3EF)
        case .textSecondary: pair = (0x6E6A60, 0xA3A099)
        case .accent: pair = (0xC2431C, 0xFF6A3D)
        case .attention: pair = (0x7A5410, 0xF5B93F)
        case .confirmed: pair = (0x2C7A46, 0x8FD7AE)
        case .unknown: pair = (0x8C887E, 0x7D7A74)
        case .disabledBackground: pair = (0xE6E2DA, 0x29292D)
        case .disabledText: pair = (0x938F86, 0x7D7A74)
        case .fieldBackground: pair = (0xFBFAF8, 0x1C1C1F)
        case .border: pair = (0xE3DFD8, 0x39393D)
        case .watchBackground: pair = (0x000000, 0x000000)
        case .watchCard: pair = (0x1C1C1F, 0x1C1C1F)
        case .watchText: pair = (0xFFFFFF, 0xFFFFFF)
        case .watchSecondary: pair = (0x8A8780, 0x8A8780)
        }
        return RGB(hex: appearance == .light ? pair.light : pair.dark)
    }
}
