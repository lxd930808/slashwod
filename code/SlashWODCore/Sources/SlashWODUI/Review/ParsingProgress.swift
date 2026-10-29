import Foundation

/// 只描述已发生的工作，不推算 AI 百分比，也不负责保存或发送请求。
public struct ParsingProgress: Equatable, Sendable {
    public enum Step: Int, CaseIterable, Sendable {
        case recognition, organizing, result
        public var title: String {
            switch self {
            case .recognition: "识别图片中的文字"
            case .organizing: "AI 按三个分类整理"
            case .result: "生成待核对结果"
            }
        }
    }
    public enum State: Equatable, Sendable {
        case waiting, running, completed, failed(String)
        public var description: String {
            switch self {
            case .waiting: "未开始"
            case .running: "进行中"
            case .completed: "已完成"
            case .failed(let reason): "失败，\(reason)"
            }
        }
    }
    public let imageCount: Int
    public private(set) var recognizedCount = 0
    public private(set) var aiStartedAt: Date?
    private var states: [State] = [.running, .waiting, .waiting]
    public init(imageCount: Int) { self.imageCount = max(0, imageCount) }
    public func state(_ step: Step) -> State { states[step.rawValue] }
    public var isComplete: Bool { states.allSatisfy { $0 == .completed } }
    public var hasFailure: Bool { states.contains { if case .failed = $0 { true } else { false } } }
    public var canReuseRecognition: Bool { state(.recognition) == .completed && hasFailure }
    public mutating func recognized(_ count: Int) {
        recognizedCount = min(imageCount, max(recognizedCount, count))
    }
    public mutating func beginAI(at date: Date) {
        recognizedCount = imageCount
        states = [.completed, .running, .waiting]
        aiStartedAt = date
    }
    public mutating func fail(_ step: Step, reason: String) {
        for earlier in Step.allCases where earlier.rawValue < step.rawValue { states[earlier.rawValue] = .completed }
        states[step.rawValue] = .failed(reason)
    }
    /// CaptureCoordinator 目前用此明确文案报告落盘失败；只映射展示，不改变错误处理。
    public mutating func receiveFailure(_ reason: String) {
        fail(reason == Self.resultSaveFailure ? .result : .organizing, reason: reason)
    }
    public static let resultSaveFailure = "解析结果未能保存，原草稿仍在，请重试。"
    public mutating func complete() { states = [.completed, .completed, .completed] }
    public func detail(_ step: Step, at date: Date) -> String? {
        if case .failed(let reason) = state(step) { return reason }
        switch step {
        case .recognition:
            return state(step) == .completed ? "\(imageCount) 张已识别" : "第 \(min(recognizedCount + 1, imageCount)) / \(imageCount) 张"
        case .organizing:
            guard state(step) == .running, let aiStartedAt else { return nil }
            let seconds = Int(max(0, date.timeIntervalSince(aiStartedAt)))
            return "已用时 \(seconds / 60):\(String(format: "%02d", seconds % 60))"
        case .result: return nil
        }
    }
    public func accessibilityLabel(_ step: Step, at date: Date) -> String {
        let detail = step == .recognition && state(step) == .running
            ? "第 \(min(recognizedCount + 1, imageCount)) 张，共 \(imageCount) 张"
            : detail(step, at: date)
        return [step.title, state(step).description, detail].compactMap { $0 }.joined(separator: "，")
    }
}
