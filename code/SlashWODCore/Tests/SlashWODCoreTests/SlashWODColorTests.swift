import SlashWODCore
import Testing

// 设计交接的数据回归基线；UI 是否接线由 ComponentTests 的实际像素断言验证。
@Test("语义色数据基线与设计交接一致（非 UI 接线验证）")
func paletteMatchesHandoff() {
    let expected: [(SlashWODColor, UInt32, UInt32)] = [
        (.background, 0xF6F6F3, 0x0B0B0D),
        (.card, 0xFFFFFF, 0x17171A),
        (.textPrimary, 0x191A19, 0xF5F3EF),
        (.textSecondary, 0x6E6A60, 0xA3A099),
        (.accent, 0xC2431C, 0xFF6A3D),
        (.attention, 0x7A5410, 0xF5B93F),
        (.confirmed, 0x147953, 0x8FD7AE),
        (.heroSurface, 0x191A19, 0x17171A),
        (.heroTextPrimary, 0xF6F6F3, 0xF5F3EF),
        (.heroTextSecondary, 0xA6A6A1, 0xA3A099),
        (.heroAccent, 0xFA501B, 0xFF6A3D),
        (.heroActionText, 0x191A19, 0x0B0B0D),
        (.unknown, 0x8C887E, 0x7D7A74),
        (.disabledBackground, 0xE6E2DA, 0x29292D),
        (.disabledText, 0x938F86, 0x7D7A74),
        (.fieldBackground, 0xFBFAF8, 0x1C1C1F),
        (.border, 0xE3DFD8, 0x39393D),
        (.watchBackground, 0x000000, 0x000000),
        (.watchCard, 0x1C1C1F, 0x1C1C1F),
        (.watchText, 0xFFFFFF, 0xFFFFFF),
        (.watchSecondary, 0x8A8780, 0x8A8780),
        (.heartRatePeak, 0xAA2359, 0xFF79A7),
        (.barbellSleeve, 0x9CA1AA, 0x9CA1AA),
        (.plateRed, 0xBF3039, 0xBF3039),
        (.plateBlue, 0x1D63B8, 0x1D63B8),
        (.plateYellow, 0xE9BE37, 0xE9BE37),
        (.plateGreen, 0x247B43, 0x247B43),
        (.plateWhite, 0xF5F3EF, 0xF5F3EF),
        (.plateBlack, 0x33343A, 0x33343A),
        (.plateFractional, 0xADB4BF, 0xADB4BF)
    ]
    #expect(expected.count == SlashWODColor.allCases.count)
    for (token, light, dark) in expected {
        #expect(token.value(for: .light).hex == light)
        #expect(token.value(for: .dark).hex == dark)
    }
}

@Test("RGB 通道保留完整精度")
func channelsPreservePrecision() {
    let value = SlashWODColor.accent.value(for: .light)
    #expect(value.red == 194)
    #expect(value.green == 67)
    #expect(value.blue == 28)
}
