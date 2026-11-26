import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import Testing

@MainActor private final class B08EnergySystemSession: PhoneWorkoutSystemSession {
    var onEnergyTotal: (@MainActor (Decimal) -> Void)?
    private(set) var isRunning = false
    private(set) var paused = false

    func start(at date: Date, paused: Bool) { isRunning = true; self.paused = paused }
    func setPaused(_ paused: Bool) { self.paused = paused }
    func stop() { isRunning = false }
    func emit(_ total: Decimal) { onEnergyTotal?(total) }
}

@MainActor struct B08PhoneHealthEnergyTests {
    @Test func energyExcludesUnmonitoredAndPausedIntervals() async throws {
        let repository = try LocalTrainingRepository(
            store: FaultInjectingDocumentStore(disk: .init()), initialData: WFixture.initial)
        let store = try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init()))
        let strap = FakeBLEHeartRateManager()
        let system = B08EnergySystemSession()
        var now = WFixture.at(0)
        let solo = PhoneSoloWorkoutController(repository: repository, store: store, strap: strap,
            system: system, clock: { now })
        let plan = try ConfirmedPlan.freeWorkout(on: CalendarDay(year: 2026, month: 9, day: 20))
        await solo.start(plan: plan)
        now = WFixture.at(1)
        system.emit(8)
        #expect(solo.activeEnergy == nil)

        strap.connect(strap.strap.id)
        strap.send(Data([0, 147]))
        system.emit(9)
        now = WFixture.at(2)
        system.emit(12)
        now = WFixture.at(3)
        await solo.perform(.pause)
        #expect(system.paused)
        now = WFixture.at(4)
        system.emit(20)

        now = WFixture.at(8)
        await solo.perform(.resume)
        #expect(!system.paused)
        now = WFixture.at(9)
        strap.send(Data([0, 145]))
        system.emit(21)
        now = WFixture.at(10)
        system.emit(23)
        now = WFixture.at(11)
        solo.sceneDidChange(active: true)
        #expect(solo.activeEnergy?.kilocalories == 5)
        strap.useTimerOnly()
        #expect(solo.activeEnergy == nil)
        system.emit(31)
        now = WFixture.at(12)
        await solo.perform(.end)

        let record = try #require(solo.lastCompleted)
        #expect(record.activeWorkoutDuration == 7)
        #expect(record.activeEnergy.kilocalories == 5)
        #expect(!system.isRunning)
    }
}
