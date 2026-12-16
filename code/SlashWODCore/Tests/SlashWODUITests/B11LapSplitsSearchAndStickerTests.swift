#if os(macOS) || os(iOS)
import Foundation
import ImageIO
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
@testable import SlashWODUI
import SwiftUI
import Testing
import UniformTypeIdentifiers

@MainActor @Suite("B11 训练详情、历史搜索与运动打卡")
struct B11LapSplitsSearchAndStickerTests {
    @Test func lapSplitsSubtractOverlappingPausesAndResetAtNewStage() throws {
        let record = try Self.record()
        let analyses = LapSplitAnalyzer.analyze(record: record)
        #expect(analyses.map(\.stageID) == ["main", "second"])
        let wod = try #require(analyses.first)
        #expect(wod.laps.map(\.number) == [1, 2, 3, 4])
        #expect(wod.laps.map(\.durationSeconds) == [60, 50, 82, 10])
        #expect(wod.laps.map(\.changeFromPrevious) == [nil, -10, 32, -72])
        #expect(wod.averageSeconds == 50.5)
        #expect(wod.fastest.number == 4 && wod.slowest.number == 3)
        #expect(wod.maximumSlowdown?.number == 3 && wod.maximumSlowdown?.changeFromPrevious == 32)
        #expect(wod.laps[2].barFraction == 1)
        #expect(wod.laps[2].ratioToFastest == 8.2)
        #expect(wod.laps[2].ratioToFirst == 82.0 / 60.0)
        #expect(wod.stability == .variable)
        #expect(analyses.last?.laps.map(\.durationSeconds) == [30])
        #expect(analyses.last?.stability == .insufficientLaps)
        #expect(HeartRateRoundMarker.make(record.rounds ?? []).map(\.label) == ["R1", "R2", "R3", "R4", "R1"])
        #expect(record.activeWorkoutDuration == 295)
        #expect(record.transitionDuration == 20)
        #expect(LapSplitAnalyzer.analyze(record: try Self.record(loadLaps: false)).isEmpty)
    }

