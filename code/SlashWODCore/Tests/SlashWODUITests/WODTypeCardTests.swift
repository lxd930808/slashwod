import SlashWODCore
import SlashWODUI
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#endif

@MainActor struct WODTypeCardTests {
    @Test(arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility3])
    func rendersAllTypes(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let counts = Dictionary(uniqueKeysWithValues: WODType.allCases.map { ($0, 12) })
        let renderer = ImageRenderer(content: WODTypeCard(counts: counts)
            .padding(16).frame(width: 393)
            .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
            .background(SlashWODColor.background.color(for: scheme))
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
        let image = try #require(renderer.cgImage)
        #expect(image.width == 393)
        #expect(image.height > 200)
        #if os(macOS)
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: "/private/tmp/slashwod-044-\(scheme)-\(size).png"))
        #endif
    }
}
