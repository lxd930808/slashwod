public struct OCRLineCandidate: Equatable, Sendable {
    public let text: String
    public let confidence: Float

    public init(text: String, confidence: Float) {
        self.text = text
        self.confidence = confidence
    }
}

public enum CaptureOCRSelection {
    public static func selectCandidates(_ raw: [OCRLineCandidate]) -> [String] {
        var seen = Set<String>()
        let unique = raw.filter { !$0.text.isEmpty && seen.insert($0.text).inserted }
        guard let first = unique.first else { return [] }
        let ambiguous = unique.dropFirst().filter {
            $0.confidence >= 0.30 && (first.confidence < 0.85 || (first.confidence - $0.confidence) < 0.20)
        }
        return [first.text] + ambiguous.prefix(2).map(\.text)
    }
}
