import Foundation
import Testing
import SlashWODCore

@Suite("课表配重")
struct CoursePlatesTests {
    @Test func choices() {
        #expect(StagePlates.choices(in: "Clean 60 / 40 kg") == [60,40])
        #expect(StagePlates.choices(in: "Clean 135/95 lb") == [135,95].map { Decimal($0) * 0.45359237 })
        #expect(StagePlates.choices(in: "DB 20/15kg").isEmpty)
        #expect(StagePlates.choices(in: "前蹲 5×5 80%").isEmpty)
    }

    @Test func transitionAndCounting() throws {
        let plan = try SessionFixture.plan()
        let stages = plan.content.effectiveStages
        let a = try #require(StagePlates(stage: stages[0], bar: .men, targetKg: 100, warmups: 3))
        let b = try #require(StagePlates(stage: stages[1], bar: .men, targetKg: 60, warmups: 0))
        let compact = try #require(StagePlates(stage: stages[0], bar: .men, targetKg: 60, warmups: 3, compact: true))
        #expect(compact.steps.last?.after.platesPerSide == [.blue])
        let updated = try plan.replacingPlates([a,b])
        #expect(updated.version != plan.version)
        #expect(updated.watchSync == .notRequested)
        #expect(updated.content == plan.content)
        let synced = try ConfirmedPlan(id: plan.id, version: updated.version, enteredOn: plan.enteredOn,
            content: plan.content, watchSync: .acknowledged(version: updated.version),
            recommendations: plan.recommendations, coursePlates: updated.coursePlates)
        var driver = SessionDriver(plan: try JSONDecoder().decode(ConfirmedPlan.self, from: JSONEncoder().encode(synced)))
        try driver.start()
        var skipped = driver
        let start = try #require(skipped.state.plateGuide)
        try skipped.command(.plateStep(start.command(.skip)), 1)
        let target = try #require(skipped.state.plateGuide)
        #expect(target.change.before.totalKg == 20)
        #expect(target.change.after.totalKg == 100)
        try skipped.command(.plateStep(target.command(.back)), 2)
        #expect(skipped.state.plateGuide?.index == 0)
        for (i, step) in a.steps.enumerated() {
            let guide = try #require(driver.state.plateGuide)
            #expect(guide.change == step)
            let command = guide.command(.next)
            try driver.command(.plateStep(command), Double(i+1))
            driver.rejects(.command(.plateStep(command), source: .watch), Double(i+1)+0.1, .strengthSetUnavailable)
            #expect(driver.state.lastStrengthSetCompletedAt == nil)
        }
        try driver.command(.completeStrengthSet, 10)
        #expect(driver.state.lastStrengthSetCompletedAt == SessionFixture.at(10))
        try driver.command(.finishCurrentStageAndEnterTransition, 12)
        let transfer = try #require(driver.state.plateGuide)
        #expect(transfer.change.before == a.steps.last?.after)
        #expect(transfer.change.after.totalKg == 60)
        try driver.command(.plateStep(transfer.command(.stack([.green, .green, .white]))), 12.5)
        let corrected = try #require(driver.state.plateGuide)
        #expect(corrected.change.removed == [.white])
        #expect(corrected.change.kept == [.green, .green])
        try driver.command(.plateStep(corrected.command(.next)), 13)
        #expect(driver.state.openSegment?.kind == .transition)
        try driver.command(.startNextActiveSegment, 17)
        #expect(driver.state.currentPart == .wod)
        #expect(driver.state.plateGuide?.ready == true)
    }
}
