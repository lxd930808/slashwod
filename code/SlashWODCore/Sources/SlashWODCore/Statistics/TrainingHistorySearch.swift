import Foundation

public enum TrainingHistorySearch {
    public static func filter(records: [TrainingRecord], query: String = "", wodType: WODType? = nil,
                              scaling: WorkoutScaling? = nil, prOnly: Bool = false,
                              movementID: MovementID? = nil, catalog: MovementCatalog? = nil) -> [TrainingRecord] {
        let terms = normalized(query).split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == "／" })
            .map(String.init)
        let termMatches: [(SearchText, [CatalogMovement])] = terms.map { term in
            let matcher = SearchText(term)
            let movements = (catalog?.search(term) ?? []).filter { movement in
                // 短简称必须完整匹配，避免把 PC 对应到所有包含这两个字母的动作。
                names(movement).contains { name in
                    term.count <= 3 ? matcher.matches(normalized(name)) : normalized(name).contains(term)
                }
            }
            return (matcher, movements)
        }
        let candidateIDs = Set(termMatches.flatMap { $0.1.map(\.id) }).union(movementID.map { [$0] } ?? [])
        let movementNames = Dictionary(uniqueKeysWithValues: (catalog?.movements ?? [])
            .filter { candidateIDs.contains($0.id) }.map { ($0.id, names($0).map(SearchText.init)) })

        return records.filter { record in
            guard record.localSave == .saved, !prOnly || !record.prHighlights.isEmpty,
                  scaling == nil || record.wodScore?.scaling == scaling,
                  wodType == nil || (scaling != nil
                    ? record.wodScore?.value.wodType == wodType
                    : types(in: record).contains(where: { $0 == wodType })) else { return false }
            guard !termMatches.isEmpty || movementID != nil else { return true }
            let snapshot = record.startSnapshot
            let benchmark = benchmark(in: record, stage: scoreStage(in: record))
            let fields = snapshot.content.effectiveStages.flatMap { [$0.title, $0.text] }
                + [record.notes.strengthAndSkill, record.notes.wod, record.notes.conditioning,
                   benchmark?.name, record.wodScore?.benchmarkID, snapshot.boxReference?.boxName].compactMap { $0 }
                + record.prHighlights.flatMap { [$0.title, $0.newBest] }
            let text = normalized(fields.joined(separator: "\n"))
            let linked = Set((record.strengthLog?.entries.map(\.movement) ?? [])
                + record.prHighlights.compactMap(\.movementID) + (benchmark?.movementIDs ?? []))
            func includes(_ id: MovementID) -> Bool {
                linked.contains(id) || movementNames[id]?.contains { $0.matches(text) } == true
            }
            return (movementID.map(includes) ?? true) && termMatches.allSatisfy { term, movements in
                term.matches(text) || movements.contains { includes($0.id) }
            }
        }.sorted(by: newestFirst)
    }

    public static func wodName(in record: TrainingRecord) -> String? {
        let stage = scoreStage(in: record)
        return benchmark(in: record, stage: stage)?.name ?? stage.map(stageName)
    }

    private static func types(in record: TrainingRecord) -> [WODType] {
        let stageTypes = record.wodStagesForReview.compactMap { stage -> WODType? in
            switch stage.timer?.kind {
            case .amrap: .amrap
            case .forTime: .forTime
            case .emom: .emom
            case .tabata: .tabata
            default: WODType.identify(in: stage.title + "\n" + stage.text)
            }
        }
        return stageTypes + (record.wodScore.map { [$0.value.wodType] } ?? [])
    }

    private static func names(_ movement: CatalogMovement) -> [String] {
        ([movement.chineseName, movement.englishName] + movement.aliases)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private struct SearchText {
        let value: String
        let boundaries: NSRegularExpression?

        init(_ source: String) {
            value = normalized(source)
            let word = value.first?.isNumber == true ? #"[\p{Latin}\p{Nd}]"# : #"\p{Latin}"#
            let startsWithWord = value.prefix(1).range(of: word, options: .regularExpression) != nil
            let endsWithWord = value.suffix(1).range(of: word, options: .regularExpression) != nil
            // 短搜索词和所有拉丁动作别名均按单词匹配。中文名称可嵌在处方行内。
            let pattern = (startsWithWord ? "(?<!\(word))" : "") + NSRegularExpression.escapedPattern(for: value)
                + (endsWithWord ? "(?!\(word))" : "")
            boundaries = startsWithWord || endsWithWord ? try? NSRegularExpression(pattern: pattern) : nil
        }

        func matches(_ text: String) -> Bool {
            if let boundaries { return boundaries.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
            return text.contains(value)
        }
    }

    fileprivate static func newestFirst(_ lhs: TrainingRecord, _ rhs: TrainingRecord) -> Bool {
        if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
        return lhs.id.rawValue.uuidString < rhs.id.rawValue.uuidString
    }

    fileprivate static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    fileprivate static func scoreStage(in record: TrainingRecord) -> WorkoutStage? {
        if let score = record.wodScore { return record.scoredWODStage(for: score) }
        return record.wodStagesForReview.first
    }

    fileprivate static func benchmark(in record: TrainingRecord, stage: WorkoutStage?) -> BenchmarkWOD? {
        if let id = record.wodScore?.benchmarkID {
            return BenchmarkWODCatalog.all.first { $0.id == normalized(id) }
        }
        guard let stage else { return nil }
        let lines = stage.text.split(whereSeparator: \.isNewline).map { normalized(String($0)) }
        let title = normalized(stage.title)
        return BenchmarkWODCatalog.all.first { wod in
            stage.id == "benchmark-\(wod.id)" || title == wod.id || lines.contains(wod.id)
                || lines.contains { $0.hasPrefix("benchmark") && SearchText(wod.id).matches($0) }
        }
    }

    fileprivate static func stageName(_ stage: WorkoutStage) -> String {
        if hasSpecificName(stage) { return stage.title }
        return stage.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? stage.title
    }

    fileprivate static func hasSpecificName(_ stage: WorkoutStage) -> Bool {
        let name = normalized(stage.title)
        guard !name.isEmpty else { return false }
        return name.range(of: #"^(?:wod|metcon|训练|体能|主训练|(?:part|段落|阶段)\s*[a-z0-9]+|[a-z])(?:\s*[·:：–-]?\s*(?:wod|metcon|amrap|for time|emom))?$"#,
                          options: .regularExpression) == nil
            && name.range(of: #"^(?:[0-9]+\s*(?:m|min|分钟|['′])?\s*)?(?:amrap|for\s*time|e[0-9]*mom|tabata)(?:\s*[x×]?\s*[0-9]+\s*(?:m|min|分钟)?)?$"#,
                          options: .regularExpression) == nil
    }
}

public struct WODProgressionSeries: Identifiable, Equatable, Sendable {
    public struct Point: Identifiable, Equatable, Sendable {
        public let id: SessionID
        public let date: Date
        public let score: WODScore
        /// 完赛计时使用实际秒数。轮次／重量使用可比较结果的名次，避免凭空假设每轮次数。
        public let chartValue: Double
    }

    public enum Metric: Hashable, Sendable {
        case seconds, amrap(minutes: Int?), capped(seconds: Int), emom(total: Int, interval: Int?, weighted: Bool)
    }

    public let id: String
    public let name: String
    public let scaling: WorkoutScaling
    public let metric: Metric
    public let points: [Point]
    public let improvementText: String
    public let improved: Bool?

    /// 用搜索命中确定显示哪些课表，以同组的完整历史计算变化。
    public static func aggregate(records: [TrainingRecord], matching recordIDs: Set<SessionID>? = nil) -> [Self] {
        if recordIDs?.isEmpty == true { return [] }
        struct Entry {
            let record: TrainingRecord
            let score: WODScore
            let name: String
            let metric: Metric
        }
        struct Group: Hashable {
            let workout: String
            let scaling: WorkoutScaling
            let metric: Metric
        }
        var groups: [Group: [Entry]] = [:]
        for record in records where record.localSave == .saved {
            guard let score = record.wodScore, score.value.isValid else { continue }
            let stage = TrainingHistorySearch.scoreStage(in: record)
            let benchmark = TrainingHistorySearch.benchmark(in: record, stage: stage)
            let workout: String
            let name: String
            if let identifier = benchmark?.id ?? score.benchmarkID, !identifier.isEmpty {
                workout = "benchmark:" + TrainingHistorySearch.normalized(identifier)
                name = benchmark?.name ?? stage.map(TrainingHistorySearch.stageName) ?? identifier
            } else if let stage {
                name = TrainingHistorySearch.stageName(stage)
                if TrainingHistorySearch.hasSpecificName(stage) {
                    workout = "name:" + TrainingHistorySearch.normalized(name)
                } else {
                    workout = "course:" + TrainingHistorySearch.normalized(stage.text)
                }
            } else { continue }
            let timer = stage?.timer ?? benchmark?.timer ?? stage.flatMap { StageTimerSpec.infer(from: $0.text) }
            let metric = score.value.metric(timer: timer)
            let group = Group(workout: workout, scaling: score.scaling, metric: metric)
            groups[group, default: []].append(Entry(record: record, score: score, name: name, metric: metric))
        }
        return groups.compactMap { group, values -> Self? in
            guard values.count >= 2, recordIDs.map({ ids in values.contains { ids.contains($0.record.id) } }) ?? true else {
                return nil
            }
            let ordered = values.sorted { TrainingHistorySearch.newestFirst($1.record, $0.record) }
            let first = ordered[0], last = ordered[ordered.count - 1]
            let ranks = Dictionary(uniqueKeysWithValues: Set(ordered.map { $0.score.value.rank })
                .sorted().enumerated().map { ($0.element, Double($0.offset + 1)) })
            let points = ordered.map { entry in
                let score = entry.score
                let value: Double
                if case .forTime(let seconds) = score.value { value = Double(seconds) }
                else if case .timeCapped(_, let reps, _) = score.value { value = Double(reps) }
                else { value = ranks[score.value.rank, default: 1] }
                return Point(id: entry.record.id, date: entry.record.startedAt, score: score, chartValue: value)
            }
            let earlier = first.score.value
            let latest = last.score.value
            let improved = latest.rank == earlier.rank ? nil : latest.rank > earlier.rank
            return Self(id: "\(group.workout)|\(group.scaling.rawValue)|\(group.metric)", name: last.name,
                scaling: group.scaling, metric: last.metric, points: points,
                improvementText: latest.change(from: earlier), improved: improved)
        }.sorted {
            if $0.points.last?.date != $1.points.last?.date {
                return ($0.points.last?.date ?? .distantPast) > ($1.points.last?.date ?? .distantPast)
            }
            return $0.id < $1.id
        }
    }
}

private struct ScoreRank: Comparable, Hashable {
    let primary: Int
    let secondary: Decimal
    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.primary, lhs.secondary) < (rhs.primary, rhs.secondary)
    }
}