    @Test func searchesSavedHistoryByTextAliasesMovementAndCombinedFilters() throws {
        let custom = CustomMovementDefinition(id: MovementID(rawValue: "sandbag-shoulder"),
            chineseName: "沙袋过肩", englishName: "Sandbag to Shoulder", aliases: ["SB", "SB Toss"],
            category: "自定义", capability: .strength)
        let catalog = try MovementCatalog(customMovements: [custom])
        let rx = try Self.record(text: "沙袋过肩 · 10 Thrusters", note: "最后一轮连做", newPR: true)
        let scaled = try Self.record(text: "沙袋过肩 · 10 Thrusters", scaling: .scaled)
        let amrap = try Self.record(text: "10 SB · 12 min AMRAP", value: .amrap(rounds: 4, extraReps: 8), benchmark: nil)
        let emom = try Self.record(text: "10SB · E2MOM 8", value: .emom(completedRounds: 8, totalRounds: 8, peakWeightKg: nil), benchmark: nil)
        let unrelated = try Self.record(text: "XSB", title: "Other", benchmark: nil)
        let unsaved = try Self.record(text: "沙袋过肩", newPR: true, localSave: .notSaved)
        let records = [unrelated, rx, amrap, scaled, emom, unsaved]

        #expect(TrainingHistorySearch.filter(records: records, query: "最后一轮 FRAN", catalog: catalog).map(\.id) == [rx.id])
        #expect(TrainingHistorySearch.filter(records: records, query: "ＳＢ / 火箭推", wodType: .forTime,
            scaling: .rx, prOnly: true, movementID: custom.id, catalog: catalog).map(\.id) == [rx.id])
        #expect(TrainingHistorySearch.filter(records: records, query: "SB Toss", scaling: .scaled, catalog: catalog).map(\.id) == [scaled.id])
        #expect(TrainingHistorySearch.filter(records: records, query: "沙袋过肩", wodType: .amrap, catalog: catalog).map(\.id) == [amrap.id])
        #expect(TrainingHistorySearch.filter(records: records, query: "Sandbag", wodType: .emom, catalog: catalog).map(\.id) == [emom.id])
        #expect(Set(TrainingHistorySearch.filter(records: records, movementID: custom.id, catalog: catalog).map(\.id)) ==
            Set([rx.id, scaled.id, amrap.id, emom.id]))
    }

    @Test func progressionMatchesBenchmarkAndNamedWODInChronologicalOrder() throws {
        let first = try Self.record(dayOffset: -120, value: .forTime(seconds: 342), benchmark: "FRAN")
        let middle = try Self.record(dayOffset: -18, value: .forTime(seconds: 301), benchmark: nil)
        let latest = try Self.record(dayOffset: 0, title: "周三晚课", value: .forTime(seconds: 270), benchmark: "fran")
        let scaled = try Self.record(scaling: .scaled, value: .forTime(seconds: 240))
        let capp = try Self.record(value: .timeCapped(capSeconds: 360, completedReps: 60, remainingNote: nil))
        let amrapA = try Self.record(dayOffset: -45, text: "12 min AMRAP\n划船", title: "夜航 AMRAP",
            value: .amrap(rounds: 4, extraReps: 8), benchmark: nil)
        let amrapB = try Self.record(dayOffset: -4, text: "12 min AMRAP\n划船和引体", title: "夜航 AMRAP",
            value: .amrap(rounds: 5, extraReps: 12), benchmark: nil)
        let wrongDuration = try Self.record(text: "20 min AMRAP\n划船", title: "夜航 AMRAP",
            value: .amrap(rounds: 8, extraReps: 12), benchmark: nil)
        let history = [middle, scaled, amrapB, latest, wrongDuration, capp, first, amrapA]
        let series = WODProgressionSeries.aggregate(records: history)
        #expect(series.count == 2)
        let fran = try #require(series.first { $0.name == "Fran" })
        #expect(fran.points.map(\.id) == [first.id, middle.id, latest.id])
        #expect(fran.points.map(\.chartValue) == [342, 301, 270])
        #expect(fran.improvementText == "-1m12s" && fran.improved == true)
        #expect(WODProgressionSeries.aggregate(records: history, matching: [latest.id]) == [fran])
        let amrap = try #require(series.first { $0.name == "夜航 AMRAP" })
        #expect(amrap.points.map(\.id) == [amrapA.id, amrapB.id])
        #expect(amrap.improvementText == "+1 轮 4 次")
    }

    @Test func repeatWorkoutPersistsTodayAndTomorrowWithOriginalCourseAndPhotos() throws {
        let imageID = ImageID(UUID())
        let unsaved = try Self.record(localSave: .notSaved, whiteboardImages: [imageID])
        let today = ReviewFixture.day
        let tomorrow = try CalendarDay(year: today.year, month: today.month, day: today.day + 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil)
        let abilities = try AbilityProfile(records: [], selections: [], deletedRecordIDs: [])
        let consent = AIConsent(courseParsing: false, abilityRecommendations: false,
                               bodyInformation: false, providerModelTraining: false)
        let initial = LocalData(trainings: [], deletedTrainings: [], abilities: abilities,
            personalProfile: profile, preparation: .init(draft: nil, pendingPlan: nil), retiredPlans: [],
            aiConsent: consent, displayPreferences: .init(weightUnit: .kg))
        let store = FaultInjectingDocumentStore(disk: .init())
        let repo = try LocalTrainingRepository(store: store, initialData: initial)
        try repo.stage(unsaved)
        let record = try repo.retry(id: unsaved.id)
        let grant = AIConsentGrant(service: .deepseek, consent: consent)
        let gateway = FakeAIGateway(enabled: false, grant: grant)
        let advice = AdviceCoordinator(gateway: gateway.gateway, grant: grant, recommendationRevocation: .discardInFlight,
            abilities: abilities, profile: profile)
        let coordinator = try CaptureCoordinator(repository: repo, files: LocalDraftFiles(root: root),
            gateway: gateway.gateway, transport: OfflineTransport(), advice: advice)
        let queued = try coordinator.repeatTraining(record, on: tomorrow, today: today)
        #expect(coordinator.pendingPlan == nil && queued.effectiveScheduledDay == tomorrow)
        let pending = try coordinator.repeatTraining(record, on: today, today: today)
        #expect(queued.id != pending.id && pending.id != record.startSnapshot.planID)
        for plan in [queued, pending] {
            #expect(plan.content == record.startSnapshot.content)
            #expect(plan.whiteboardImages == [imageID])
            #expect(plan.boxReference == record.startSnapshot.boxReference)
        }
        let reopened = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: store.disk), initialData: initial)
        #expect(reopened.snapshot().contents.preparation.pendingPlan?.id == pending.id)
        #expect(reopened.snapshot().contents.preparation.queuedPlans.map(\.id) == [queued.id])
    }

    private final class OfflineTransport: DeviceSyncTransport {
        let channel = SyncChannel.preparation
        let isReachable = false
        func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
            completion(.notSent(.unknown))
        }
    }

    @Test(arguments: StickerStyle.allCases) func stickerPNGPreservesTransparentAndPaintedPixels(style: StickerStyle) throws {
        let artwork = ShareArtworkData(record: try Self.record(newPR: true))
        let image = try #require(PosterAndStickerRenderer.sticker(artwork, options: .init(style: style)))
        let data = try #require(PosterAndStickerRenderer.pngData(image))
        #expect(!data.isEmpty)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 1080 && decoded.height == Int(WorkoutStickerArtwork.size.height * 3))
        #expect(try pixelAlpha(decoded, x: 0, y: 0) == 0)
        #expect(try pixelAlpha(decoded, x: decoded.width - 1, y: decoded.height - 1) == 0)
        #expect(try pixelAlpha(decoded, x: decoded.width / 2, y: decoded.height / 2) > 140)
        let hidden = try #require(PosterAndStickerRenderer.sticker(artwork, options: .init(style: style,
            showHeartRate: false, showPR: false)))
        #expect(PosterAndStickerRenderer.pngData(hidden) != data)
    }

    @Test func rendersBoth9By16PostersAndMovesStickerInComposition() throws {
        let artwork = ShareArtworkData(record: try Self.record(newPR: true))
        for theme in PosterTheme.allCases {
            let image = try #require(PosterAndStickerRenderer.poster(artwork, theme: theme, showVenue: true))
            #expect(image.width == 1080 && image.height == 1920)
            #expect(try pixelAlpha(image, x: 0, y: 0) == 255)
        }
        let sample = StickerPhotoSource.demo(light: true)
        let top = try #require(PosterAndStickerRenderer.composite(artwork, options: .init(), position: .top, source: sample))
        let bottom = try #require(PosterAndStickerRenderer.composite(artwork, options: .init(), position: .bottom, source: sample))
        #expect(top.width == 1080 && top.height == 1920)
        #expect(try pixelAlpha(top, x: 0, y: 0) == 255)
        #expect(PosterAndStickerRenderer.pngData(top) != PosterAndStickerRenderer.pngData(bottom))
    }

    @Test func archivedWhiteboardKeepsOriginalBytesAndLegacyThumbnailFallback() throws {
        let artwork = ShareArtworkData(record: try Self.record())
        let image = try #require(PosterAndStickerRenderer.poster(artwork, theme: .warm, showVenue: true))
        let bytes = try #require(PosterAndStickerRenderer.pngData(image))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WhiteboardThumbnails(directory: directory)
        let id = ImageID(UUID()), legacyID = ImageID(UUID())
        try store.archive(bytes, id: id)
        let thumbnail = try store.image(id)
        #expect(try store.originalImage(id) == bytes)
        #expect(thumbnail != bytes)
        try thumbnail.write(to: directory.appendingPathComponent(legacyID.rawValue.uuidString + ".jpg"))
        #expect(try store.originalImage(legacyID) == thumbnail)
        try store.remove(id)
        #expect(throws: (any Error).self) { try store.originalImage(id) }
    }

    @Test(arguments: [ColorScheme.light, .dark]) func detailsStatisticsAndPhotoEditorRenderOffscreen(scheme: ColorScheme) throws {
        let record = try Self.record(newPR: true)
        let prior = try Self.record(dayOffset: -7)
        let calendar = ReviewFixture.calendar
        let detail = TrainingDetailView(record: record, calendar: calendar, catalog: nil, onNotes: { _ in })
        try render(detail.detailContent(for: record, exporting: false), scheme: scheme)
        let stats = try TrainingStatisticsView(records: [record, prior], calendar: calendar, initialDate: record.startedAt,
            catalog: MovementCatalog(), onNotes: { _ in })
        let month = try TrainingStatistics.monthly(records: [record, prior, record],
            month: ReviewFixture.month, calendar: calendar)
        #expect(month.personalRecordCount == 1)
        let series = try #require(WODProgressionSeries.aggregate(records: [record, prior]).first)
        try render(VStack {
            stats.historySearchControls
            WODProgressionCard(series: series)
            TrainingSearchResultCard(record: record, calendar: calendar)
        }, scheme: scheme)
        try render(SocialShareStudioView(record: record, mode: .photo).studioContent, scheme: scheme)
    }

    private func render(_ view: some View, scheme: ColorScheme) throws {
        let renderer = ImageRenderer(content: view.frame(width: 393).environment(\.colorScheme, scheme))
        let image = try #require(renderer.cgImage)
        #expect(image.width == 393 && image.height > 250)
    }

    private func pixelAlpha(_ image: CGImage, x: Int, y: Int) throws -> UInt8 {
        let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.data).assumingMemoryBound(to: UInt8.self)[3]
    }

    private static func record(dayOffset: Double = 0, text: String = "21-15-9 Thrusters + Pull-ups", title: String = "Fran",
                               note: String? = nil, scaling: WorkoutScaling = .rx, value: WODScoreValue = .forTime(seconds: 270),
                               benchmark: String? = "fran", newPR: Bool = false, localSave: LocalSaveStatus = .saved,
                               loadLaps: Bool = true, whiteboardImages: [ImageID] = []) throws -> TrainingRecord {
        let start = ReviewFixture.start.addingTimeInterval(dayOffset * 86_400)
        func time(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        func interval(_ from: TimeInterval, _ to: TimeInterval) throws -> RecordedInterval {
            try RecordedInterval(start: time(from), end: time(to))
        }
        let rounds = [80.0, 145, 227, 237].map { TrainingRound(part: .wod, timestamp: time($0), stageID: "main") }
            + [TrainingRound(part: .wod, timestamp: time(310), stageID: "second")]
        let stages = [
            WorkoutStage(id: "prep", title: "力量", partRole: .strengthAndSkill, text: "高翻"),
            WorkoutStage(id: "main", title: title, partRole: .wod, text: text, timer: StageTimerSpec.infer(from: text)),
            WorkoutStage(id: "second", title: "第二阶段", partRole: .wod, text: "划船")
        ]
        return try TrainingRecord(id: SessionID(UUID()), startedAt: start,
            conclusion: .ended(at: time(350), health: .notRequested),
            segments: [TimedSegment(part: .strengthAndSkill, interval: interval(0, 20), stageID: "prep"),
                       TimedSegment(part: .wod, interval: interval(20, 240), stageID: "main"),
                       TimedSegment(part: .wod, interval: interval(240, 280), kind: .transition, stageID: "second"),
                       TimedSegment(part: .wod, interval: interval(280, 350), stageID: "second")],
            pauses: [ActivePause(interval: interval(95, 106)), ActivePause(interval: interval(100, 110)),
                     ActivePause(interval: interval(250, 270))],
            heartRate: HeartRateSeries(samples: [HeartRateSample(timestamp: time(30), beatsPerMinute: 130),
                HeartRateSample(timestamp: time(60), beatsPerMinute: 150), HeartRateSample(timestamp: time(150), beatsPerMinute: 167),
                HeartRateSample(timestamp: time(225), beatsPerMinute: 186)], gaps: []),
            activeEnergy: EstimatedActiveEnergy(kilocalories: 215, completeness: .complete),
            startSnapshot: TrainingStartSnapshot(planID: PlanID(UUID()), planVersion: PlanVersionID(UUID()),
                enteredOn: ReviewFixture.day, content: .fromStages(stages),
                recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested),
                whiteboardImages: whiteboardImages, boxReference: .init(boxID: "fixture", boxName: "示例训练馆", trackName: "训练课", versionNumber: 1)),
            notes: TrainingNotes(strengthAndSkill: nil, wod: note, conditioning: nil), localSave: localSave,
            phoneSync: .acknowledged, rounds: loadLaps ? rounds : nil, wodScore: .init(value: value, scaling: scaling, benchmarkID: benchmark, stageID: "main"),
            prHighlights: newPR ? [PRHighlight(title: "Fran", newBest: "4:30")] : [], whiteboardImages: whiteboardImages)
    }
}
#endif
