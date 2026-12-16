#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI
#if os(iOS)
import Photos
import PhotosUI
import UIKit
#endif

public struct SocialShareStudioView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case poster = "9:16 海报"
        case sticker = "透明贴纸"
        case photo = "实拍叠图"
        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var mode: Mode
    @State private var theme: PosterTheme = .dark
    @State private var options = StickerOptions()
    @State private var position: StickerPosition = .bottom
    @State private var photo: StickerPhotoSource = .demo(light: false)
    @State private var status: String?
    #if os(iOS)
    @State private var photoItem: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var saving = false
    @State private var shareFile: ShareFile?
    @State private var shareDirectory: URL?
    #endif
    private let artwork: ShareArtworkData

    public init(record: TrainingRecord) { self.init(record: record, mode: .poster) }

    init(record: TrainingRecord, mode: Mode) {
        artwork = ShareArtworkData(record: record)
        _mode = State(initialValue: mode)
    }

    public var body: some View {
        ReviewPage(topPadding: 8) { studioContent }
            .navigationTitle("运动打卡")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: photoItem) { await loadPhoto(photoItem) }
            .sheet(item: $shareFile, onDismiss: removeShareDirectory) { file in
                StudioActivitySheet(url: file.url)
            }
            #endif
    }

    var studioContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("打卡样式", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            preview
            ReviewCard {
                V3SectionTitle("分享内容")
                switch mode {
                case .poster:
                    Picker("海报主题", selection: $theme) {
                        ForEach(PosterTheme.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                case .sticker, .photo:
                    if mode == .photo { photoControls }
                    Picker("贴纸样式", selection: $options.style) {
                        ForEach(StickerStyle.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    Toggle("PR 金标", isOn: $options.showPR).disabled(artwork.highlight == nil)
                }
                if artwork.hasHeartRate {
                    Toggle("心率轨迹、峰值与负荷", isOn: $options.showHeartRate)
                }
                if artwork.venue != nil { Toggle("场馆水印", isOn: $options.showVenue) }
            }
            #if os(iOS)
            exportButtons
            #endif
            if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
        }
        .onChange(of: mode) { _, _ in status = nil }
    }

    @ViewBuilder private var preview: some View {
        switch mode {
        case .poster:
            ShareArtworkPreview(size: WorkoutPosterArtwork.size) {
                WorkoutPosterArtwork(data: artwork, theme: theme, showVenue: options.showVenue, showHeartRate: options.showHeartRate)
            }
            .accessibilityLabel("9 比 16 打卡海报预览")
        case .sticker:
            ShareArtworkPreview(size: WorkoutStickerArtwork.size) {
                WorkoutStickerArtwork(data: artwork, options: options)
                    .background { TransparencyGrid(scheme: scheme) }
            }
            .accessibilityLabel("透明贴纸预览")
        case .photo:
            ShareArtworkPreview(size: photo.size) {
                StickerPhotoArtwork(data: artwork, options: options, position: position, source: photo)
            }
            .accessibilityLabel("照片与训练数据贴纸的合成预览")
        }
    }

    private var photoControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(iOS)
            PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                Label("选择训练照片", systemImage: "photo.on.rectangle")
            }.buttonStyle(DesignButtonStyle(primary: false))
            if loadingPhoto { ProgressView("正在载入照片") }
            #endif
            AdaptiveRow(spacing: 8) {
                Button("亮色示例", systemImage: "sun.max") { useDemo(light: true) }
                Button("暗色示例", systemImage: "moon") { useDemo(light: false) }
            }.font(.subheadline)
            Picker("贴纸位置", selection: $position) {
                ForEach(StickerPosition.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if photo.isDemo {
                Text("当前为示例底图，选择照片后可保存合成。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func useDemo(light: Bool) {
        #if os(iOS)
        photoItem = nil
        loadingPhoto = false
        #endif
        photo = .demo(light: light)
        status = nil
    }

    #if os(iOS)
    @ViewBuilder private var exportButtons: some View {
        switch mode {
        case .poster:
            Button("保存海报到相册", systemImage: "arrow.down.to.line") { save(.poster) }
                .buttonStyle(DesignButtonStyle()).disabled(saving)
            Button("分享海报", systemImage: "square.and.arrow.up") { share(.poster) }
                .buttonStyle(DesignButtonStyle(primary: false))
        case .sticker:
            Button("保存透明 PNG 到相册", systemImage: "arrow.down.to.line") { save(.sticker) }
                .buttonStyle(DesignButtonStyle()).disabled(saving)
            Button("分享透明 PNG 贴纸", systemImage: "square.and.arrow.up") { share(.sticker) }
                .buttonStyle(DesignButtonStyle(primary: false))
        case .photo:
            Button("保存合成打卡照片", systemImage: "arrow.down.to.line") { save(.photo) }
                .buttonStyle(DesignButtonStyle()).disabled(photo.isDemo || loadingPhoto || saving)
            Button("仅导出透明 PNG 贴纸", systemImage: "square.and.arrow.up") { share(.sticker) }
                .buttonStyle(DesignButtonStyle(primary: false))
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        loadingPhoto = true
        status = nil
        do {
            guard let bytes = try await item.loadTransferable(type: Data.self) else { throw CaptureError.invalidImage }
            let jpeg = try await Task.detached(priority: .userInitiated) {
                try WhiteboardImage.jpeg(from: bytes, maximumEdge: 2560, quality: 0.9)
            }.value
            guard !Task.isCancelled, photoItem == item else { return }
            guard let image = UIImage(data: jpeg), image.size.width > 0, image.size.height > 0 else {
                throw CaptureError.invalidImage
            }
            photo = .photo(Image(uiImage: image), aspectRatio: image.size.width / image.size.height)
        } catch {
            guard !Task.isCancelled, photoItem == item else { return }
            status = "照片未能载入，请重新选择。"
            photoItem = nil
        }
        loadingPhoto = false
    }

    private func exportBytes(_ mode: Mode) -> Data? {
        let image: CGImage? = switch mode {
        case .poster: PosterAndStickerRenderer.poster(artwork, theme: theme, showVenue: options.showVenue, showHeartRate: options.showHeartRate)
        case .sticker: PosterAndStickerRenderer.sticker(artwork, options: options)
        case .photo: PosterAndStickerRenderer.composite(artwork, options: options, position: position, source: photo)
        }
        return image.flatMap { PosterAndStickerRenderer.pngData($0) }
    }

    private func save(_ mode: Mode) {
        guard !saving else { return }
        guard let data = exportBytes(mode) else {
            status = "图片生成失败，请重试。"
            return
        }
        saving = true
        status = "正在保存到相册…"
        Task {
            defer { saving = false }
            guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
                status = "无法写入相册，请在设置中允许添加照片。"
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = mode.filename
                    request.addResource(with: .photo, data: data, options: options)
                }
                status = "已保存到相册"
            } catch { status = "保存失败，请重试。" }
        }
    }

    private func share(_ mode: Mode) {
        guard let data = exportBytes(mode) else {
            status = "图片生成失败，请重试。"
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent(mode.filename)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            shareDirectory = directory
            shareFile = ShareFile(url: url)
            status = nil
        } catch {
            try? FileManager.default.removeItem(at: directory)
            status = "分享文件暂未生成，请重试。"
        }
    }

    private func removeShareDirectory() {
        if let shareDirectory { try? FileManager.default.removeItem(at: shareDirectory) }
        shareDirectory = nil
    }
    #endif
}

private struct ShareArtworkPreview<Artwork: View>: View {
    let size: CGSize
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        let maxHeight: CGFloat = 420
        let ratio = size.width / size.height
        let width = min(size.width, maxHeight * ratio)
        GeometryReader { geometry in
            artwork()
                .environment(\.dynamicTypeSize, .medium)
                .scaleEffect(geometry.size.width / size.width, anchor: .topLeading)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: 22))
        }
        .aspectRatio(ratio, contentMode: .fit)
        .frame(maxWidth: width)
        .frame(maxWidth: .infinity)
    }
}

private struct TransparencyGrid: View {
    let scheme: ColorScheme

    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 12
            for row in 0..<Int(ceil(size.height / cell)) {
                for col in 0..<Int(ceil(size.width / cell)) {
                    let tone: SlashWODColor = (row + col).isMultiple(of: 2) ? .card : .border
                    context.fill(Path(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell)),
                                 with: .color(tone.color(for: scheme)))
                }
            }
        }.accessibilityHidden(true)
    }
}

#if os(iOS)
private extension SocialShareStudioView.Mode {
    var filename: String {
        switch self {
        case .poster: "SlashWOD-Poster.png"
        case .sticker: "SlashWOD-Sticker.png"
        case .photo: "SlashWOD-Workout.png"
        }
    }
}

private struct ShareFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct StudioActivitySheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
#endif
