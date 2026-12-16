import Foundation
import Testing
import SlashWODCore

@Suite("渐进配重与转场")
struct PlatePlanTests {
    typealias Calculator = PlateCalculator
    @Test func example() throws {
        let plan = try #require(Calculator.Plan(bar: .men, startKg: 20, targetKg: 100, warmups: 3))
        #expect(plan.steps.map { $0.after.totalKg } == [20, 60, 80, 90, 100])
        let last = try #require(plan.steps.last)
        #expect(last.after.platesPerSide == [.blue, .green, .white, .white])
        #expect(last.added == [.white])
        #expect(plan.steps.allSatisfy { $0.removed.isEmpty })
        let compact = try #require(plan.using(.compact))
        #expect(compact.steps.last?.after.platesPerSide == [.red, .yellow])
        let wod = try #require(Calculator.change(from: last.after, targetKg: 60))
        #expect(wod.removed == [.white, .white, .green])
        #expect(wod.kept == [.blue])
        #expect(wod.added.isEmpty)
    }

    @Test func fractionalPlatesStayAtTheEnd() throws {
        let plan = try #require(Calculator.Plan(bar: .men, startKg: 20, targetKg: 67.5, warmups: 3))
        #expect(plan.steps.map { $0.after.totalKg } == [20, 40, 50, 60, 67.5])
        #expect(plan.steps.last?.added == [.black, .fractional])
        #expect(plan.steps.dropLast().allSatisfy { !$0.added.contains(.fractional) })
    }

    @Test func actualStackMatters() throws {
        let current = Calculator.loaded(bar: .men, plates: [.green, .blue])
        let delta = try #require(Calculator.change(from: current, targetKg: 60))
        #expect(delta.removed == [.blue])
        #expect(delta.added == [.green])
        #expect(delta.after.platesPerSide == [.green, .green])
        #expect(Calculator.change(from: current, targetKg: 19) == nil)
        #expect(Calculator.change(from: current, targetKg: 80)?.kept == current.platesPerSide)
    }

    @Test func editsAndRounding() throws {
        let p = try #require(Calculator.Plan(bar: .women, startKg: 25, targetKg: 31.2, warmups: 5))
        #expect(p.warmups == 1)
        #expect(p.steps.map { $0.after.totalKg } == [25, 27.5, 30])
        #expect(p.editing(index: 1, kg: 25) == nil)
        #expect(p.editing(index: 1, kg: 26) == nil)
        #expect(p.editing(index: 0, kg: 15)?.steps[1].added == [.white, .fractional])
        #expect(Calculator.Plan(bar: .men, startKg: 20, targetKg: 21, warmups: 2) == nil)
    }

    @Test func everyStepReconstructsTheTarget() throws {
        for n in 0...5 {
            for ticks in 1...80 {
                let p = try #require(Calculator.Plan(bar: .women, startKg: 15, targetKg: 15 + Decimal(ticks) * 2.5, warmups: n))
                #expect(p.warmups == min(n, ticks - 1))
                for step in p.steps {
                    #expect(step.kept + step.removed.reversed() == step.before.platesPerSide)
                    #expect(Calculator.loaded(bar: .women, plates: step.kept + step.added) == step.after)
                }
            }
        }
    }
}
