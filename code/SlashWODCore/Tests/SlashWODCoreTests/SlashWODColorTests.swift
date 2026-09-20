import SlashWODCore
import Testing

// 设计交接的数据回归基线；UI 是否接线由 ComponentTests 的实际像素断言验证。
@Test("语义色数据基线与设计交接一致（非 UI 接线验证）")
func paletteMatchesHandoff() {
    let expected: [(SlashWODColor, UInt32, UInt32)] = [
        (.background, 0xF4F2EE, 0x0B0B0D),
        (.card, 0xFFFFFF, 0x17171A),
        (.textPrimary, 0x16150F, 0xF5F3EF),
        (.textSecondary, 0x6E6A60, 0xA3A099),
        (.accent, 0xC2431C, 0xFF6A3D),
        (.attention, 0x7A5410, 0xF5B93F),
        (.confirmed, 0x2C7A46, 0x8FD7AE),
        (.unknown, 0x8C887E, 0x7D7A74)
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
