#if os(iOS) || os(macOS)
import Foundation
import Vision

/// 独立于 LLM 的设备识别。不同照片/不同文本位置身份不同，绝不按动作名称合并。
/// OCR 结果仍是待核对来源；只保留存在歧义的备选文字。
public actor CaptureTextRecognition: CaptureImageOCR {
    public init() {}


    public func recognize(_ images: [(ImageID, Data)], progress: @Sendable (Int) async -> Void) async throws -> [WorkoutSource] {
        var sources: [WorkoutSource] = []
        var identicalImages: [Data: String] = [:]
        for (index, image) in images.enumerated() {
            let (imageID, data) = image
            try Task.checkCancellation()
            let imageOccurrence = identicalImages[data] ?? imageID.rawValue.uuidString
            identicalImages[data] = imageOccurrence
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(data: data).perform([request])
            for (index, observation) in (request.results ?? []).enumerated() {
                let occurrence = "\(imageOccurrence):\(index)"
                let candidates = CaptureOCRSelection.selectCandidates(observation.topCandidates(3).map {
                    .init(text: $0.string, confidence: $0.confidence)
                })
                for text in candidates {
                    sources.append(WorkoutSource(id: UUID().uuidString, occurrence: occurrence,
                        text: text, unitStatus: .unspecified))
                }
            }
            try Task.checkCancellation()
            await progress(index + 1)
        }
        guard !sources.isEmpty else { throw AIGatewayFailure.invalidInput }
        return sources
    }
}

#endif