private extension WODScoreValue {
    var wodType: WODType {
        switch self {
        case .amrap: .amrap
        case .forTime, .timeCapped: .forTime
        case .emom: .emom
        }
    }

    func metric(timer: StageTimerSpec?) -> WODProgressionSeries.Metric {
        switch self {
        case .forTime: .seconds
        case .amrap:
            if case .amrap(let minutes) = timer { .amrap(minutes: minutes) }
            else { .amrap(minutes: nil) }
        case .timeCapped(let cap, _, _): .capped(seconds: cap)
        case .emom(_, let total, let weight):
            if case .emom(let interval, _) = timer { .emom(total: total, interval: interval, weighted: weight != nil) }
            else { .emom(total: total, interval: nil, weighted: weight != nil) }
        }
    }

    var rank: ScoreRank {
        switch self {
        case .forTime(let seconds): .init(primary: -seconds, secondary: 0)
        case .amrap(let rounds, let reps): .init(primary: rounds, secondary: Decimal(reps))
        case .timeCapped(_, let reps, _): .init(primary: reps, secondary: 0)
        case .emom(let rounds, _, let weight): .init(primary: rounds, secondary: weight ?? 0)
        }
    }

    func change(from earlier: Self) -> String {
        func signed(_ value: Int) -> String { value > 0 ? "+\(value)" : String(value) }
        switch (self, earlier) {
        case (.forTime(let seconds), .forTime(let before)):
            let delta = seconds - before
            guard delta != 0 else { return "持平" }
            let duration = abs(delta)
            let minutes = duration >= 60 ? "\(duration / 60)m" : ""
            return (delta < 0 ? "-" : "+") + minutes + "\(duration % 60)s"
        case (.amrap(let rounds, let reps), .amrap(let oldRounds, let oldReps)):
            let roundDelta = rounds - oldRounds, repDelta = reps - oldReps
            let roundText = roundDelta == 0 ? nil : "\(signed(roundDelta)) 轮"
            let repText = repDelta == 0 ? nil : "\(roundDelta.signum() == repDelta.signum() ? String(abs(repDelta)) : signed(repDelta)) 次"
            let parts = [roundText, repText].compactMap { $0 }
            return parts.isEmpty ? "持平" : parts.joined(separator: " ")
        case (.timeCapped(_, let reps, _), .timeCapped(_, let oldReps, _)):
            return reps == oldReps ? "持平" : "\(signed(reps - oldReps)) 次"
        case (.emom(let rounds, _, let weight), .emom(let oldRounds, _, let oldWeight)):
            if rounds != oldRounds { return "\(signed(rounds - oldRounds)) 轮" }
            if let weight, let oldWeight, weight != oldWeight {
                let delta = weight - oldWeight
                return (delta > 0 ? "+" : "") + "\(delta) kg"
            }
            return "持平"
        default: return "暂无可比成绩"
        }
    }
}
