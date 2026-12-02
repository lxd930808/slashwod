import Foundation

public struct BenchmarkWOD: Identifiable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case girls = "Girls"
        case heroes = "Heroes"
    }

    public let id: String
    public let name: String
    public let category: Category
    public let timer: StageTimerSpec
    public let rxText: String
    public let scaledText: String
    public let movementIDs: [MovementID]

    public func plan(enteredOn: CalendarDay, scheduledDay: CalendarDay, scaling: WorkoutScaling = .rx) throws -> ConfirmedPlan {
        let text = scaling == .rx ? rxText : scaledText
        let stage = WorkoutStage(id: stageID, title: name, partRole: .wod, text: "\(name)\n\(text)", timer: timer, stageKind: .wod)
        let subjects = movementIDs.enumerated().map { index, movement in
            AdviceSubject(id: "\(id)-\(index)", part: .wod, movement: movement, original: text)
        }
        return try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: enteredOn,
            content: .fromStages([stage]), watchSync: .notRequested,
            recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested),
            subjects: scaling == .rx ? subjects : [], scheduledDay: scheduledDay)
    }

    fileprivate var stageID: String { "benchmark-\(id)" }
}

public enum BenchmarkWODCatalog {
    public struct History: Sendable {
        public let records: [TrainingRecord]
        public let bestRx: WODScore?
        public let bestScaled: WODScore?
        public let fastestUnscoredSeconds: Int?

        public var bestSummary: String? {
            if let bestRx { return bestRx.formattedText }
            if let bestScaled { return bestScaled.formattedText }
            guard let seconds = fastestUnscoredSeconds else { return nil }
            return "\(seconds / 60):\(String(format: "%02d", seconds % 60)) · 档位未记录"
        }
    }

