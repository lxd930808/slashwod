import Foundation
import ImageIO
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODRepositoryTestSupport
import SlashWODSyncTestSupport
import Testing
import UniformTypeIdentifiers
@testable import SlashWODCore

@Suite("B04 白板、微信课表与分享") @MainActor
struct B04MultimodalAndShareTests {
    private static let course = "周三馆课：热身8分钟；A. 高翻+前蹲 E2MOMx6；B. 12min AMRAP 划船；C. For Time Cap 14:00 跳箱"
    private static let visualJSON = """
        {"version":1,"stages":[
          {"title":"热身参考","part":"wod","text":"热身 8 分钟","isWarmup":true},
          {"title":"Part B","part":"wod","text":"12min AMRAP 划船","isWarmup":false}
        ]}
        """

    @Test(arguments: [false, true])
    func bailianOnlyEncodesJPEGPayloadWithIndependentConsent(_ imageConsent: Bool) async throws {
        let image = try Self.image()
        let consent = Self.grant(images: imageConsent)
        let http = WireTransport(output: imageConsent ? Self.visualJSON
            : #"{"version":1,"groups":[{"part":"wod","sourceIDs":["fallback"],"decision":"keep"}]}"#)
        let backend = BailianBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only", visionModel: "qwen-vl-max"), transport: http)
        let gateway = ConsentAIGateway(backend: backend, enabled: true, grant: consent)
        let fallback = WorkoutSource(id: "fallback", occurrence: "fallback", text: "12min AMRAP 划船", unitStatus: .notApplicable)
        let output: Result<WorkoutParseReview, AIGatewayFailure> = await withCheckedContinuation { continuation in
            gateway.parseMultimodal(images: [image], fallbackSources: [fallback]) { continuation.resume(returning: $0) }
        }
        let review = try output.get()
        let request = try #require(http.requests.first)
        let bytes = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user"])
        #expect(messages[0]["content"] is String)
        if imageConsent {
            #expect(body["model"] as? String == "qwen-vl-max")
            let parts = try #require(messages[1]["content"] as? [[String: Any]])
            #expect(parts.map { $0["type"] as? String } == ["text", "image_url"])
            let url = (parts[1]["image_url"] as? [String: String])?["url"]
            #expect(url == "data:image/jpeg;base64," + image.base64EncodedString())
            #expect(review.content.effectiveStages.map(\.isWarmup) == [true, false])
        } else {
            let text = try #require(messages[1]["content"] as? String)
            #expect(text.contains("12min AMRAP 划船"))
            #expect(!String(decoding: bytes, as: UTF8.self).contains("base64"))
        }
        #expect(review.content.effectiveStages.last?.timer == .amrap(minutes: 12))
        #expect(http.requests.count == 1)
    }

    @Test(arguments: [false, true])
    func disabledOrNoCourseConsentRejectsBeforeTransport(_ enabled: Bool) async throws {
        let http = WireTransport(output: Self.visualJSON)
        let backend = BailianBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only"), transport: http)
        let gateway = ConsentAIGateway(backend: backend, enabled: enabled,
            grant: Self.grant(images: true, courseParsing: !enabled))
        let image = try Self.image()
        let result: Result<WorkoutParseReview, AIGatewayFailure> = await withCheckedContinuation { continuation in
            gateway.parseMultimodal(images: [image], fallbackSources: []) { continuation.resume(returning: $0) }
        }
        guard case .failure(let error) = result else { Issue.record("授权门禁应拒绝请求"); return }
        #expect(error == (enabled ? .consentRequired : .disabled))
        #expect(http.requests.isEmpty)
    }

    @Test(arguments: [CaptureParseFallback.offline, .timeout])
    func visualFailureSelectsLocalOCRAndCanConfirm(_ fallback: CaptureParseFallback) async throws {
        let rig = try Rig(images: true)
        defer { rig.clean() }
        let original = try Self.image()
        try rig.flow.begin(on: Fixture.day)
        try rig.flow.addImages([original])
        let id = try #require(rig.flow.draft?.images.references.first)
        let ocr = LocalOCR(text: Self.course)
        let controller = CaptureParseController(coordinator: rig.flow, ocr: ocr,
            visualTimeout: fallback == .timeout ? .milliseconds(120) : .seconds(10))
        controller.startParsing()
        await eventually { rig.ai.sentCount == 1 }
        #expect(await ocr.calls == 0)
        if fallback == .offline { rig.ai.complete(0, with: .failure(.offline)) }
        await eventually { !controller.isParsing }
        #expect(rig.flow.screen == .review && rig.flow.canConfirm)
        #expect(rig.flow.review?.parseFallback == fallback)
        #expect(rig.flow.review?.reviewedUsingLocalOCR == true)
        #expect(rig.flow.draft?.content.effectiveStages.map(\.title) == ["热身参考", "Part A", "Part B", "Part C"])
        #expect(try rig.flow.image(id) == original)
        #expect(await ocr.calls == 1)
        if fallback == .timeout {
            rig.ai.complete(0, with: .success(Data(Self.visualJSON.utf8)))
            await eventually { rig.ai.settledCount == 1 }
            #expect(rig.flow.draft?.content.effectiveStages.count == 4)
        }
        let plan = try rig.flow.confirm()
        #expect(plan.parseFallback == fallback && plan.whiteboardImages == [id])
    }

    @Test func imageConsentOffStartsOCRThenTimesOutWithoutUploadingImage() async throws {
        let rig = try Rig()
        defer { rig.clean() }
        try rig.flow.begin(on: Fixture.day)
        try rig.flow.addImages([Self.image()])
        let ocr = LocalOCR(text: Self.course)
        let controller = CaptureParseController(coordinator: rig.flow, ocr: ocr, visualTimeout: .milliseconds(120))
        controller.startParsing(fallbackToLocal: true)
        await eventually { rig.ai.sentCount == 1 }
        #expect(rig.ai.imageUploads.isEmpty && controller.isParsing)
        #expect(await ocr.calls == 1)
        await eventually { !controller.isParsing }
        #expect(rig.flow.review?.parseFallback == .timeout && rig.flow.canConfirm)
        rig.ai.complete(0, with: .failure(.offline))
        await eventually { rig.ai.settledCount == 1 }
    }

    @Test func visualSuccessWorksWithoutLocalOCR() async throws {
        let rig = try Rig(images: true)
        defer { rig.clean() }
        try rig.flow.begin(on: Fixture.day)
        try rig.flow.addImages([Self.image()])
        let ocr = LocalOCR(text: "")
        let controller = CaptureParseController(coordinator: rig.flow, ocr: ocr)
        controller.startParsing()
        await eventually { rig.ai.sentCount == 1 }
        #expect(rig.ai.imageUploads.first?.count == 1)
        rig.ai.complete(0, with: .success(Data(Self.visualJSON.utf8)))
        await eventually { !controller.isParsing }
        #expect(await ocr.calls == 0)
        #expect(rig.flow.review?.reviewedUsingVision == true)
        #expect(rig.flow.canConfirm)
    }

    @Test func pastedTextKeepsStagesEditableInBothDirections() throws {
        let rig = try Rig()
        defer { rig.clean() }
        try rig.flow.begin(on: Fixture.day)
        try rig.flow.parsePastedText(Self.course, useAI: false)
        let stages = rig.flow.editableStages
        #expect(stages.map(\.isWarmup) == [true, false, false, false])
        #expect(stages.map(\.timer) == [nil, .emom(everySeconds: 120, rounds: 6), .amrap(minutes: 12), .forTime(capMinutes: 14)])
        try rig.flow.addStage(part: .conditioning)
        let extra = try #require(rig.flow.editableStages.last)
        try rig.flow.removeEmptyStage(extra.id)
        try rig.flow.editStage(stages[2].id, title: "划船", text: "10min AMRAP 划船")
        #expect(rig.flow.draft?.content.wod.text.contains("10min AMRAP 划船") == true)
        try rig.flow.edit(.wod, text: "9min AMRAP 划船\n\nFor Time Cap 16:00 跳箱")
        #expect(rig.flow.editableStages.first(where: { $0.id == stages[2].id })?.timer == .amrap(minutes: 9))
        try rig.flow.editStage(stages[2].id, isWarmup: true)
        #expect(rig.flow.draft?.content.wod.text.contains("AMRAP") == false)
        try rig.flow.moveStage(stages[3].id, by: -1)
        #expect(rig.flow.editableStages[2].id == stages[3].id)
        #expect(rig.flow.canConfirm)
    }

    @Test func confirmedImagesAreResizedAndReachRecordThenCleanUpByReference() throws {
        let rig = try Rig()
        defer { rig.clean() }
        try rig.flow.begin(on: Fixture.day)
        let original = try Self.image()
        try rig.flow.addImages(Array(repeating: original, count: 4))
        let draftIDs = try #require(rig.flow.draft?.images.references)
        try rig.flow.parsePastedText(Self.course, useAI: false)
        let plan = try rig.flow.confirm()
        #expect(plan.whiteboardImages == Array(draftIDs.prefix(3)))
        #expect(throws: (any Error).self) { try rig.thumbnails.image(draftIDs[3]) }
        let id = try #require(plan.whiteboardImages.first)
        let jpg = try rig.thumbnails.image(id)
        let source = try #require(CGImageSourceCreateWithData(jpg as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 1280)
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        let acknowledged = try plan.withSyncStatus(.acknowledged(version: plan.version))
        let start = try TrainingSessionStateMachine.reduce(.init(plan: acknowledged),
            event: .command(.start(id: Fixture.session, authorization: .ready), source: .watch), at: Fixture.date).state
        let endIntent = try TrainingSessionStateMachine.reduce(start,
            event: .command(.requestEnd, source: .watch), at: Fixture.date.addingTimeInterval(30)).state
        let end = try TrainingSessionStateMachine.reduce(endIntent,
            event: .command(.confirmEnd, source: .watch), at: Fixture.date.addingTimeInterval(31)).state
        let record = try #require(end.completion).makeRecord(heartRate: .init(samples: [], gaps: []),
            activeEnergy: .init(kilocalories: nil, completeness: .missingSamples), notes: Fixture.notes,
            localSave: .notSaved, phoneSync: .notRequested)
        #expect(record.startSnapshot.whiteboardImages == plan.whiteboardImages)
        #expect(record.whiteboardImages == plan.whiteboardImages)
        try rig.repo.stage(record)
        try rig.repo.deleteTraining(id: record.id, status: .notApplicable)
        #expect(throws: (any Error).self) { try rig.thumbnails.image(id) }
    }

