import SlashWODCore
import SlashWODUI
import SwiftUI
import Testing

@Test("估算标签始终带括号说明", arguments: ["活动热量", "其他估算指标", ""])
@MainActor
func estimatedValueAlwaysIncludesQualifier(title: String) {
    let label = EstimatedTitleLabel(title)
    #expect(label.text == "\(title)（估算）")
    #expect(label.text.hasSuffix("（估算）"))
}

@Test("缺失固定显示暂无数据，与真实零值不同")
@MainActor
func missingIsNotZero() {
    let label = NoDataLabel()
    #expect(label.text == "暂无数据")
    #expect(label.text != String(0))
    #expect(!label.text.contains("0"))
}

@Test("每种明确成功值都有对应文案", arguments: StatusBadge.ConfirmedSuccess.allCases)
@MainActor
func confirmedSuccessIsExplicit(success: StatusBadge.ConfirmedSuccess) {
    let badge = StatusBadge(state: .success(success))
    let expected: String
    switch success {
    case .synced: expected = "已同步"
    case .savedToHealth: expected = "已保存到健康"
    case .deleted: expected = "已删除"
    }
    #expect(badge.text == expected)
    #expect(badge.semanticColor == .confirmed)
    #expect(badge.symbolName == "checkmark.circle")
}

@Test("未确认和失败不冒报成功，且不用颜色作为唯一区分")
@MainActor
func unconfirmedAndFailureAreDistinct() {
    let unknown = StatusBadge(state: .unconfirmed)
    let failure = StatusBadge(state: .failure)
    #expect(unknown.text == "未确认")
    #expect(failure.text == "失败")
    #expect(unknown.semanticColor == .unknown)
    #expect(failure.semanticColor == .attention)
    #expect(unknown.symbolName != failure.symbolName)
    for badge in [unknown, failure] {
        #expect(badge.semanticColor != .confirmed)
        #expect(badge.symbolName != "checkmark.circle")
        #expect(!badge.text.hasPrefix("已"))
    }
}

@Test("已有估算后缀不重复", arguments: ["活动热量（估算）", "活动热量（估算）（估算）", " 活动热量（估算） "])
@MainActor
func estimatedTitleDeduplicatesSuffix(title: String) {
    #expect(EstimatedTitleLabel(title).text == "活动热量（估算）")
}

@Test("组件实际像素使用语义色", arguments: [ColorScheme.light, .dark])
@MainActor
func componentsRenderSemanticColors(colorScheme: ColorScheme) throws {
    try expectPixels(EstimatedTitleLabel("活动热量"), foreground: .textPrimary, colorScheme: colorScheme)
    try expectPixels(NoDataLabel(), foreground: .unknown, colorScheme: colorScheme)
    // 预期独立于组件的 semanticColor 属性，避免错误映射与断言一起变化。
    let cases: [(StatusBadge.State, SlashWODColor)] = [
        (.unconfirmed, .unknown), (.failure, .attention),
        (.success(.synced), .confirmed), (.success(.savedToHealth), .confirmed),
        (.success(.deleted), .confirmed)
    ]
    for (state, foreground) in cases {
        try expectPixels(StatusBadge(state: state), foreground: foreground,
                         background: .card, colorScheme: colorScheme)
    }
}

/// 渲染一次并显式转换到 8-bit sRGB RGBA，顺带数出完全不透明的像素。
/// 不能假定 ImageRenderer 的字节序/色域，因此重绘到自建上下文。
@MainActor
private func renderBitmap(
    _ view: some View,
    colorScheme: ColorScheme
) throws -> (context: CGContext, width: Int, height: Int, opaqueCount: Int) {
    let renderer = ImageRenderer(content: view
        .environment(\.colorScheme, colorScheme)
        .environment(\.dynamicTypeSize, .accessibility3)
        .frame(width: 220)
    )
    renderer.scale = 3
    let image = try #require(renderer.cgImage)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
        data: nil, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    var opaqueCount = 0
    for offset in stride(from: 0, to: image.width * image.height * 4, by: 4)
    where bytes[offset + 3] == 255 {
        opaqueCount += 1
    }
    return (context, image.width, image.height, opaqueCount)
}

