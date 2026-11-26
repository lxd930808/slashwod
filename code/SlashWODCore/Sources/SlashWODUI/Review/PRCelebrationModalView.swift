import SlashWODCore
import SwiftUI
#if os(iOS)
import CoreTransferable
import UniformTypeIdentifiers
import UIKit
#endif

public extension EnvironmentValues {
    @Entry var completionAbilitiesDidChange: (@MainActor () -> Void)? = nil
}

public struct PRCelebrationModalView: View {
    @Environment(\.completionAbilitiesDidChange) private var abilitiesDidChange
    @State private var synced: Bool
    @State private var issue: String?
    #if os(iOS)
    @State private var poster: PRPosterImage?
    #endif
    private let highlights: [PRHighlight]
    private let onSync: () throws -> Bool
    private let onDone: () -> Void

    public init(highlights: [PRHighlight], synced: Bool, onSync: @escaping () throws -> Bool, onDone: @escaping () -> Void) {
        self.highlights = highlights
        _synced = State(initialValue: synced)
        self.onSync = onSync
        self.onDone = onDone
    }

    public var body: some View {
        ReviewPage(topPadding: 24) {
            VStack(spacing: 14) {
                Image(systemName: "trophy.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(SlashWODColor.attention.color(for: .dark))
                    .accessibilityHidden(true)
                Text("刷新个人纪录").font(.largeTitle.bold())
            }.frame(maxWidth: .infinity)
            ForEach(highlights) { PRResultCard(highlight: $0) }
            if highlights.contains(where: { $0.strengthPerformance != nil }) {
                if synced {
                    Label("能力档案已达到本次成绩", systemImage: "checkmark.circle")
                        .foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
                } else {
                    Button("一键写入能力档案", action: sync).buttonStyle(DesignButtonStyle())
                }
            }
            #if os(iOS)
            if let poster, let preview = UIImage(data: poster.data) {
                Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 320)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("PR 打卡海报预览")
                ShareLink(item: poster, preview: SharePreview("PR 打卡海报", image: Image(uiImage: preview))) {
                    Label("分享 PR 打卡海报", systemImage: "square.and.arrow.up")
                }.buttonStyle(DesignButtonStyle(primary: false))
            } else {
                Button("生成 PR 打卡海报", systemImage: "photo", action: generatePoster)
                    .buttonStyle(DesignButtonStyle(primary: false))
            }
            #endif
            if let issue { ReviewNotice(issue) }
            Button("返回训练详情", action: onDone).buttonStyle(DesignButtonStyle(primary: false))
        }
        .environment(\.colorScheme, .dark)
    }

    private func sync() {
        do {
            if try onSync() { abilitiesDidChange?() }
            synced = true
            issue = nil
        } catch {
            issue = "能力档案未能更新，请重试。"
        }
    }

    #if os(iOS)
    private func generatePoster() {
        let width: CGFloat = 360
        let height: CGFloat = 640
        let content = VStack(alignment: .leading, spacing: 18) {
            Text("SlashWOD").font(.headline.bold())
            Spacer(minLength: 16)
            Image(systemName: "trophy.fill").font(.largeTitle)
            Text("刷新个人纪录").font(.largeTitle.bold())
            ForEach(highlights.prefix(3)) { PRResultCard(highlight: $0) }
            if highlights.count > 3 { Text("另有 \(highlights.count - 3) 项新纪录").font(.footnote) }
            Spacer(minLength: 10)
        }
        .padding(24).frame(width: width, height: height, alignment: .leading)
        .foregroundStyle(SlashWODColor.attention.color(for: .dark))
        .background(SlashWODColor.background.color(for: .dark))
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3
        guard let image = renderer.uiImage, let data = image.pngData() else {
            issue = "海报暂未生成，请重试。"
            return
        }
        issue = nil
        poster = PRPosterImage(data: data)
    }
    #endif
}

private struct PRResultCard: View {
    let highlight: PRHighlight

    var body: some View {
        ReviewCard {
            HStack(alignment: .firstTextBaseline) {
                Text(highlight.title).font(.headline)
                Spacer()
                if let delta = highlight.deltaText {
                    Text(delta).font(.subheadline.bold())
                        .foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
                }
            }
            Text(highlight.newBest).font(.title2.bold())
                .foregroundStyle(SlashWODColor.attention.color(for: .dark))
            if let previous = highlight.previousBest {
                Text("原纪录 \(previous)").font(.subheadline)
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: .dark))
            }
        }.foregroundStyle(SlashWODColor.textPrimary.color(for: .dark))
    }
}

#if os(iOS)
private struct PRPosterImage: Transferable, Sendable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
    }
}
#endif
