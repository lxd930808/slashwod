import Foundation

/// 纯函数：只选择来源引用，正文与单位始终交给既有 validator 从本机输入重建。
enum JevParseAssembler {
    // 053 虚构集校准结果；切换模型或模板版本必须重新评估。
    static let top1Threshold = 0.90
    static let candidateThreshold = 0.04
    static let minimumLead = 0.30
    static let bilingualThreshold = 0.80

    struct Output: Codable {
        var version = 1
        var groups: [Group] = []
        var movements: [Movement] = []
    }
    struct Group: Codable {
        let part: TrainingPart
        var sourceIDs: [String]
        let decision: String
    }
    struct Movement: Codable { let sourceID: String; let movementIDs: [String] }

    static func movementIDs(_ answer: JevAnswer) -> [String] {
        let ranked = (answer.probabilities ?? [:]).sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }
        guard let first = ranked.first, first.key != "none",
              first.value > (answer.probabilities?["none"] ?? 0) else { return [] }
        let second = ranked.dropFirst().first?.value ?? 0
        if first.value >= top1Threshold && first.value - second >= minimumLead { return [first.key] }
        let candidates = ranked.filter { $0.key != "none" && $0.value + 1e-9 >= candidateThreshold }.map(\.key).sorted()
        // 中低置信单项不伪装为明确预填。
        return candidates.count > 1 ? candidates : []
    }

    static func assemble(request: WorkoutParseRequest, answers: [String: JevAnswer], segmenter: JevSegmenter) throws -> Data {
        let segments = segmenter.segments(request.sources.map(\.text))
        let segmentByRow = Dictionary(uniqueKeysWithValues: segments.enumerated().flatMap { segment, rows in
            rows.map { ($0, segment) }
        })
        var lastKeptSegment: Int?
        var output = Output()
        var seen: Set<String> = []
        let occurrences = Dictionary(grouping: request.sources.indices, by: { request.sources[$0].occurrence })
        func answer(_ name: String, _ index: Int) throws -> JevAnswer {
            guard let answer = answers["\(name)_\(index)"] else { throw AIGatewayFailure.invalidResponse }
            return answer
        }
        for index in request.sources.indices {
            let source = request.sources[index]
            guard seen.insert(source.occurrence).inserted else { continue }
            let indices = occurrences[source.occurrence]!
            // 先处理整个 occurrence，禁止模型省略其中一个冲突候选。
            let choices = try indices.map { row -> String in
                let part = try answer("segment", segmentByRow[row]!).choice ?? ""
                // 纯标题由同一词表确定性省略，其他噪声和明确热身仍逐行判断。
                if segmenter.isTitle(request.sources[row].text) { return "omit" }
                if try answer("omit", row).choice == "omit" { return "omit" }
                return part
            }
            guard let part = choices.compactMap({ TrainingPart(rawValue: $0) }).first else { continue }
            let sources = indices.map { request.sources[$0] }
            if sources.count > 1 {
                let duplicate = sources.allSatisfy { $0.text == source.text && $0.unitStatus == source.unitStatus }
                if duplicate, try indices.allSatisfy({ try answer("bilingual_dup", $0).noul ?? 0 >= bilingualThreshold }) { continue }
                output.groups.append(Group(part: part, sourceIDs: sources.map(\.id), decision: duplicate ? "duplicate" : "candidates"))
                if duplicate {
                    let ids = movementIDs(try answer("movement", index))
                    if !ids.isEmpty { output.movements.append(Movement(sourceID: source.id, movementIDs: ids)) }
                }
                continue
            }
            if try answer("bilingual_dup", index).noul ?? 0 >= bilingualThreshold { continue }
            let segment = segmentByRow[index]!
            if lastKeptSegment == segment, let last = output.groups.last, last.part == part, last.decision == "keep" {
                output.groups[output.groups.count - 1].sourceIDs.append(source.id)
            } else {
                output.groups.append(Group(part: part, sourceIDs: [source.id], decision: "keep"))
            }
            lastKeptSegment = segment
            let ids = movementIDs(try answer("movement", index))
            if !ids.isEmpty { output.movements.append(Movement(sourceID: source.id, movementIDs: ids)) }
        }
        return try JSONEncoder().encode(output)
    }
}