    public static func search(_ query: String = "", category: BenchmarkWOD.Category? = nil) -> [BenchmarkWOD] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.filter { wod in
            (category == nil || wod.category == category) &&
            (query.isEmpty || wod.name.localizedCaseInsensitiveContains(query) ||
                wod.rxText.localizedCaseInsensitiveContains(query) || wod.scaledText.localizedCaseInsensitiveContains(query))
        }
    }

    public static func history(for wod: BenchmarkWOD, in records: [TrainingRecord]) -> History {
        let matching = records.filter { record in
            guard record.localSave == .saved else { return false }
            if let id = record.wodScore?.benchmarkID { return id.caseInsensitiveCompare(wod.id) == .orderedSame }
            let stages = record.startSnapshot.content.effectiveStages.filter { !$0.isWarmup && ($0.partRole == .wod || $0.partRole == nil) }
            return stages.contains { stage in
                stage.id == wod.stageID || sameName(stage.title, wod.name) ||
                    stage.text.split(whereSeparator: \.isNewline).contains { sameName(String($0), wod.name) }
            }
        }.sorted { $0.startedAt > $1.startedAt }

        func best(_ scaling: WorkoutScaling) -> WODScore? {
            var best: WODScore?
            for record in matching {
                guard let score = record.wodScore, score.scaling == scaling, valid(score, for: wod.timer) else { continue }
                let standardized = WODScore(value: score.value, scaling: scaling, rpe: score.rpe, benchmarkID: wod.id)
                if best.map({ standardized.isBetter(than: $0) == true }) ?? true { best = standardized }
            }
            return best
        }

        let fastest: Int?
        if wod.timer.kind == .forTime {
            fastest = matching.compactMap { record -> Int? in
                guard record.wodScore == nil, !record.conclusion.isInterrupted, record.endedAt != nil else { return nil }
                let segments = record.segments.filter { $0.part == .wod && $0.kind == .active }
                let duration = segments.duration(of: .active, excluding: record.pauses)
                guard duration >= 1, duration < Double(Int.max) else { return nil }
                return Int(duration.rounded(.down))
            }.min()
        } else {
            fastest = nil
        }
        return History(records: matching, bestRx: best(.rx), bestScaled: best(.scaled), fastestUnscoredSeconds: fastest)
    }

    private static func sameName(_ text: String, _ name: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
    }

    private static func valid(_ score: WODScore, for timer: StageTimerSpec) -> Bool {
        switch (timer, score.value) {
        case (.amrap, .amrap(let rounds, let reps)): rounds >= 0 && reps >= 0
        case (.forTime(let cap), .forTime(let seconds)): seconds > 0 && (cap.map { seconds / 60 < $0 || seconds / 60 == $0 && seconds % 60 == 0 } ?? true)
        case (.forTime(let cap), .timeCapped(let seconds, let reps, _)):
            seconds > 0 && reps >= 0 && (cap.map { seconds % 60 == 0 && seconds / 60 == $0 } ?? true)
        case (.emom(_, let rounds), .emom(let completed, let total, _)): total == rounds && (0...max(0, rounds)).contains(completed)
        default: false
        }
    }

    // CrossFit benchmark prescriptions. Scaled text is an in-app starting point.
    public static let all: [BenchmarkWOD] = [
        wod("Fran", .girls, "21-15-9：火箭推（男 95 / 女 65 lb）＋引体向上",
            "21-15-9：轻杠火箭推＋吊环划船", ["8c602104-36d4-51ab-bf45-11156c689700", "0ce5a091-63c2-5c8a-b6fe-f77bb1830088"]),
        wod("Grace", .girls, "30 次挺举（男 135 / 女 95 lb）",
            "30 次轻杠挺举，保持连贯组次", ["5a5ef85a-7afb-51b2-8192-fdc3b1afdf9f"]),
        wod("Isabel", .girls, "30 次抓举（男 135 / 女 95 lb）",
            "30 次轻杠高抓", ["26886f66-abb7-561e-a73e-24c093041dee"]),
        wod("Cindy", .girls, "每轮 5 引体向上、10 俯卧撑、15 徒手深蹲",
            "每轮 3 吊环划船、6 上斜俯卧撑、9 徒手深蹲",
            ["0ce5a091-63c2-5c8a-b6fe-f77bb1830088", "1c9beb3c-2a2f-520a-80cd-13f06b6ccff2", "02fbe677-ad1f-5057-9610-e9a02200edab"], timer: .amrap(minutes: 20)),
        wod("Murph", .heroes, "跑 1 英里；100 引体向上、200 俯卧撑、300 徒手深蹲（可拆组）；再跑 1 英里。有负重背心时使用男 20 / 女 14 lb。",
            "半程：跑 800 米；50 吊环划船、100 上斜俯卧撑、150 徒手深蹲；再跑 800 米，不穿负重背心。",
            ["4ee156aa-96e6-5ded-a965-7c52b66a47b3", "0ce5a091-63c2-5c8a-b6fe-f77bb1830088", "1c9beb3c-2a2f-520a-80cd-13f06b6ccff2", "02fbe677-ad1f-5057-9610-e9a02200edab"]),
        wod("Annie", .girls, "50-40-30-20-10：双摇跳绳＋仰卧起坐",
            "50-40-30-20-10：单摇跳绳＋仰卧起坐", ["6dfdf4bf-22f0-5c23-9b5a-941b4fec48be", "2f3b0611-17f3-5aea-b867-8a68707ec2f8"]),
        wod("Helen", .girls, "3 轮：跑 400 米、21 壶铃摆动（男 53 / 女 35 lb）、12 引体向上",
            "3 轮：跑 200 米、15 轻壶铃摆动、9 吊环划船",
            ["4ee156aa-96e6-5ded-a965-7c52b66a47b3", "86ece3d4-4746-59cb-bcf2-3a2d50682388", "0ce5a091-63c2-5c8a-b6fe-f77bb1830088"]),
        wod("DT", .heroes, "5 轮：12 硬拉、9 悬垂高翻、6 借力挺（男 155 / 女 105 lb）",
            "5 轮同组次，改用可连续完成 6 次借力挺的轻杠",
            ["5f1c2342-5fdf-50f8-95a4-66dd890a8e2d", "de76395c-7262-597c-adf0-df3626a2bb99", "36a44d70-6699-5656-a730-452198b27855"]),
        wod("Karen", .girls, "150 次药球砸墙（男 20 lb / 10 英尺，女 14 lb / 9 英尺）",
            "75 次轻药球砸墙，选可保持动作标准的靶高", ["cb4ca660-3f9f-5f2c-94f9-503df1d70b9e"])
    ]

    private static func wod(_ name: String, _ category: BenchmarkWOD.Category, _ rx: String, _ scaled: String,
                            _ movements: [String], timer: StageTimerSpec = .forTime(capMinutes: nil)) -> BenchmarkWOD {
        BenchmarkWOD(id: name.lowercased(), name: name, category: category, timer: timer,
            rxText: rx, scaledText: scaled, movementIDs: movements.map(MovementID.init(rawValue:)))
    }
}
