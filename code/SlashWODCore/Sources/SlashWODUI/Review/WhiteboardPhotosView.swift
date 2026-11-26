#if os(iOS)
import SlashWODCore
import SwiftUI
import UIKit

public extension EnvironmentValues {
    @Entry var whiteboardThumbnails: WhiteboardThumbnails? = nil
}

public struct WhiteboardPhotosView: View {
    private struct Photo: Identifiable {
        let id: ImageID
        let image: UIImage
    }

    let ids: [ImageID]
    @Environment(\.whiteboardThumbnails) private var store
    @State private var preview: Photo?
    @State private var previewFailed = false

    public init(ids: [ImageID]) { self.ids = ids }

    public var body: some View {
        if !ids.isEmpty {
            let photos = ids.compactMap { id -> Photo? in
                guard let data = try? store?.image(id), let image = UIImage(data: data) else { return nil }
                return Photo(id: id, image: image)
            }
            ReviewCard {
                DesignSectionTitle("白板原图 · \(ids.count) 张")
                if photos.count < ids.count {
                    Text("部分白板照片在本机不可用").font(.footnote).foregroundStyle(.secondary)
                }
                if !photos.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) {
                            ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                                Button {
                                    guard let data = try? store?.originalImage(photo.id), let original = UIImage(data: data) else {
                                        previewFailed = true
                                        return
                                    }
                                    preview = Photo(id: photo.id, image: original)
                                } label: {
                                    Image(uiImage: photo.image).resizable().scaledToFill()
                                        .frame(width: 110, height: 82)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .overlay(alignment: .bottomTrailing) {
                                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                                .font(.caption.bold()).padding(6)
                                                .foregroundStyle(SlashWODColor.watchText.color(for: .dark))
                                                .background(SlashWODColor.watchBackground.color(for: .dark).opacity(0.65), in: Circle())
                                                .padding(5)
                                        }
                                }.buttonStyle(.plain).accessibilityLabel("查看第 \(index + 1) 张白板原图")
                            }
                        }
                    }.scrollIndicators(.hidden)
                }
            }
            .fullScreenCover(item: $preview) { photo in
                NavigationStack {
                    GeometryReader { geometry in
                        ZoomableWhiteboardImage(image: photo.image, size: geometry.size)
                    }
                    .background(SlashWODColor.watchBackground.color(for: .dark))
                    .navigationTitle("白板原图")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { preview = nil } } }
                }.preferredColorScheme(.dark)
            }
            .alert("无法打开白板原图", isPresented: $previewFailed) {
                Button("知道了", role: .cancel) {}
            }
        }
    }
}

private struct ZoomableWhiteboardImage: View {
    let image: UIImage
    let size: CGSize
    @State private var zoom: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        let scale = adjustedZoom(magnification)
        ScrollView([.horizontal, .vertical]) {
            Image(uiImage: image).resizable().scaledToFit()
                .frame(width: size.width * scale, height: size.height * scale)
                .onTapGesture(count: 2, perform: toggleZoom)
                .accessibilityLabel("白板原图")
        }
        .defaultScrollAnchor(.center, for: .sizeChanges)
        .simultaneousGesture(MagnifyGesture()
            .updating($magnification) { value, state, _ in state = value.magnification }
            .onEnded { value in zoom = adjustedZoom(value.magnification) })
        .safeAreaInset(edge: .bottom) {
            Button(zoom > 1 ? "还原大小" : "放大", action: toggleZoom)
                .buttonStyle(DesignButtonStyle(primary: false)).padding()
        }
    }

    private func adjustedZoom(_ value: CGFloat) -> CGFloat { min(5, max(1, zoom * value)) }
    private func toggleZoom() { zoom = zoom > 1 ? 1 : 2 }
}
#endif