@MainActor
private func expectPixels(
    _ view: some View,
    foreground: SlashWODColor,
    background: SlashWODColor? = nil,
    colorScheme: ColorScheme
) throws {
    // 云端构建 11（2026-11-10）出现过渲染空图：没有任何 alpha == 255 的像素，
    // 下面的统计循环一次都没进，失败信息却只报「找到 0 个语义色像素」，
    // 与「颜色映射错了」无法区分。这里先确认渲染真的产出了内容。
    // 重取有上限且不加时间等待；仍为空图就带上宽高与像素数失败，便于下次定位。
    let maxAttempts = 3
    var rendered = try renderBitmap(view, colorScheme: colorScheme)
    var attempts = 1
    while rendered.opaqueCount == 0 && attempts < maxAttempts {
        rendered = try renderBitmap(view, colorScheme: colorScheme)
        attempts += 1
    }
    try #require(rendered.width > 0 && rendered.height > 0,
                 "\(foreground) / \(colorScheme)：渲染尺寸退化，实际 \(rendered.width)×\(rendered.height)")
    try #require(rendered.opaqueCount > 0,
                 """
                 \(foreground) / \(colorScheme)：渲染出空图，\(attempts) 次尝试均无不透明像素；\
                 尺寸 \(rendered.width)×\(rendered.height)。这不是颜色不匹配，是没有画出内容。
                 """)
    let bytes = try #require(rendered.context.data).assumingMemoryBound(to: UInt8.self)
    let image = (width: rendered.width, height: rendered.height)
    let appearance: SlashWODColor.Appearance = colorScheme == .dark ? .dark : .light
    let expectedForeground = foreground.value(for: appearance)
    let expectedBackground = background?.value(for: appearance)
    var foregroundCount = 0
    var backgroundCount = 0
    var unexpectedCount = 0
    for offset in stride(from: 0, to: image.width * image.height * 4, by: 4) {
        // 只统计完全不透明的内部像素，排除字形/圆角的抗锯齿边缘。
        guard bytes[offset + 3] == 255 else { continue }
        func matches(_ expected: SlashWODColor.RGB) -> Bool {
            abs(Int(bytes[offset]) - Int(expected.red)) <= 2 &&
            abs(Int(bytes[offset + 1]) - Int(expected.green)) <= 2 &&
            abs(Int(bytes[offset + 2]) - Int(expected.blue)) <= 2
        }
        if matches(expectedForeground) { foregroundCount += 1 }
        if let expectedBackground, matches(expectedBackground) { backgroundCount += 1 }
        if let expectedBackground {
            // 卡片上的抗锯齿文字是前景/卡片色的混合，不能把它误报为错误色。
            // 同时检查所有内部像素，避免只有图标颜色正确就让错误的文字颜色过关。
            let fg = [expectedForeground.red, expectedForeground.green, expectedForeground.blue].map(Double.init)
            let bg = [expectedBackground.red, expectedBackground.green, expectedBackground.blue].map(Double.init)
            let actual = (0..<3).map { Double(bytes[offset + $0]) }
            let delta = (0..<3).map { fg[$0] - bg[$0] }
            let lengthSquared = delta.reduce(0) { $0 + $1 * $1 }
            let projection = (0..<3).reduce(0.0) { $0 + (actual[$1] - bg[$1]) * delta[$1] }
            let coverage = min(1, max(0, projection / lengthSquared))
            if !(0..<3).allSatisfy({ abs(actual[$0] - (bg[$0] + coverage * delta[$0])) <= 2 }) {
                unexpectedCount += 1
            }
        } else if !matches(expectedForeground) {
            unexpectedCount += 1
        }
    }
    #expect(foregroundCount >= 20, "\(foreground) / \(colorScheme)：实际文字或图标必须包含足够的语义色像素，找到 \(foregroundCount)")
    #expect(unexpectedCount == 0, "\(foreground) / \(colorScheme)：出现 \(unexpectedCount) 个偏离语义色的内部像素")
    if background != nil {
        #expect(backgroundCount >= 100, "徽标卡片底色必须实际渲染，找到 \(backgroundCount)")
    }
}
