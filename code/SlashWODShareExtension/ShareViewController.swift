import SlashWODCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let child = UIHostingController(rootView: ShareImportView(
            load: { [weak self] in
                guard let self else { throw CaptureError.invalidMode }
                return try await self.readShare()
            }, cancel: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }, complete: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }))
        addChild(child)
        view.addSubview(child.view)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        child.didMove(toParent: self)
    }

    private func readShare() async throws -> ShareImportContent {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        var text: [String] = []
        var originals: [(ImageID, Data)] = []
        var images: [SharedCourseEntry.Image] = []
        for item in items {
            var hasText = false
            for provider in item.attachments ?? [] {
                try Task.checkCancellation()
                if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
                    guard originals.count < 5 else { throw CaptureError.imageLimit }
                    let image = try await provider.imageData(for: type)
                    originals.append((ImageID(UUID()), image))
                    if images.count < WhiteboardThumbnails.limit {
                        images.append(try .init(data: image))
                    }
                } else if let value = await provider.sharedText(), !value.isEmpty {
                    text.append(value)
                    hasText = true
                }
            }
            if !hasText, let value = item.attributedContentText?.string, !value.isEmpty { text.append(value) }
        }
        var hasImageRecognition = false
        if !originals.isEmpty, let recognized = try? await CaptureTextRecognition().recognize(originals, progress: { _ in }) {
            var seen: Set<String> = []
            let lines = recognized.filter { seen.insert($0.occurrence).inserted }.map(\.text)
            text.append(lines.joined(separator: "\n"))
            hasImageRecognition = !lines.isEmpty
        }
        let joined = text.joined(separator: "\n")
        guard !joined.isEmpty || !images.isEmpty else { throw CaptureError.emptyContent }
        return ShareImportContent(text: joined, images: images, hasImageRecognition: hasImageRecognition)
    }
}

@MainActor private extension NSItemProvider {
    func imageData(for type: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    guard let url else { throw error ?? CaptureError.invalidImage }
                    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                    continuation.resume(returning: try WhiteboardImage.jpeg(from: bytes, maximumEdge: 2048, quality: 0.82))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func sharedText() async -> String? {
        let types = registeredTypeIdentifiers.filter { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .plainText) || type == .text
        }
        for type in types {
            let value: String? = await withCheckedContinuation { continuation in
                loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                    switch item {
                    case let text as String: continuation.resume(returning: text)
                    case let text as NSAttributedString: continuation.resume(returning: text.string)
                    case let bytes as Data: continuation.resume(returning: Self.decodeText(bytes))
                    case let url as URL where url.isFileURL:
                        let bytes = try? Data(contentsOf: url, options: .mappedIfSafe)
                        continuation.resume(returning: bytes.flatMap(Self.decodeText))
                    default: continuation.resume(returning: nil)
                    }
                }
            }
            if let value { return value }
        }
        guard canLoadObject(ofClass: NSString.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: NSString.self) { value, _ in
                continuation.resume(returning: (value as? NSString).map { $0 as String })
            }
        }
    }

    nonisolated private static func decodeText(_ bytes: Data) -> String? {
        guard bytes.count <= 240_000 else { return nil }
        return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .utf16)
    }
}
