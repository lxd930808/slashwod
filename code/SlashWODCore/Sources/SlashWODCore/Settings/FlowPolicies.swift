import Foundation

/// 系统写出回调是成功的唯一来源；生成数据、打开面板、取消都不算导出。
public struct BackupExportProgress: Equatable, Sendable {
    public enum State: Equatable, Sendable { case idle, choosingDestination, saved(URL), failed }
    public private(set) var state: State = .idle
    public init() {}
    public mutating func prepared() { state = .choosingDestination }
    public mutating func cancelled() { state = .idle }
    public mutating func completed(_ result: Result<URL, any Error>) {
        guard state == .choosingDestination else { return }
        switch result {
        case .success(let url): state = .saved(url)
        case .failure(let error): state = (error as NSError).code == NSUserCancelledError ? .idle : .failed
        }
    }
}

/// 面板只管理年月草稿；不持有仓储或同意服务，取消即丢弃此值。
public struct BirthMonthSelection: Equatable, Sendable {
    public var year: Int?
    public var month: Int?
    public init(_ value: YearMonth?) { year = value?.year; month = value?.month }
    public init(draftText: String) {
        let parts = draftText.split(separator: "-", omittingEmptySubsequences: false)
        year = parts.count == 2 ? Int(parts[0]) : nil
        month = parts.count == 2 ? Int(parts[1]) : nil
    }
    public var value: YearMonth? {
        guard let year, let month else { return nil }
        return try? YearMonth(year: year, month: month)
    }
    public var draftText: String? { value.map { String(format: "%04d-%02d", $0.year, $0.month) } }
}

public enum TrainingDeletionText {
    public static let confirmation = "同时删除健康训练条目。确认后删除 SlashWOD 中的这次记录，并删除可准确关联、由 SlashWOD 写入 Apple「健康」的对应训练条目。这次训练将从月历和汇总中移除，已单独确认的能力保留。若健康删除未完成，App 记录仍会先移除，可到设置的「健康删除待处理」继续重试。不会按时间重叠删除其他记录；底层心率与能量样本的处理范围仍待核查。"
    public static func healthResult(_ status: HealthDeletionStatus) -> String {
        switch status {
        case .deleted: "对应健康训练条目已确认删除"
        case .notApplicable: "无对应健康条目需要删除"
        case .retryPending: "健康删除未完成，可稍后重试"
        case .awaitingConfirmation: "健康删除未确认，稍后重试核对"
        }
    }
}
