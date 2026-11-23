import SlashWODCore
import Testing

struct CaptureOCRSelectionTests {
    @Test func highConfidenceRejectsDistantAndLowConfidenceAlternates() {
        #expect(CaptureOCRSelection.selectCandidates([
            .init(text: "前蹲 50 kg", confidence: 0.96),
            .init(text: "前蹲 60 kg", confidence: 0.18),
            .init(text: "前蹲 80 kg", confidence: 0.70)
        ]) == ["前蹲 50 kg"])
    }

    @Test func lowOrCloseConfidenceKeepsOnlyPlausibleAlternatesInOrder() {
        #expect(CaptureOCRSelection.selectCandidates([
            .init(text: "前蹲 50 kg", confidence: 0.72),
            .init(text: "前蹲 60 kg", confidence: 0.65),
            .init(text: "前蹲 80 kg", confidence: 0.29)
        ]) == ["前蹲 50 kg", "前蹲 60 kg"])
        #expect(CaptureOCRSelection.selectCandidates([
            .init(text: "A", confidence: 0.94),
            .init(text: "B", confidence: 0.91),
            .init(text: "C", confidence: 0.87),
            .init(text: "D", confidence: 0.81)
        ]) == ["A", "B", "C"])
    }

    @Test func deduplicatesEmptyAndRepeatedText() {
        #expect(CaptureOCRSelection.selectCandidates([]).isEmpty)
        #expect(CaptureOCRSelection.selectCandidates([
            .init(text: "", confidence: 0.98),
            .init(text: "A", confidence: 0.72),
            .init(text: "A", confidence: 0.70),
            .init(text: "B", confidence: 0.65)
        ]) == ["A", "B"])
    }
}
