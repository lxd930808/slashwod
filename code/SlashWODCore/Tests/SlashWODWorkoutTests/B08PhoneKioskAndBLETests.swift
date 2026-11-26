import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport
import SlashWODUI
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SwiftUI
import Testing

@MainActor struct B08PhoneKioskAndBLETests {
    @Test func standardHeartRatePacketsAndBattery() throws {
        let short = try #require(BLEHeartRatePacketParser.measurement(Data([0x00, 142])))
        #expect(short.beatsPerMinute == 142 && short.contact == .unsupported)
        #expect(short.energyExpendedKilojoules == nil && short.rrIntervals.isEmpty)

        let long = try #require(BLEHeartRatePacketParser.measurement(
            Data([0x1F, 0x2C, 0x01, 0xFE, 0x01, 0x00, 0x04, 0x00, 0x02])))
        #expect(long.beatsPerMinute == 300 && long.contact == .detected)
        #expect(long.energyExpendedKilojoules == 510)
        #expect(long.rrIntervals == [1024, 512] && long.rrIntervalsInSeconds == [1, 0.5])
        #expect(BLEHeartRatePacketParser.measurement(Data([0x04, 150]))?.contact == .poor)
        #expect(BLEHeartRatePacketParser.measurement(Data([0x02, 150]))?.contact == .unsupported)

        for packet: [UInt8] in [[], [0x01, 1], [0x08, 1, 2], [0x10, 150], [0x10, 150, 1], [0, 150, 1]] {
            #expect(BLEHeartRatePacketParser.measurement(Data(packet)) == nil)
        }
        #expect(BLEHeartRatePacketParser.batteryPercent(Data([0])) == 0)
        #expect(BLEHeartRatePacketParser.batteryPercent(Data([88])) == 88)
        #expect(BLEHeartRatePacketParser.batteryPercent(Data([100])) == 100)
        #expect(BLEHeartRatePacketParser.batteryPercent(Data([101])) == nil)
        #expect(BLEHeartRatePacketParser.batteryPercent(Data([88, 3])) == nil)
    }

    @Test(arguments: [true, false])
    func soloSavesRoundsPausesAndHonestHeartRate(usesStrap: Bool) async throws {
        let rig = try SoloRig()
        let course = try course()
        if usesStrap {
            rig.strap.scan()
            #expect(rig.solo.ble.discovered == [rig.strap.strap])
            rig.strap.connect(rig.strap.strap.id)
        } else { rig.strap.useTimerOnly() }
        await rig.solo.start(plan: course)
        #expect(rig.solo.isActive && rig.solo.state?.currentStage?.id == "wod")
        rig.now = WFixture.at(8)
        rig.strap.send(Data([0x06, 144]))
        #expect(rig.solo.heartRate?.beatsPerMinute == (usesStrap ? 144 : nil))
        await rig.solo.perform(.countRound)
        rig.now = WFixture.at(9)
        await rig.solo.perform(.countRound)
        await rig.solo.perform(.undoLastRound)
        rig.now = WFixture.at(10)
        await rig.solo.perform(.pause)
        rig.now = WFixture.at(15)
        rig.strap.send(Data([0x06, 199]))
        #expect(rig.solo.heartRate == nil)
        rig.now = WFixture.at(20)
        await rig.solo.perform(.resume)
        rig.now = WFixture.at(22)
        rig.strap.send(Data([0x04, 170]))
        #expect(rig.solo.heartRate == nil)
        rig.now = WFixture.at(23)
        rig.strap.send(Data([0x06, 155]))
        rig.now = WFixture.at(30)
        await rig.solo.perform(.finishStage)
        #expect(rig.solo.state?.openSegment?.kind == .transition)
        rig.now = WFixture.at(33)
        await rig.solo.perform(.startNextStage)
        #expect(rig.solo.state?.currentStage?.id == "finisher")
        rig.now = WFixture.at(43)
        await rig.solo.perform(.end)
        let completed = try #require(rig.solo.lastCompleted)
        let stored = try #require(try rig.repository.durableRecord(id: completed.id))
        #expect(stored.localSave == .saved && stored.activeWorkoutDuration == 30 && stored.transitionDuration == 3)
        #expect(stored.rounds?.count == 1 && stored.heartRate.samples.map(\.beatsPerMinute) == (usesStrap ? [144, 155] : []))
        #expect(stored.activeEnergy.kilocalories == nil)
        let review = try TrainingStatistics.heartRate(for: stored)
        if usesStrap {
            #expect(stored.heartRateSource == .bleStrap(name: rig.strap.strap.name, batteryPercent: 87))
            #expect(review.summary != .noData)
        } else {
            #expect(stored.heartRateSource == HeartRateSourceMetadata.none)
            #expect(review.summary == .noData)
        }
    }

    @Test func liveActivityFreezesOnPauseAndTracksStageAndRounds() async throws {
        let rig = try SoloRig()
        var activity: PhoneWorkoutActivitySnapshot?
        rig.solo.onActivityChange = { activity = $0 }
        await rig.solo.start(plan: try course())
        let initial = try #require(activity)
        #expect(initial.clock == .countDown(from: WFixture.at(0), until: WFixture.at(120)))

        rig.now = WFixture.at(60)
        await rig.solo.perform(.countRound)
        #expect(activity?.rounds == 1 && activity?.clock == initial.clock)
        await rig.solo.perform(.pause)
        #expect(activity?.paused == true && activity?.clock == .frozen(seconds: 60))
        rig.now = WFixture.at(90)
        await rig.solo.perform(.resume)
        #expect(activity?.clock == .countDown(from: WFixture.at(30), until: WFixture.at(150)))
        rig.now = WFixture.at(95)
        await rig.solo.perform(.finishStage)
        #expect(activity?.stageTitle == "阶段过渡")
        #expect(activity?.clock == .countUp(from: WFixture.at(95)))
        rig.now = WFixture.at(100)
        await rig.solo.perform(.end)
        #expect(activity == nil)
    }

    @Test func mirrorProjectsWatchAndPhoneRoundsWithoutReplay() async throws {
        let rig = try WorkoutRig()
        try await rig.start()
        rig.prove(10)

        let nonce = WFixture.uuid(40)
        let phoneWire = FakeWorkoutMirrorChannel(), watchWire = FakeWorkoutMirrorChannel()
        func sender() throws -> SyncCoordinator {
            try SyncCoordinator(plan: WFixture.plan(), sessionID: WFixture.id,
                preparation: DeterministicSyncTransport(channel: .preparation))
        }
        func receiver() throws -> SyncReceiver {
            try SyncReceiver(channel: .mirror(instance: nonce), sessionID: WFixture.id,
                planVersion: WFixture.version, store: FaultInjectingDocumentStore(disk: .init()))
        }
        let phoneSender = try sender()
        let phone = PhoneLiveWorkout()
        let phoneBinding = try WorkoutMirrorBinding(wire: phoneWire, coordinator: phoneSender, receiver: receiver())
        let watchBinding = try WorkoutMirrorBinding(wire: watchWire, coordinator: sender(),
            receiver: receiver(), watchController: rig.controller, clock: { rig.now })

        phone.attach(phoneBinding, coordinator: phoneSender)
        phoneBinding.beginPhoneHandshake(instance: nonce)
        watchWire.deliver(try #require(phoneWire.submitted.last))
        phoneWire.deliver(try #require(watchWire.submitted.last))
        #expect(phone.kioskControlsAvailable)

        func apply(_ control: PhoneLiveWorkout.KioskControl, expected: Int) async throws -> Data {
            let output = watchWire.submitted.count
            phone.performKiosk(control)
            let packet = try #require(phoneWire.submitted.last)
            watchWire.deliver(packet)
            for _ in 0..<100 where watchWire.submitted.count < output + 2 { await Task.yield() }
            for bytes in watchWire.submitted.dropFirst(output) { phoneWire.deliver(bytes) }
            #expect(phone.state?.currentRoundCount == expected)
            #expect(rig.controller.state.currentRoundCount == expected)
            return packet
        }

        let packet = try await apply(.countRound, expected: 1)
        let output = watchWire.submitted.count
        watchWire.deliver(packet)
        for _ in 0..<100 where watchWire.submitted.count < output + 2 { await Task.yield() }
        for bytes in watchWire.submitted.dropFirst(output) { phoneWire.deliver(bytes) }
        #expect(phone.state?.currentRoundCount == 1)
        rig.prove(15)
        _ = try await apply(.undoLastRound, expected: 0)

        rig.prove(20)
        try await rig.controller.countRound(at: rig.now)
        watchBinding.publishWatchSnapshot(checkpointIfNeeded: false)
        phoneWire.deliver(try #require(watchWire.submitted.last))
        #expect(phone.state?.currentRoundCount == 1)

        rig.prove(25)
        try await rig.controller.advance(to: .wod, at: rig.now)
        _ = try await apply(.countRound, expected: 0)
        #expect(rig.controller.state.rounds.count == 1) // 手机的旧阶段操作不能落到新阶段。

        phoneWire.disconnect()
        let sent = phoneWire.submitted.count
        phone.performKiosk(.countRound)
        #expect(phoneWire.submitted.count == sent && !phone.kioskControlsAvailable)
    }

    #if os(macOS)
    @Test(arguments: [CGSize(width: 393, height: 852), CGSize(width: 852, height: 393)])
    func kioskRendersWithControlsInBothOrientations(size: CGSize) async throws {
        let rig = try SoloRig()
        await rig.solo.start(plan: try course())
        rig.now = WFixture.at(45)
        await rig.solo.perform(.countRound)
        let state = try #require(rig.solo.state)
        #expect(PhoneKioskLayout(size: size) == (size.width > size.height ? .landscape : .portrait))
        #expect(PhoneKioskLayout(size: size, requestsLandscape: true) == .landscape)
        let view = PhoneFloorKiosk(state: state, heartRate: nil, energy: nil,
            source: "无心率设备 · 纯计时模式", controlsAvailable: true, onAction: { _ in }, onClose: {})
            .frame(width: size.width, height: size.height)
        let image = try #require(ImageRenderer(content: view).cgImage)
        #expect(image.width == Int(size.width) && image.height == Int(size.height))
    }
    #endif

    private func course() throws -> ConfirmedPlan {
        let day = try CalendarDay(year: 2026, month: 11, day: 25)
        let stages = [
            WorkoutStage(id: "wod", title: "Part B", partRole: .wod, text: "12 Cal Row\n10 TTB\n8 Thrusters",
                         timer: .amrap(minutes: 2)),
            WorkoutStage(id: "finisher", title: "Part C", partRole: .conditioning, text: "15 GHD Sit-ups", timer: .free)
        ]
        return try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: day,
            content: .fromStages(stages), watchSync: .notRequested,
            recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested))
    }

    @MainActor private final class SoloRig {
        let strap = FakeBLEHeartRateManager()
        let repository: LocalTrainingRepository
        private(set) var solo: PhoneSoloWorkoutController!
        var now = WFixture.at(0)

        init() throws {
            repository = try LocalTrainingRepository(
                store: FaultInjectingDocumentStore(disk: .init()), initialData: WFixture.initial)
            solo = PhoneSoloWorkoutController(repository: repository,
                store: try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init())),
                strap: strap, clock: { [weak self] in self?.now ?? WFixture.at(0) })
        }
    }
}
