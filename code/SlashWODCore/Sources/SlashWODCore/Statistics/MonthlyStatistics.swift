import Foundation

extension TrainingStatistics {
    /// 输入为 App 保留的记录；T05／T16 应先排除已删身份。
    /// 相同身份相同内容去重；冲突不自动挑最新，交持久化层处理。
    public static func monthly(records: [TrainingRecord], month: YearMonth,
                               calendar: Calendar) throws -> MonthlyStatistics {
        // T02 CalendarDay／YearMonth 是公历值，不能把其他历法的数字误写进去。
        guard calendar.identifier == .gregorian else { throw StatisticsError.unsupportedCalendar }
        var unique: [SessionID: TrainingRecord] = [:]
        var byDay: [CalendarDay: [TrainingRecord]] = [:]
        var confirmed: [TrainingRecord] = []
        var confirmedDays: Set<CalendarDay> = []
        var undecided: [SessionID] = []
        for record in records {
            if let previous = unique[record.id] {
                guard previous == record else { throw StatisticsError.conflictingRecords(record.id) }
                continue
            }
            unique[record.id] = record
            let day = try record.attributionDay(in: calendar)
            guard day.year == month.year && day.month == month.month else { continue }
            byDay[day, default: []].append(record)
            guard !record.segments.isEmpty else {
                undecided.append(record.id)
                continue
            }
            confirmed.append(record)
            confirmedDays.insert(day)
        }

        var wodTypeCounts: [WODType: Int] = [:]
        var seconds: TimeInterval = 0
        var energy: Decimal?
        var energyCompleteness: EnergyCompleteness = .complete
        var includesInterruptions = false
        var incomplete = false
        for record in confirmed {
            if let type = WODType.identify(in: record.startSnapshot.content.wod.text) {
                wodTypeCounts[type, default: 0] += 1
            }
            includesInterruptions = includesInterruptions || record.conclusion.isInterrupted
            for segment in record.segments {
                seconds += segment.totalDuration(excluding: record.pauses)
                guard seconds.isFinite else { throw StatisticsError.numericOverflow }
            }
            let summary = try activeEnergy(for: record)
            if case .available(let estimate) = summary, let value = estimate.kilocalories {
                energy = try add(energy, value)
            }
            if summary.isDataIncomplete {
                energyCompleteness = .missingSamples
            } else if summary.completeness == .cannotSeparateActivePauses && energyCompleteness == .complete {
                energyCompleteness = .cannotSeparateActivePauses
            }
            let heart = try heartRate(for: record)
            incomplete = incomplete || record.conclusion.isInterrupted || heart.completeness == .incomplete
                || summary.isDataIncomplete
        }
        let totals = MonthlyTotals(trainingDays: confirmedDays.count, trainingCount: confirmed.count,
            duration: confirmed.isEmpty ? .noData : .available(seconds: seconds,
                completeness: includesInterruptions ? .incomplete : .complete),
            activeEnergy: try energyResult(sum: energy, completeness: energyCompleteness),
            includesInterruptions: includesInterruptions,
            completeness: incomplete || confirmed.isEmpty ? .incomplete : .complete)
        return MonthlyStatistics(recordsByDay: byDay, summary: undecided.isEmpty ? .available(totals)
            : .countingPolicyRequired(recordIDs: undecided, confirmedRecordsOnly: totals),
            wodTypeCounts: wodTypeCounts)
    }
}
