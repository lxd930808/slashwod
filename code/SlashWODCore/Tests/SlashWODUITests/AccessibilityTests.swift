import Foundation
import SlashWODCore
import SlashWODUI
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#endif

@Suite("T20 V-07 辅助字号与可朗读状态") @MainActor
struct AccessibilityTests {
    @Test("关键状态显式 accessibilityLabel 绑定且包含状态词")
    func stateAccessibilityLabelsIncludeRequiredWords() throws {
        #expect(NoDataLabel().accessibilityText.contains("暂无数据"))
        #expect(EstimatedTitleLabel("活动热量").accessibilityText.contains("估算"))
        #expect(ReviewNotice("数据不完整").accessibilityText.contains("数据不完整"))
        #expect(ReviewNotice("训练中断").accessibilityText.contains("训练中断"))
        #expect(RecordSyncStatusLabel(.notRequested).accessibilityText.contains("未同步"))
        #expect(RecordSyncStatusLabel(.awaitingAcknowledgement(MessageID(UUID()))).accessibilityText.contains("待确认"))
        #expect(!RecordSyncStatusLabel(.failed(.unknown)).accessibilityText.contains("已同步"))
        // 不只验证未使用的展示属性：标签必须真实绑定在生产组件上。
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/SlashWODUI")
        for file in ["NoDataLabel.swift", "EstimatedTitleLabel.swift", "Review/ReviewComponents.swift", "AccessibilityComponents.swift"] {
            let source = try String(contentsOf: ui.appendingPathComponent(file), encoding: .utf8)
            #expect(source.contains(".accessibilityLabel(Text(verbatim: accessibilityText))"))
        }
    }

    #if os(macOS)
    @Test("关键视图 accessibility3/4/5 在手机与手表宽度、浅深色渲染后状态文字仍完整存在",
          arguments: [DynamicTypeSize.accessibility3, .accessibility4, .accessibility5], [ColorScheme.light, .dark])
    func largeTypeRenderingRetainsCriticalInformation(size: DynamicTypeSize, scheme: ColorScheme) throws {
        let record = try ReviewFixture.record(interrupted: true, noHeart: true, energy: nil)
        let unsynced = try record.deliveryCopy(localSave: .saved, phoneSync: .notRequested)
        let heart = try TrainingStatistics.heartRate(for: record)
        let month = try TrainingStatistics.monthly(records: [record], month: ReviewFixture.month, calendar: ReviewFixture.calendar)
        for width: CGFloat in [393, 205] {
            let content = VStack(alignment: .leading, spacing: 20) {
                if width == 393 {
                    MonthSummaryCard(MonthlyPresentation(month))
                    HeartRateReviewView(heart)
                    TrainingRecordStatusView(unsynced)
                    RecordSyncStatusLabel(.awaitingAcknowledgement(MessageID(UUID())))
                } else {
                    WatchRecordDeliveryView(record: record, status: .awaitingAcknowledgement(MessageID(UUID()))) {}
                    RecordSyncStatusLabel(.notRequested)
                }
            }
            .padding(12).frame(width: width)
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size)
            .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
            .background(SlashWODColor.background.color(for: scheme))
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width * 2))
            // 对渲染像素做字形匹配，不依赖 OCR 服务或只断言图片非空。
            // 文本模板使用独立的预期字词，能检测删除状态、截断和前景被遮盖。
            // 热量估算说明现由信息图标打开，不再占据指标卡的文字空间。
            for (word, font, color) in [("暂无数据", Font.body, SlashWODColor.unknown),
                ("数据不完整", .footnote, .attention),
                ("训练中断", .footnote, .attention), ("未同步", .footnote, .attention),
                ("待确认", .footnote, .attention)] {
                let template = ImageRenderer(content: Text(verbatim: word).font(font)
                    .foregroundStyle(color.color(for: scheme))
                    .environment(\.dynamicTypeSize, size).fixedSize())
                template.scale = 2
                #expect(try containsGlyphs(image, template: #require(template.cgImage)),
                        "\(size)/\(scheme)/\(width)：像素中缺失或遮盖 \(word)")
            }
            let bitmap = NSBitmapImageRep(cgImage: image)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "/private/tmp/slashwod-t20-\(Int(width))-\(size)-\(scheme).png"))
        }
    }

    @Test("渲染字形断言能检测缺失或被截断的状态，而非只检查图片非空")
    func glyphAssertionRejectsMissingOrClippedState() throws {
        let template = try #require(ImageRenderer(content: Text("训练中断").font(.footnote)
            .foregroundStyle(SlashWODColor.attention.color(for: .dark))).cgImage)
        let different = try #require(ImageRenderer(content: Text("训练完成").font(.footnote)
            .foregroundStyle(SlashWODColor.attention.color(for: .dark))).cgImage)
        #expect(try !containsGlyphs(different, template: template))
        let clipped = try #require(ImageRenderer(content: Text("训练中断").font(.footnote)
            .foregroundStyle(SlashWODColor.attention.color(for: .dark)).frame(width: 12).clipped()).cgImage)
        #expect(try !containsGlyphs(clipped, template: template))
    }

    @Test("触控标签实际渲染范围至少 iPhone 44 pt、Watch 52 pt")
    func hitTargetsHaveMinimumArea() throws {
        for minimum: CGFloat in [44, 52] {
            let renderer = ImageRenderer(content: Button("重试") {}.buttonStyle(AccessibleButtonStyle(minimum: minimum)))
            let image = try #require(renderer.cgImage)
            #expect(image.width >= Int(minimum) && image.height >= Int(minimum))
        }
    }
    #endif
}

#if os(macOS)
/// 匹配完整前景字形；允许 1 像素子像素定位与抗锯齿差异。
private func rgba(_ image: CGImage) throws -> [UInt8] {
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                    count: image.width * image.height * 4))
}
private func containsGlyphs(_ image: CGImage, template: CGImage) throws -> Bool {
    let pixels = try rgba(image), glyphs = try rgba(template)
    var mask: [(Int, Int, [UInt8])] = []
    for y in 0..<template.height {
        for x in 0..<template.width {
            let offset = (y * template.width + x) * 4
            if glyphs[offset + 3] >= 250 { mask.append((x, y, Array(glyphs[offset..<(offset + 3)]))) }
        }
    }
    guard mask.count > 15, image.width >= template.width, image.height >= template.height else { return false }
    let expected = mask[0].2
    var matchesColor = [Bool](repeating: false, count: image.width * image.height)
    for index in 0..<matchesColor.count {
        let offset = index * 4
        if abs(Int(pixels[offset]) - Int(expected[0])) < 35 &&
            abs(Int(pixels[offset + 1]) - Int(expected[1])) < 35 &&
            abs(Int(pixels[offset + 2]) - Int(expected[2])) < 35 {
            for dy in -1...1 {
                for dx in -1...1 {
                    let x = index % image.width + dx, y = index / image.width + dy
                    if x >= 0 && x < image.width && y >= 0 && y < image.height { matchesColor[y * image.width + x] = true }
                }
            }
        }
    }
    func matches(_ point: (Int, Int, [UInt8]), _ x: Int, _ y: Int) -> Bool {
        matchesColor[(y + point.1) * image.width + x + point.0]
    }
    let anchors = stride(from: 0, to: mask.count, by: max(1, mask.count / 8)).map { mask[$0] }
    for y in 0...(image.height - template.height) {
        for x in 0...(image.width - template.width) {
            if anchors.allSatisfy({ matches($0, x, y) }),
               Double(mask.filter { matches($0, x, y) }.count) / Double(mask.count) > 0.94 { return true }
        }
    }
    return false
}
#endif
