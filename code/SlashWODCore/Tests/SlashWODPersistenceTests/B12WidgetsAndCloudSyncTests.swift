import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODUI
import SwiftUI
import Testing

@MainActor @Suite("B12 iCloud、离线恢复与小组件")
struct B12WidgetsAndCloudSyncTests {
    @Test func offlineQueueSurvivesRestartAndAutomaticallyFlushes() async throws {
        let directory = try ScratchDirectory()
        let path = directory.url.appending(path: "device.json")
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let transport = CloudFixture()
        let first = CloudSyncCoordinator(repository: repository, transport: transport, checkpointURL: path, enabled: true)
        first.networkDidChange(isOnline: false)
        _ = try repository.stage(PFixture.record())
        first.localDataDidChange()
        #expect(first.status == .queuedOffline(pendingCount: 0)) // An unfinished local save is ineligible.
        _ = try repository.retry(id: PFixture.id)
        first.localDataDidChange()
        #expect(first.status == .queuedOffline(pendingCount: 1))
        await first.syncNow()
        #expect(transport.fetchCount == 0)

        let reopened = try PFixture.repository(store)
        let second = CloudSyncCoordinator(repository: reopened, transport: transport, checkpointURL: path,
            enabled: true, clock: { PFixture.end })
        second.networkDidChange(isOnline: false)
        #expect(second.status == .queuedOffline(pendingCount: 1))
        second.networkDidChange(isOnline: true)
        for _ in 0..<100 where second.status != .synced(lastAt: PFixture.end) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(second.status == .synced(lastAt: PFixture.end))
        #expect(second.pendingCount == 0 && transport.saveCount == 1)
        let cloudBackup = try BackupService.decode(try #require(transport.data))
        #expect(cloudBackup.contents.trainings.map(\.id) == [PFixture.id])
        #expect(cloudBackup.contents.trainings[0].heartRate.samples.isEmpty)
        #expect(try reopened.durableRecord(id: PFixture.id)?.heartRate.samples.count == 1)
        #expect(try BackupService.decode(reopened.exportBackup()).contents.trainings[0].heartRate.gaps.count == 1)

        let acknowledged = CloudSyncCoordinator(repository: reopened, transport: transport, checkpointURL: path, enabled: true)
        #expect(acknowledged.pendingCount == 0)
        await acknowledged.syncNow()
        #expect(transport.saveCount == 1)
    }

    @Test func concurrentCloudWriteRefetchesAndKeepsBothHistoriesOnAllDevices() async throws {
        let directory = try ScratchDirectory()
        let cloud = CloudFixture()
        let first = try PFixture.repository(PFixture.fake())
        let second = try PFixture.repository(PFixture.fake())
        let firstRecord = try PFixture.record()
        let secondRecord = try PFixture.record(id: SessionID(UUID()))
        let firstAbility = try BFixture.ability()
        let secondAbility = try BFixture.ability(weight: 75)
        try save(firstRecord, ability: firstAbility, to: first)
        try save(secondRecord, ability: secondAbility, to: second)
        let a = coordinator(first, transport: cloud, directory: directory, name: "a")
        let b = coordinator(second, transport: cloud, directory: directory, name: "b")

        cloud.beforeNextSave = { await b.syncNow() }
        await a.syncNow()
        #expect(cloud.conflicts == 1)
        await b.syncNow()

        let fresh = try PFixture.repository(PFixture.fake())
        let c = coordinator(fresh, transport: cloud, directory: directory, name: "c")
        await c.syncNow()
        for repository in [first, second, fresh] {
            let data = repository.snapshot().contents
            #expect(Set(data.trainings.map(\.id)) == Set([firstRecord.id, secondRecord.id]))
            #expect(Set(data.abilities.records.map(\.id)) == Set([firstAbility.id, secondAbility.id]))
        }
        #expect(first.snapshot().contents.abilities.selections.first?.current == .selected(firstAbility.id))
        #expect(second.snapshot().contents.abilities.selections.first?.current == .selected(secondAbility.id))
        #expect(cloud.saveCount == 2)
        #expect(a.pendingCount == 0 && b.pendingCount == 0 && c.pendingCount == 0)
    }

    @Test func sharedReviewEditsTravelWhileConcurrentCopiesStayOnTheirDevices() async throws {
        let directory = try ScratchDirectory()
        let transport = CloudFixture()
        let first = try PFixture.repository(PFixture.fake())
        let second = try PFixture.repository(PFixture.fake())
        let a = coordinator(first, transport: transport, directory: directory, name: "a")
        let b = coordinator(second, transport: transport, directory: directory, name: "b")
        try save(PFixture.record(), ability: nil, to: first)
        await a.syncNow()
        await b.syncNow()
        try setNote("跨设备同步备注", in: first)
        await a.syncNow()
        await b.syncNow()
        #expect(second.snapshot().contents.trainings.first?.notes.wod == "跨设备同步备注")

        try setNote("第一台离线修改", in: first)
        try setNote("第二台离线修改", in: second)
        await a.syncNow()
        await b.syncNow()
        #expect(first.snapshot().contents.trainings.first?.notes.wod == "第一台离线修改")
        #expect(second.snapshot().contents.trainings.first?.notes.wod == "第二台离线修改")

        let third = try PFixture.repository(PFixture.fake())
        let c = coordinator(third, transport: transport, directory: directory, name: "c")
        try save(PFixture.record(id: SessionID(UUID())), ability: nil, to: second)
        await b.syncNow()
        await c.syncNow()
        #expect((try third.durableRecord(id: PFixture.id))?.notes.wod == "第一台离线修改")
        #expect(third.snapshot().contents.trainings.count == 2)
    }

    @Test func conflictAfterPullingSharedUpdateStillAcceptsNewerCloudUpdateOnRetry() async throws {
        let directory = try ScratchDirectory()
        let transport = CloudFixture()
        let first = try PFixture.repository(PFixture.fake())
        let second = try PFixture.repository(PFixture.fake())
        let a = coordinator(first, transport: transport, directory: directory, name: "a")
        let b = coordinator(second, transport: transport, directory: directory, name: "b")

        try save(PFixture.record(), ability: nil, to: first)
        await a.syncNow()
        await b.syncNow()

        try setNote("第一次云端备注", in: second)
        await b.syncNow()

        let extraID = SessionID(UUID())
        try save(PFixture.record(id: extraID), ability: nil, to: first)
        transport.beforeNextSave = {
            try? setNote("第二次云端备注", in: second)
            await b.syncNow()
        }
        await a.syncNow()
        #expect(transport.conflicts == 1)
        #expect((try first.durableRecord(id: PFixture.id))?.notes.wod == "第二次云端备注")
        #expect(Set(first.snapshot().contents.trainings.map(\.id)) == Set([PFixture.id, extraID]))

        try setNote("第三次云端备注", in: second)
        await b.syncNow()
        await a.syncNow()
        #expect((try first.durableRecord(id: PFixture.id))?.notes.wod == "第三次云端备注")

        try setNote("关闭同步中刚落云的版本", in: first)
        transport.beforeNextSave = {
            a.setEnabled(false)
        }
        await a.syncNow()
        #expect(a.status == .disabled && a.pendingCount == 0)
        try setNote("重新开启同步后的新修改", in: first)
        a.setEnabled(true)
        await a.syncNow()
        await b.syncNow()
        #expect((try second.durableRecord(id: PFixture.id))?.notes.wod == "重新开启同步后的新修改")
    }

    @Test func localFileAndWatchCanCompleteACloudRestoredRecordWithoutReplacingReview() async throws {
        let directory = try ScratchDirectory()
        let transport = CloudFixture()
        let origin = try PFixture.repository(PFixture.fake())
        let restoredFromFile = try PFixture.repository(PFixture.fake())
        let restoredFromWatch = try PFixture.repository(PFixture.fake())
        try save(PFixture.record(), ability: nil, to: origin)
        let a = coordinator(origin, transport: transport, directory: directory, name: "a")
        let b = coordinator(restoredFromFile, transport: transport, directory: directory, name: "b")
        let c = coordinator(restoredFromWatch, transport: transport, directory: directory, name: "c")
        await a.syncNow()
        await b.syncNow()
        await c.syncNow()
        try setNote("本机复盘", in: restoredFromFile)
        try setNote("本机复盘", in: restoredFromWatch)

        _ = try restoredFromFile.importBackup(origin.exportBackup())
        let watchDelivery = try PFixture.record().deliveryCopy(localSave: .notSaved, phoneSync: .acknowledged)
        _ = try restoredFromWatch.stage(watchDelivery)
        for repository in [restoredFromFile, restoredFromWatch] {
            let record = try #require(try repository.durableRecord(id: PFixture.id))
            #expect(record.heartRate.samples.count == 1 && record.heartRate.gaps.count == 1)
            #expect(record.notes.wod == "本机复盘" && record.localSave == .saved)
        }
    }

    @Test func localCommitDuringUploadRemainsPendingUntilNextUpload() async throws {
        let directory = try ScratchDirectory()
        let cloud = CloudFixture()
        let repository = try PFixture.repository(PFixture.fake())
        try save(PFixture.record(), ability: nil, to: repository)
        let sync = coordinator(repository, transport: cloud, directory: directory)
        let next = try PFixture.record(id: SessionID(UUID()))
        cloud.beforeNextSave = {
            try? save(next, ability: nil, to: repository)
            sync.localDataDidChange()
        }
        await sync.syncNow()
        #expect(sync.pendingCount == 1)
        await sync.syncNow()
        #expect(sync.pendingCount == 0)
        #expect(try BackupService.decode(try #require(cloud.data)).contents.trainings.count == 2)
    }

    @Test func missingAccountAndEntitlementLeavePendingLocalDataIntact() async throws {
        let directory = try ScratchDirectory()
        let repository = try PFixture.repository(PFixture.fake())
        try save(PFixture.record(), ability: nil, to: repository)
        let transport = CloudFixture()
        transport.fetchError = .unavailable(reason: "没有 iCloud 帐号")
        let sync = coordinator(repository, transport: transport, directory: directory)
        await sync.syncNow()
        #expect(sync.status == .unavailable(reason: "没有 iCloud 帐号"))
        #expect(sync.pendingCount == 1)
        #expect(transport.saveCount == 0)
        #expect(try repository.durableRecord(id: PFixture.id)?.localSave == .saved)

        let unentitled = coordinator(repository, transport: CloudKitSyncTransport(containerIdentifier: nil),
            directory: directory, name: "unentitled")
        await unentitled.syncNow()
        guard case .unavailable = unentitled.status else { Issue.record("容器缺失时应安全降级"); return }
        sync.setEnabled(false)
        await sync.syncNow()
        #expect(sync.status == .disabled && transport.fetchCount == 1)
    }

    @Test func privateRecommendationBasisStaysInTheLocalFile() async throws {
        let directory = try ScratchDirectory()
        let repository = try PFixture.repository(PFixture.fake())
        let transport = CloudFixture()
        let advice = try RecommendationBasis(usedMaterials: [.bodyWeight(Weight(value: 70, unit: .kg))])
        let recommendations = RecommendationSet(items: [
            PersonalRecommendation(part: .wod, text: "虚构个性建议", basis: advice)
        ], insufficient: [], freshness: .current, generation: .completed)
        let plan = try ConfirmedPlan(id: PlanID(UUID()), version: PFixture.version, enteredOn: PFixture.day,
            content: PFixture.content, watchSync: .notRequested, recommendations: recommendations,
            adjustedRecommendations: recommendations)
        try repository.savePreparation(TrainingPreparation(draft: nil, pendingPlan: plan), retiredPlans: [])
        let sync = coordinator(repository, transport: transport, directory: directory)
        await sync.syncNow()
        let cloudFile = try BackupService.decode(try #require(transport.data))
        #expect(cloudFile.contents.pendingPlan?.recommendations.hasAdvice == false)
        #expect(cloudFile.contents.pendingPlan?.adjustedRecommendations == nil)
        #expect(try BackupService.decode(repository.exportBackup()).contents.pendingPlan?.recommendations == recommendations)
    }

    @Test func accountChangeCannotSendOneAccountsQueueToAnother() async throws {
        let directory = try ScratchDirectory()
        let repository = try PFixture.repository(PFixture.fake())
        let transport = CloudFixture()
        let sync = coordinator(repository, transport: transport, directory: directory)
        await sync.syncNow()
        try save(PFixture.record(), ability: nil, to: repository)
        transport.account = "other"
        await sync.syncNow()
        guard case .unavailable = sync.status else { Issue.record("切换帐号应停止同步"); return }
        #expect(transport.saveCount == 0 && sync.pendingCount == 1)
    }

    @Test func buildsSnapshotFromDurableTrainingAndDatedReadiness() throws {
        let directory = try ScratchDirectory()
        let repository = try PFixture.repository(PFixture.fake())
        let first = try PFixture.record()
        let second = try PFixture.record(id: SessionID(UUID()))
        try save(first, ability: nil, to: repository)
        try save(second, ability: nil, to: repository)
        _ = try repository.stage(PFixture.record(id: SessionID(UUID())))
        let date = PFixture.start.addingTimeInterval(3600)
        let plan = try makePlan()
        try repository.savePreparation(TrainingPreparation(draft: nil, pendingPlan: plan), retiredPlans: [])
        let local = repository.snapshot().contents
        let calendar = utcCalendar
        let readiness = ReadinessCalculator.calculate(nights: recoveryNights(ending: date), records: local.trainings,
            at: date, calendar: calendar)
        let snapshot = try WidgetDashboardSnapshot(records: local.trainings, pendingPlan: local.preparation.pendingPlan,
            readiness: readiness, readinessScore: 86, at: date, calendar: calendar)

        #expect(snapshot.readiness?.level == readiness.level && snapshot.readiness?.score == 86)
        #expect(snapshot.stages.map(\.title) == ["Part A", "Part B"])
        #expect(snapshot.stages.map(\.summary) == ["高翻前蹲 82.5kg", "12' AMRAP"])
        #expect(snapshot.monthlyTrainingCount == 2 && snapshot.monthlyTrainingDays == 1)
        #expect(snapshot.heatCells.count == 28 && snapshot.heatCells.last?.count == 2)
        #expect(snapshot.heatCells.dropLast().last?.count == 0)
        let lastDayOfOctober = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 31)))
        let november = try WidgetDashboardSnapshot(records: local.trainings, pendingPlan: plan, readiness: nil,
            at: lastDayOfOctober, calendar: calendar).displayed(at: lastDayOfOctober.addingTimeInterval(86400), calendar: calendar)
        #expect(november.day.month == 11 && november.monthlyTrainingCount == 0)
        let nextDay = date.addingTimeInterval(86400)
        let nextDayDisplayed = snapshot.displayed(at: nextDay, calendar: calendar)
        #expect(nextDayDisplayed.readiness == nil && nextDayDisplayed.stages.isEmpty)
        let nextDayRebuilt = try WidgetDashboardSnapshot(records: local.trainings, pendingPlan: plan, readiness: nil,
            at: nextDay, calendar: calendar)
        #expect(nextDayRebuilt.stages.isEmpty)
        let store = WidgetSnapshotStore(fileURL: directory.url.appending(path: "widget.json"))
        #expect(store.load() == nil)
        #expect(try store.save(snapshot))
        #expect(store.load() == snapshot)
        #expect(try !store.save(snapshot))
    }

    @Test func heartRateGapKeepsCurveRunsSeparateAndDoesNotLowerAverage() throws {
        let synthetic = try PFixture.record(status: .saved)
        let samples = try [
            HeartRateSample(timestamp: PFixture.start, beatsPerMinute: 120),
            HeartRateSample(timestamp: PFixture.start.addingTimeInterval(55), beatsPerMinute: 85),
            HeartRateSample(timestamp: PFixture.start.addingTimeInterval(65), beatsPerMinute: 160)
        ]
        let record = try synthetic.replacingHeartRate(HeartRateSeries(samples: samples, gaps: synthetic.heartRate.gaps))
        let review = try TrainingStatistics.heartRate(for: record)
        #expect(review.runs.map { $0.samples.map(\.beatsPerMinute) } == [[120], [160]])
        let value = try HeartRateValue(140)
        #expect(review.summary == .available(average: value, maximum: try HeartRateValue(160), completeness: .incomplete))
    }

    #if os(macOS) || os(iOS)
    @Test func widgetLayoutsRenderOffscreenWithContentAndEmptyState() throws {
        let date = PFixture.start.addingTimeInterval(3600)
        let ready = ReadinessCalculator.calculate(nights: recoveryNights(ending: date), records: [], at: date, calendar: utcCalendar)
        let snapshot = try WidgetDashboardSnapshot(records: [PFixture.record(status: .saved)], pendingPlan: makePlan(),
            readiness: ready, readinessScore: 86, at: date, calendar: utcCalendar)
        let sizes: [(WidgetDashboardView.Layout, Int, Int)] = [
            (.small, 136, 136), (.medium, 296, 136), (.readiness, 64, 64), (.month, 64, 64),
            (.course, 160, 64), (.inline, 220, 26)
        ]
        for scheme in [ColorScheme.light, .dark] {
            for (layout, width, height) in sizes {
                for input in [snapshot, nil] {
                    let content = WidgetDashboardView(snapshot: input, layout: layout)
                        .frame(width: CGFloat(width), height: CGFloat(height)).environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: content)
                    let image = try #require(renderer.cgImage)
                    #expect(image.width == width && image.height == height)
                    let pixels = try #require(image.dataProvider?.data as Data?)
                    #expect(pixels.contains { $0 != 0 })
                }
            }
        }
    }
    #endif

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func recoveryNights(ending date: Date) -> [RecoveryNight] {
        (0..<10).map { RecoveryNight(date: date.addingTimeInterval(-86400 * Double($0)),
            hrv: 56, restingHeartRate: 53, sleepHours: 7.5) }
    }

    private func makePlan(on day: CalendarDay? = nil) throws -> ConfirmedPlan {
        let scheduled = try day ?? CalendarDay(year: 2026, month: 9, day: 30)
        return try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: scheduled,
            content: .fromStages([
                WorkoutStage(id: "warmup", title: "热身", text: "跑步", isWarmup: true),
                WorkoutStage(id: "a", title: "Part A", partRole: .strengthAndSkill, text: "高翻前蹲 82.5kg\n三组"),
                WorkoutStage(id: "b", title: "Part B", partRole: .wod, text: "12' AMRAP\n划船")
            ]), watchSync: .notRequested, recommendations: PFixture.recommendation)
    }

    private func coordinator(_ repository: LocalTrainingRepository, transport: any CloudSyncTransport,
                             directory: ScratchDirectory, name: String = "checkpoint") -> CloudSyncCoordinator {
        CloudSyncCoordinator(repository: repository, transport: transport,
            checkpointURL: directory.url.appending(path: "\(name).json"), enabled: true)
    }

    private func setNote(_ note: String, in repository: LocalTrainingRepository) throws {
        let record = try #require(try repository.durableRecord(id: PFixture.id))
        _ = try repository.saveNotes(TrainingNotes(strengthAndSkill: nil, wod: note, conditioning: nil),
            for: PFixture.id, expecting: record.notes)
    }

    private func save(_ record: TrainingRecord, ability: AbilityRecord?, to repository: LocalTrainingRepository) throws {
        _ = try repository.stage(record)
        _ = try repository.retry(id: record.id)
        if let ability {
            try repository.saveConfirmedAbilities(BFixture.profile([ability], current: .selected(ability.id)),
                expecting: repository.snapshot().contents.abilities)
        }
    }
}

private final class ScratchDirectory {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
}

@MainActor private final class CloudFixture: CloudSyncTransport {
    var account = "test-account"
    var fetchError: CloudSyncError?
    var beforeNextSave: (() async -> Void)?
    private(set) var data: Data?
    private(set) var fetchCount = 0
    private(set) var saveCount = 0
    private(set) var conflicts = 0

    private var revision: String? { data == nil ? nil : String(saveCount) }

    func fetch() async throws -> CloudSyncRemote {
        fetchCount += 1
        if let fetchError { throw fetchError }
        return CloudSyncRemote(account: account, revision: revision, data: data)
    }

    func save(_ data: Data, replacing remote: CloudSyncRemote) async throws {
        let beforeNextSave = self.beforeNextSave
        self.beforeNextSave = nil
        await beforeNextSave?()
        guard remote.account == account, remote.revision == revision else {
            conflicts += 1
            throw CloudSyncError.conflict
        }
        self.data = data
        saveCount += 1
    }
}
