import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum WhiteboardImage {
    /// 从原始像素读取方向并降采样，避免把全分辨率照片展开到进程内存。
    public static func jpeg(from data: Data, maximumEdge: Int, quality: Double) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumEdge
              ] as CFDictionary) else { throw CaptureError.invalidImage }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CaptureError.invalidImage
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.invalidImage }
        return output as Data
    }
}

public struct WhiteboardThumbnails: Sendable {
    public static let limit = 3
    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func archive(_ data: Data, id: ImageID) throws {
        let bytes = try WhiteboardImage.jpeg(from: data, maximumEdge: 1280, quality: 0.65)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        let original = originalURL(for: id)
        try data.write(to: original, options: options)
        do { try bytes.write(to: url(for: id), options: options) }
        catch {
            try? FileManager.default.removeItem(at: original)
            throw error
        }
    }

    public func image(_ id: ImageID) throws -> Data { try Data(contentsOf: url(for: id)) }

    public func originalImage(_ id: ImageID) throws -> Data {
        do { return try Data(contentsOf: originalURL(for: id)) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return try image(id)
        }
    }

    public func remove(_ id: ImageID) throws {
        var failure: (any Error)?
        for file in [originalURL(for: id), url(for: id)] {
            do { try FileManager.default.removeItem(at: file) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {}
            catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    private func originalURL(for id: ImageID) -> URL {
        directory.appendingPathComponent(id.rawValue.uuidString + ".original")
    }

    private func url(for id: ImageID) -> URL {
        directory.appendingPathComponent(id.rawValue.uuidString + ".jpg")
    }
}