    @Test func repeatedOCRLinesKeepTheirOwnStageWhenSwitchingCandidates() throws {
        let rig = try Rig()
        defer { rig.clean() }
        try rig.flow.begin(on: Fixture.day)
        let repeated = "划船 500 m"
        let sources = [CourseStageParser.source(for: "Part A:"), CourseStageParser.source(for: repeated),
            CourseStageParser.source(for: "Part B:"),
            WorkoutSource(id: "b1", occurrence: "b", text: repeated, unitStatus: .notApplicable),
            WorkoutSource(id: "b2", occurrence: "b", text: "划船 5 m", unitStatus: .notApplicable)]
        try rig.flow.reviewRecognizedText(sources)
        let candidate = try #require(rig.flow.review?.candidates.first)
        #expect(candidate.appliedText == repeated)
        try rig.flow.resolve(candidate.id, sourceIDs: ["b2"])
        #expect(rig.flow.editableStages.map(\.text) == ["Part A:\n划船 500 m", "Part B:\n划船 5 m"])
    }

    @Test func abandoningDraftCleansStagedThumbnailWithoutTouchingConfirmedPhotos() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let image = try Self.image()
        try rig.flow.begin(on: Fixture.day)
        try rig.flow.addImages([image])
        try rig.flow.parsePastedText(Self.course, useAI: false)
        let plan = try rig.flow.confirm()
        let confirmed = try #require(plan.whiteboardImages.first)
        try rig.flow.begin(on: Fixture.day, supplementing: true)
        try rig.flow.addImages([image])
        let unconfirmed = try #require(rig.flow.draft?.images.references.first)
        try rig.thumbnails.archive(image, id: unconfirmed)
        try rig.flow.abandon()
        #expect(throws: (any Error).self) { try rig.thumbnails.image(unconfirmed) }
        #expect(try rig.thumbnails.image(confirmed).count > 0)
    }

    @Test func inboxPersistsBothDestinationsAndRetriesWithoutDuplicatePlans() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let writer = SharedCourseInbox(directory: rig.root.appendingPathComponent("SharedInbox"))
        let reader = SharedCourseInbox(directory: writer.directory)
        let calendar = Calendar(identifier: .gregorian)
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 12)))
        let content = TrainingContent.fromStages(CourseStageParser.stages(in: Self.course))
        let first = try SharedCourseEntry(destination: .today, content: content,
            images: [.init(data: Self.image())], at: date, calendar: calendar)
        let second = try SharedCourseEntry(destination: .tomorrow, content: content,
            at: date.addingTimeInterval(1), calendar: calendar)
        try writer.enqueue(first)
        try writer.enqueue(second)
        rig.store.writes = [.fail]
        #expect(try rig.flow.consume(reader, today: Fixture.day) == 1)
        #expect(try reader.pending().entries.map(\.id) == [first.id])
        #expect(rig.flow.pendingPlan == nil)
        #expect(rig.flow.queuedPlans.map(\.id) == [second.id])
        #expect(try rig.flow.consume(reader, today: Fixture.day) == 0)
        #expect(rig.flow.pendingPlan?.id == first.id)
        #expect(rig.flow.queuedPlans.first?.scheduledDay == (try CalendarDay(year: 2026, month: 10, day: 1)))
        #expect(try reader.pending().entries.isEmpty)
        #expect(try rig.thumbnails.image(try #require(first.images.first).id).count > 0)
        try writer.enqueue(first)
        #expect(try rig.flow.consume(reader, today: Fixture.day) == 0)
        #expect(rig.transport.submitted.count == 1)
        #expect(rig.flow.queuedPlans.map(\.id) == [second.id])
    }

    @Test func todaysShareWaitsUntilDraftIsConfirmedOrAbandoned() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let inbox = SharedCourseInbox(directory: rig.root.appendingPathComponent("SharedInbox"))
        try rig.flow.begin(on: Fixture.day)
        try rig.flow.parsePastedText(Self.course, useAI: false)
        let entry = try SharedCourseEntry(destination: .today, content: Fixture.content)
        try inbox.enqueue(entry)
        #expect(try rig.flow.consume(inbox, today: Fixture.day) == 0)
        #expect(rig.flow.pendingPlan == nil)
        #expect(try inbox.pending().entries.map(\.id) == [entry.id])
        let draftPlan = try rig.flow.confirm()
        #expect(try rig.flow.consume(inbox, today: Fixture.day) == 0)
        #expect(rig.flow.pendingPlan?.id == entry.id)
        #expect(rig.flow.queuedPlans.map(\.id) == [draftPlan.id])
    }

    private static func grant(images: Bool, courseParsing: Bool = true) -> AIConsentGrant {
        .init(service: .bailian, consent: .init(courseParsing: courseParsing, abilityRecommendations: false,
            bodyInformation: false, providerModelTraining: false, whiteboardImageUpload: images))
    }

    private static func image() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 2000, height: 1000, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        #expect(CGImageDestinationFinalize(output))
        return data as Data
    }

    private func eventually(_ test: () -> Bool) async {
        for _ in 0..<500 {
            if test() { return }
            try? await Task.sleep(for: .milliseconds(4))
        }
        Issue.record("未到达预期状态")
    }

    @MainActor private final class WireTransport: AIHTTPTransport {
        let output: String
        var requests: [URLRequest] = []
        init(output: String) { self.output = output }
        func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let data = try aiJSON(["choices": [["finish_reason": "stop", "message": ["content": output]]]])
            let response = try #require(HTTPURLResponse(url: BailianBackend.endpoint, statusCode: 200,
                httpVersion: nil, headerFields: nil))
            return (data, response)
        }
    }

    private actor LocalOCR: CaptureImageOCR {
        let text: String
        private(set) var calls = 0
        init(text: String) { self.text = text }
        func recognize(_ images: [(ImageID, Data)], progress: @Sendable (Int) async -> Void) async throws -> [WorkoutSource] {
            calls += 1
            await progress(images.count)
            return [CourseStageParser.source(for: text)]
        }
    }

    @MainActor private final class Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FaultInjectingDocumentStore(disk: .init())
        let transport = DeterministicSyncTransport(channel: .preparation)
        let repo: LocalTrainingRepository
        let ai: FakeAIGateway
        let thumbnails: WhiteboardThumbnails
        let flow: CaptureCoordinator

        init(images: Bool = false) throws {
            let grant = B04MultimodalAndShareTests.grant(images: images)
            ai = FakeAIGateway(enabled: true, grant: grant)
            thumbnails = .init(directory: root.appendingPathComponent("WhiteboardThumbnails"))
            let data = LocalData(trainings: [], deletedTrainings: [], abilities: Fixture.abilities,
                personalProfile: Fixture.profile, preparation: .init(draft: nil, pendingPlan: nil), retiredPlans: [],
                aiConsent: grant.consent, displayPreferences: .init(weightUnit: .kg))
            repo = try LocalTrainingRepository(store: store, initialData: data, thumbnails: thumbnails)
            let advice = AdviceCoordinator(gateway: ai.gateway, grant: grant, recommendationRevocation: .discardInFlight,
                abilities: data.abilities, profile: data.personalProfile)
            flow = CaptureCoordinator(repository: repo, files: try LocalDraftFiles(root: root.appendingPathComponent("Drafts")),
                gateway: ai.gateway, transport: transport, advice: advice, thumbnails: thumbnails)
        }

        func clean() { try? FileManager.default.removeItem(at: root) }
    }
}
