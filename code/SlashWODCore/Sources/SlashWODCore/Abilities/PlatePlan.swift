import Foundation

extension PlateCalculator {
    public enum Strategy: Sendable { case preserve, compact }

    /// 单侧由内至外存放。卸片顺序相反，内侧片只有移除其外侧所有片后才可触及。
    public struct Change: Equatable, Sendable {
        public let before: Load
        public let after: Load
        public let kept: [Plate]
        public let removed: [Plate]
        public let added: [Plate]
    }

    public static func loaded(bar: Bar, plates: [Plate]) -> Load {
        Load(bar: bar, platesPerSide: plates,
             totalKg: Decimal(bar.rawValue) + Decimal(plates.reduce(0) { $0 + $1.rawValue }) * 2.5)
    }

    public static func change(from current: Load, targetKg: Decimal, strategy: Strategy = .preserve) -> Change? {
        guard targetKg >= Decimal(current.bar.rawValue),
              let target = calculate(targetKg: targetKg, bar: current.bar) else { return nil }
        var kept = current.platesPerSide
        let after: Load
        switch strategy {
        case .preserve:
            var remaining = target.platesPerSide.reduce(0) { $0 + $1.rawValue }
            kept = Array(kept.prefix { plate in
                guard plate.rawValue <= remaining else { return false }
                remaining -= plate.rawValue
                return true
            })
            let extra = Decimal(current.bar.rawValue) + Decimal(remaining) * 2.5
            guard let suffix = calculate(targetKg: extra, bar: current.bar) else { return nil }
            after = loaded(bar: current.bar, plates: kept + suffix.platesPerSide)
        case .compact:
            kept = Array(zip(kept, target.platesPerSide).prefix { $0 == $1 }.map(\.0))
            after = target
        }
        return Change(before: current, after: after, kept: kept,
                      removed: Array(current.platesPerSide.dropFirst(kept.count).reversed()),
                      added: Array(after.platesPerSide.dropFirst(kept.count)))
    }

    public struct Plan: Equatable, Sendable {
        public let steps: [Change]
        public let strategy: Strategy
        public var warmups: Int { steps.count - 2 }

        public init?(bar: Bar, startKg: Decimal, targetKg: Decimal, warmups: Int, strategy: Strategy = .preserve) {
            guard (0...5).contains(warmups), startKg >= Decimal(bar.rawValue),
                  let start = calculate(targetKg: startKg, bar: bar), start.totalKg == startKg,
                  let end = calculate(targetKg: targetKg, bar: bar), end.totalKg > startKg else { return nil }
            let ticks = NSDecimalNumber(decimal: (end.totalKg - startKg) / 2.5).intValue
            let count = min(ticks - 1, warmups)
            var weights = [startKg]
            // 中间组优先按每侧 5 kg 或 2.5 kg 分档，小片留到正式组。
            // 目标仍精确到每侧 1.25 kg，每个剩余组至少保留一个可用刻度。
            let stride = [4, 2, 1].first { (ticks - 1) / $0 >= count } ?? 1
            let slots = (ticks - 1) / stride
            var last = 0
            for i in 0..<count {
                let t = Double(i + 1) / Double(count + 1)
                let fraction = count == 3 ? [0.5, 0.75, 0.875][i] : 1 - pow(1 - t, 1.65)
                let preferred = Int((Double(ticks) * fraction / Double(stride)).rounded())
                last = min(slots - count + i + 1, max(last + 1, preferred))
                weights.append(startKg + Decimal(last * stride) * 2.5)
            }
            self.init(bar: bar, weights: weights + [end.totalKg], strategy: strategy)
        }

        private init?(bar: Bar, weights: [Decimal], strategy: Strategy) {
            var current = loaded(bar: bar, plates: [])
            var result: [Change] = []
            for weight in weights {
                guard result.isEmpty || weight > current.totalKg,
                      let step = change(from: current, targetKg: weight, strategy: strategy),
                      step.after.totalKg == weight else { return nil }
                result.append(step)
                current = step.after
            }
            self.steps = result
            self.strategy = strategy
        }

        public func editing(index: Int, kg: Decimal) -> Plan? {
            guard steps.indices.contains(index), index < steps.count - 1 else { return nil }
            var weights = steps.map { $0.after.totalKg }
            weights[index] = kg
            return Plan(bar: steps[0].after.bar, weights: weights, strategy: strategy)
        }

        public func using(_ strategy: Strategy) -> Plan? {
            Plan(bar: steps[0].after.bar, weights: steps.map { $0.after.totalKg }, strategy: strategy)
        }
    }
}
