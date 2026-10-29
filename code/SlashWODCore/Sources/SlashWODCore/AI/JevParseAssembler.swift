import Foundation

/// 纯函数：只选择来源引用，正文与单位始终交给既有 validator 从本机输入重建。
enum JevParseAssembler {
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
        }
        return try JSONEncoder().encode(output)
    }

    /// 纯合并：qwen 整份返回须先通过原校验，再取其有效动作引用；绝不采纳其分组。
    /// 仅 Jev 的 keep 行可预填，duplicate / candidates 都留给用户核对。
    /// qwen 解码或校验失败只清空动作，Jev 自身失败仍由调用方及最终 validator 报错。
    static func merge(groups: Data, movements: Data?, request: WorkoutParseRequest) throws -> Data {
        var output = try JSONDecoder().decode(Output.self, from: groups)
        output.movements = []
        if let movements,
           let qwen = try? JSONDecoder().decode(Output.self, from: movements),
           (try? WorkoutParseValidator.validate(movements, request: request)) != nil {
            let keep = Set(output.groups.filter { $0.decision == "keep" }.flatMap(\.sourceIDs))
            let qwenKept = Set(qwen.groups.flatMap { group -> [String] in
                switch group.decision {
                case "keep": return group.sourceIDs
                case "duplicate": return Array(group.sourceIDs.prefix(1))
                default: return []
                }
            })
            let allowed = Set(request.movements.map(\.id))
            let bySource = Dictionary(grouping: qwen.movements, by: \.sourceID)
            output.movements = request.sources.compactMap { source in
                let ids = Set(bySource[source.id, default: []].flatMap(\.movementIDs))
                guard keep.contains(source.id), qwenKept.contains(source.id),
                      !ids.isEmpty, ids.isSubset(of: allowed) else { return nil }
                return Movement(sourceID: source.id, movementIDs: ids.sorted())
            }
        }
        return try JSONEncoder().encode(output)
    }
}
