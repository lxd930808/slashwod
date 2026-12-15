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
    func deepseekOnlyEncodesJPEGPayloadWithIndependentConsent(_ imageConsent: Bool) async throws {
        let image = try Self.image()
        let consent = Self.grant(images: imageConsent)
        let http = WireTransport(output: imageConsent ? Self.visualJSON
            : #"{"version":1,"groups":[{"part":"wod","sourceIDs":["fallback"],"decision":"keep"}]}"#)
        let backend = DeepSeekBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only", visionModel: "deepseek-vision-test"), transport: http)
        let gateway = ConsentAIGateway(backend: backend, enabled: true, grant: consent)
        let fallback = WorkoutSource(id: "fallback", occurrence: "fallback", text: "12min AMRAP 划船", unitStatus: .notApplicable)
        let output: Result<WorkoutParseReview, AIGatewayFailure> = await withCheckedContinuation { continuation in
            gateway.parseMultimodal(images: Array(repeating: image, count: imageConsent ? 12 : 1), fallbackSources: [fallback]) { continuation.resume(returning: $0) }
        }
        let review = try output.get()
        let request = try #require(http.requests.first)
        let bytes = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(body["reasoning_effort"] as? String == "high")
        #expect((body["thinking"] as? [String: String]) == ["type": "enabled"])
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user"])
        #expect(messages[0]["content"] is String)
        if imageConsent {
            #expect(body["model"] as? String == "deepseek-vision-test")
            #expect((body["response_format"] as? [String: String])?["type"] == "json_object")
            let parts = try #require(messages[1]["content"] as? [[String: Any]])
            #expect(parts.map { $0["type"] as? String } == ["text"] + Array(repeating: "image_url", count: 12))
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
        let backend = DeepSeekBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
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
        if fallback == .offline { rig.ai.complete(0, with: .failure(.offline.withCode(.netOffline))) }
        await eventually { !controller.isParsing }
        #expect(rig.flow.screen == .review && rig.flow.canConfirm)
        #expect(rig.flow.review?.parseFallback == fallback)
        #expect(rig.flow.review?.parseDiagnosticCode == (fallback == .offline ? .netOffline : .netTimeout))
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

    @Test func visualRequestEncodesTargetDateAndAcceptsCodeFencedJSON() async throws {
        let image = try Self.image()
        let fencedVisualJSON = """
            ```json
            {"version":1,"stages":[{"title":"WOD 1","part":"wod","text":"13分钟循环\\n3次 倒立撑\\n过头蹲（35/25公斤）","isWarmup":false}]}
            ```
            """
        let http = WireTransport(output: fencedVisualJSON)
        let backend = DeepSeekBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only"), transport: http)
        let consent = AIConsentGrant(service: .deepseek,
            consent: .init(courseParsing: true, abilityRecommendations: false, bodyInformation: false,
                providerModelTraining: true, whiteboardImageUpload: true))
        let gateway = ConsentAIGateway(backend: backend, enabled: true, grant: consent)
        let targetDay = try CalendarDay(year: 2026, month: 11, day: 27)
        let output: Result<WorkoutParseReview, AIGatewayFailure> = await withCheckedContinuation { continuation in
            gateway.parseMultimodal(images: [image], fallbackSources: [], targetDay: targetDay) { continuation.resume(returning: $0) }
        }
        let review = try output.get()
        #expect(review.content.effectiveStages.count == 1)
        #expect(review.content.effectiveStages.first?.timer == .amrap(minutes: 13))
        let request = try #require(http.requests.first)
        let requestBody = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: requestBody) as? [String: Any])
        #expect((body["response_format"] as? [String: String])?["type"] == "json_object")
        let messages = try #require(body["messages"] as? [[String: Any]])
        let parts = try #require(messages[1]["content"] as? [[String: Any]])
        let promptText = try #require(parts.first?["text"] as? String)
        #expect(promptText.contains("2026-11-27"))
    }

    @Test func multiDateBilingualWODListSelectsTargetDayAndPrefersChinese() throws {
        let miniProgramList = """
        15:09 5G 89
        WOD列表
        选择日期
        CrossFit常规课
        填写成绩
        2026.11.27 06:30:00
        WOD1
        AMRAP 13
        3 HSPU
        3-3/6-6/9-9.....
        overhead squat (35/25KG)
        pull-up
        13分钟循环
        3次 倒立撑
        3-3/6-6/9-9.....
        过头蹲（35/25公斤）
        引体向上
        CrossFit常规课
        填写成绩
        2026.11.26 06:30:00
        WOD1
        EMOM 24
        15/12 cal row
        8 Alt DB snatch
        13/11 cal ski
        4*(4 push up +1 burpee bar touch)
        EMOM 24
        15/12卡 划船
        8次 交替哑铃抓举
        """
        let day27 = try CalendarDay(year: 2026, month: 11, day: 27)
        let stages27 = CourseStageParser.stages(in: miniProgramList, targetDay: day27)
        #expect(stages27.count == 1)
        #expect(stages27[0].partRole == .wod)
        #expect(stages27[0].timer == .amrap(minutes: 13))
        #expect(stages27[0].text.contains("13分钟循环"))
        #expect(stages27[0].text.contains("3次 倒立撑"))
        #expect(stages27[0].text.contains("过头蹲（35/25公斤）"))
        #expect(!stages27[0].text.contains("overhead squat"))
        #expect(!stages27[0].text.contains("EMOM 24"))
        #expect(!stages27[0].text.contains("填写成绩"))

        let day26 = try CalendarDay(year: 2026, month: 11, day: 26)
        let rig = try Rig()
        defer { rig.clean() }
        try rig.flow.begin(on: day26)
        try rig.flow.parsePastedText(miniProgramList, useAI: false)
        let stages26 = rig.flow.editableStages
        #expect(stages26.count == 1)
        #expect(stages26[0].partRole == .wod)
        #expect(stages26[0].timer == .emom(everySeconds: 60, rounds: 24))
        #expect(stages26[0].text.contains("15/12卡 划船"))
        #expect(stages26[0].text.contains("8次 交替哑铃抓举"))
        #expect(stages26[0].text.contains("13/11 cal ski"))
        #expect(stages26[0].text.contains("4*(4 push up +1 burpee bar touch)"))
        #expect(!stages26[0].text.contains("15/12 cal row"))
        #expect(!stages26[0].text.contains("8 Alt DB snatch"))
        #expect(!stages26[0].text.contains("倒立撑"))

        // 混合中英文但动作不同的真实课表绝不能误判为双语重复而丢失动作或计时器。
        let mixedChipper = "10 Pull-up\n10 Push-up\n10 仰卧起坐\n10 深蹲"
        let chipperStages = CourseStageParser.stages(in: mixedChipper)
        #expect(chipperStages.count == 1)
        #expect(chipperStages[0].text == mixedChipper)

        let mixedAMRAP = "AMRAP 15\n15 cal row\n15 T2B\n15 墙球\n15 跳箱"
        let amrapStages = CourseStageParser.stages(in: mixedAMRAP)
        #expect(amrapStages.count == 1)
        #expect(amrapStages[0].timer == .amrap(minutes: 15))
        #expect(amrapStages[0].text == mixedAMRAP)

        let mixedStrength = "5x5 Back Squat\n5x5 卧推"
        let strengthStages = CourseStageParser.stages(in: mixedStrength)
        #expect(strengthStages.count == 1)
        #expect(strengthStages[0].text == mixedStrength)

        let singleLineBilingual = "5x5 Back Squat 80kg\n5x5 后蹲 80公斤"
        let collapsedSingle = CourseStageParser.stages(in: singleLineBilingual)
        #expect(collapsedSingle.count == 1)
        #expect(collapsedSingle[0].text == "5x5 后蹲 80公斤")
    }

    private static func grant(images: Bool, courseParsing: Bool = true) -> AIConsentGrant {
        .init(service: .deepseek, consent: .init(courseParsing: courseParsing, abilityRecommendations: false,
            bodyInformation: false, providerModelTraining: true, whiteboardImageUpload: images))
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
            let response = try #require(HTTPURLResponse(url: DeepSeekBackend.endpoint, statusCode: 200,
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

    @Test func presetStagesCanBeEditedReorderedAndDeletedWithoutAnEmptyDraft() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let flow = rig.flow
        try flow.beginStages(on: Fixture.day)
        for kind in WorkoutStageKind.allCases { try flow.addStage(preset: kind) }
        #expect(flow.editableStages.map(\.stageKind) == WorkoutStageKind.allCases.map(Optional.some))
        #expect(flow.editableStages.map(\.isWarmup) == [true, false, false, true, false])
        let wod = flow.editableStages[2].id
        try flow.editStage(wod, title: "主训练", text: "12 min AMRAP 划船")
        #expect(flow.editableStages[2].timer == .amrap(minutes: 12))
        try flow.editStage(wod, timer: .amrap(minutes: 12))
        try flow.editStage(wod, text: "15 min AMRAP 划船")
        #expect(flow.editableStages[2].timer == .amrap(minutes: 12))
        try flow.editStage(wod, inferTimer: true)
        #expect(flow.editableStages[2].timer == .amrap(minutes: 15))
        try flow.moveStage(wod, by: -1)
        #expect(flow.editableStages[1].id == wod)
        try flow.removeStage(wod)
        #expect(!flow.editableStages.contains { $0.id == wod })
        try flow.discardDraftIfEmpty()
        #expect(flow.draft == nil)
        #expect(rig.repo.snapshot().contents.preparation.draft == nil)
        try flow.beginStages(on: Fixture.day)
        try flow.addImages([Data([1])])
        try flow.discardDraftIfEmpty()
        #expect(flow.draft != nil)
    }

    @Test func closingAnUnchangedCourseEditClearsTheDraftAndAllowsANewSchedule() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let flow = rig.flow
        let today = Fixture.day
        let tomorrow = try CalendarDay(year: 2026, month: 10, day: 1)
        let benchmark = try #require(BenchmarkWODCatalog.search("Fran").first)
        let plan = try flow.schedule(benchmark.plan(enteredOn: today, scheduledDay: today), on: today, today: today)

        try flow.begin(on: today, editing: true)
        try flow.discardDraftIfEmpty()

        #expect(flow.draft == nil)
        #expect(rig.repo.snapshot().contents.preparation.draft == nil)
        #expect(flow.pendingPlan?.version == plan.version)
        #expect(flow.pendingPlan?.content == plan.content)
        try flow.begin(on: today, scheduledDay: tomorrow)
        #expect(flow.draft?.scheduledDay == tomorrow)
    }

    enum CourseEditChange: CaseIterable, Sendable {
        case deleteAllStages, scheduledDay, subjects, addedImage, importedImage
    }

    @Test(arguments: CourseEditChange.allCases)
    func closingAChangedCourseEditPreservesTheDraft(_ change: CourseEditChange) throws {
        let rig = try Rig()
        defer { rig.clean() }
        let flow = rig.flow
        let today = Fixture.day
        let benchmark = try #require(BenchmarkWODCatalog.search("Fran").first)
        let plan = try flow.schedule(benchmark.plan(enteredOn: today, scheduledDay: today), on: today, today: today)
        try flow.begin(on: today, editing: true)

        switch change {
        case .deleteAllStages:
            for stage in flow.editableStages { try flow.removeStage(stage.id) }
        case .scheduledDay:
            let tomorrow = try CalendarDay(year: 2026, month: 10, day: 1)
            try flow.setScheduledDay(tomorrow, today: today)
        case .subjects:
            try flow.unlinkMovement(#require(plan.subjects.first).id)
        case .addedImage:
            try flow.addImages([Self.image()])
        case .importedImage:
            try flow.addImages([Self.image()])
            try flow.finishImageBatch()
            #expect(flow.draft?.images.references.isEmpty == true)
        }
        let editedDraft = try #require(flow.draft)
        let editedReview = try #require(flow.review)

        try flow.discardDraftIfEmpty()

        #expect(flow.draft == editedDraft)
        #expect(flow.review == editedReview)
        #expect(rig.repo.snapshot().contents.preparation.draft == editedDraft)
        #expect(flow.pendingPlan?.version == plan.version)
    }

    @Test func pastedAndOCRImportsAppendOnlyTheTargetDayIncludingCooldown() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let target = try CalendarDay(year: 2026, month: 12, day: 2)
        let other = try CalendarDay(year: 2026, month: 12, day: 1)
        let flow = rig.flow
        try flow.beginStages(on: other)
        try flow.setScheduledDay(target, today: other)
        try flow.addStage(preset: .strengthAndSkill)
        let initial = try #require(flow.editableStages.first?.id)
        try flow.editStage(initial, text: "前蹲 5×5")
        let source = """
        【12月1日 周二】
        WOD：10 分钟波比
        【12月2日 周三】
        Part B WOD：12 min AMRAP 划船
        Cool-down：髋屈肌拉伸
        """
        try flow.parsePastedText(source, useAI: false)
        #expect(flow.editableStages.map(\.stageKind) == [.strengthAndSkill, .wod, .cooldown])
        #expect(flow.editableStages.first?.id == initial)
        #expect(flow.editableStages.last?.isWarmup == true)
        #expect(flow.editableStages[1].timer == .amrap(minutes: 12))
        #expect(!flow.editableStages.contains { $0.text.contains("波比") })
        try flow.reviewRecognizedText([
            CourseStageParser.source(for: "12/1"),
            CourseStageParser.source(for: "WOD: 跳箱"),
            CourseStageParser.source(for: "12/2"),
            CourseStageParser.source(for: "热身：3 分钟空杆"),
        ])
        #expect(flow.editableStages.map(\.stageKind) == [.strengthAndSkill, .wod, .cooldown, .warmup])
        #expect(CourseStageParser.stages(in: source, targetDay: Fixture.day).isEmpty)
        let result = try VisualWorkoutParseValidator.validate(Data("""
        {"version":1,"stages":[{"title":"拉伸收尾","part":"conditioning","text":"舒展","isWarmup":false}]}
        """.utf8))
        #expect(result.content.effectiveStages.first?.stageKind == .cooldown)
        #expect(result.content.effectiveStages.first?.isWarmup == true)
    }

    @Test func eachParsedImageBatchReleasesTheSelectionLimitAndKeepsTheLatestReferences() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let flow = rig.flow
        try flow.beginStages(on: Fixture.day)
        let image = try Self.image()
        try flow.addImages(Array(repeating: image, count: SelectedImages.maxCount))
        try flow.reviewRecognizedText([CourseStageParser.source(for: "热身：空杆")])
        try flow.finishImageBatch()
        #expect(flow.draft?.images.references.isEmpty == true)
        try flow.addImages([image])
        let secondBatch = try #require(flow.draft?.images.references.first)
        try flow.reviewRecognizedText([CourseStageParser.source(for: "WOD: 12 min AMRAP 跳箱")])
        try flow.finishImageBatch()
        let confirmed = try flow.confirm(today: Fixture.day)
        #expect(confirmed.whiteboardImages.first == secondBatch)
        #expect(confirmed.whiteboardImages.count == WhiteboardThumbnails.limit)
        #expect(confirmed.content.effectiveStages.map(\.stageKind) == [.warmup, .wod])
    }

    @Test func scheduledCourseActivatesOnceAndBenchmarkCanAppendReplaceOrOpenAnEditableCopy() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let flow = rig.flow
        let first = try #require(BenchmarkWODCatalog.search("Fran").first)
        let second = try #require(BenchmarkWODCatalog.search("Cindy").first)
        let today = try CalendarDay(year: 2026, month: 12, day: 2)
        let tomorrow = try CalendarDay(year: 2026, month: 12, day: 3)
        let later = try CalendarDay(year: 2026, month: 12, day: 4)
        let early = try first.plan(enteredOn: Fixture.day, scheduledDay: Fixture.day)
        let due = try second.plan(enteredOn: Fixture.day, scheduledDay: today)
        let next = try first.plan(enteredOn: Fixture.day, scheduledDay: tomorrow)
        try flow.schedule(early, on: Fixture.day, today: Fixture.day)
        try flow.schedule(due, on: today, today: Fixture.day)
        try flow.schedule(next, on: tomorrow, today: Fixture.day)
        let sent = rig.transport.submitted.count
        let active = try #require(try flow.activateScheduledPlanIfNeeded(today: today))
        #expect(active.id == due.id)
        #expect(rig.transport.submitted.count == sent + 1)
        #expect(flow.queuedPlans.contains { $0.id == next.id })
        #expect(try flow.activateScheduledPlanIfNeeded(today: today) == nil)

        let scaled = try first.plan(enteredOn: today, scheduledDay: today, scaling: .scaled)
        let appended = try flow.importPlan(scaled, on: today, today: today, resolution: .appendStages)
        #expect(appended.id == active.id && appended.version != active.version)
        #expect(appended.content.effectiveStages.map(\.title) == ["Cindy", "Fran"])
        #expect(appended.content.effectiveStages.last?.text.contains(first.scaledText) == true)

        try flow.beginBenchmark(scaled, today: today, resolution: .appendStages)
        #expect(flow.editableStages.map(\.title) == ["Cindy", "Fran", "Fran"])
        #expect(Set(flow.editableStages.map(\.id)).count == 3)
        #expect(flow.pendingPlan?.version == appended.version)
        try flow.abandon()

        let replacement = try flow.importPlan(scaled, on: today, today: today, resolution: .replace)
        #expect(replacement.content.effectiveStages.map(\.title) == ["Fran"])
        #expect(!flow.queuedPlans.contains { $0.id == appended.id })
        #expect(flow.queuedPlans.contains { $0.id == next.id })
        #expect(try flow.activateScheduledPlanIfNeeded(today: later) == nil)
        #expect(flow.pendingPlan == nil)
        #expect(flow.queuedPlan(id: replacement.id)?.version == replacement.version)
    }

    @Test(arguments: [SessionControlSource.watch, .phoneSolo])
    func startSkipsReferenceStagesAndPreservesTimedWarmupAndCooldown(_ source: SessionControlSource) throws {
        let rig = try Rig()
        defer { rig.clean() }
        let flow = rig.flow
        try flow.beginStages(on: Fixture.day)
        for kind in [WorkoutStageKind.warmup, .warmup, .wod, .cooldown, .cooldown] {
            try flow.addStage(preset: kind)
            let stage = try #require(flow.editableStages.last)
            try flow.editStage(stage.id, text: stage.title + " 练习")
        }
        let stages = flow.editableStages
        try flow.editStage(stages[1].id, isWarmup: false)
        try flow.editStage(stages[3].id, isWarmup: false)
        let plan = try flow.confirm(today: Fixture.day)
        let synced = try plan.withSyncStatus(.acknowledged(version: plan.version))
        let start = Date(timeIntervalSinceReferenceDate: 20_000)
        var state = TrainingSessionState(plan: synced)
        #expect(state.availableStages.map(\.id) == [stages[1].id, stages[2].id, stages[3].id])
        state = try TrainingSessionStateMachine.reduce(state,
            event: .command(.start(id: SessionID(UUID()), authorization: .ready), source: source), at: start).state
        #expect(state.currentStage?.id == stages[1].id)
        #expect(state.nextStage?.id == stages[2].id)
        state = try TrainingSessionStateMachine.reduce(state, event: .command(.advanceStage(stages[2].id), source: source),
            at: start.addingTimeInterval(60)).state
        #expect(state.nextStage?.id == stages[3].id)
        let snapshot = try #require(state.snapshot)
        #expect(snapshot.content == plan.content)

        try flow.begin(on: Fixture.day, editing: true)
        try flow.editStage(stages[2].id, text: "准备阶段的修改")
        flow.isTrainingActive = { true }
        #expect(throws: CaptureError.workoutActive) { try flow.confirm(today: Fixture.day) }
        #expect(flow.pendingPlan?.version == plan.version)
        #expect(state.snapshot?.content == plan.content)
    }

    @Test func unmodifiedEditingDraftIsDiscardedSilentlyWhileModifiedEditIsPreserved() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let flow = rig.flow
        try flow.beginStages(on: Fixture.day)
        try flow.addStage(preset: .wod)
        let stageID = try #require(flow.editableStages.first?.id)
        try flow.editStage(stageID, text: "10 min AMRAP 10 波比")
        _ = try flow.confirm(today: Fixture.day)

        try flow.begin(on: Fixture.day, editing: true)
        #expect(flow.draft != nil)
        try flow.discardDraftIfEmpty()
        #expect(flow.draft == nil)
        #expect(rig.repo.snapshot().contents.preparation.draft == nil)

        try flow.begin(on: Fixture.day, editing: true)
        let editingStageID = try #require(flow.editableStages.first?.id)
        try flow.editStage(editingStageID, text: "12 min AMRAP 10 波比")
        try flow.discardDraftIfEmpty()
        #expect(flow.draft != nil)
        #expect(flow.editableStages.first?.text == "12 min AMRAP 10 波比")
    }

    @Test func stalePendingPlanRollsIntoQueueNextDayAndCanBeReactivated() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let flow = rig.flow
        let day1 = Fixture.day
        let day2 = try CalendarDay(year: 2026, month: 10, day: 1)
        try flow.beginStages(on: day1)
        try flow.addStage(preset: .wod)
        let stageID = try #require(flow.editableStages.first?.id)
        try flow.editStage(stageID, text: "15 min AMRAP 10 卧推 15 划船")
        let plan = try flow.confirm(today: day1)
        #expect(flow.pendingPlan?.id == plan.id)
        #expect(flow.advice.pendingPlan?.id == plan.id)

        // 当天不收起。
        #expect(try flow.activateScheduledPlanIfNeeded(today: day1) == nil)
        #expect(flow.pendingPlan?.id == plan.id)

        // 训练进行中不收起。
        flow.isTrainingActive = { true }
        #expect(try flow.activateScheduledPlanIfNeeded(today: day2) == nil)
        #expect(flow.pendingPlan?.id == plan.id)
        flow.isTrainingActive = { false }

        // 正在编辑旧课表的草稿尚未结束时，不破坏其 basePlan。
        try flow.begin(on: day1, editing: true)
        #expect(try flow.activateScheduledPlanIfNeeded(today: day2) == nil)
        #expect(flow.pendingPlan?.id == plan.id)
        try flow.abandon()

        // 跨日无新排期时，昨日未练课表自动归入排期队列，今日恢复空态。
        #expect(try flow.activateScheduledPlanIfNeeded(today: day2) == nil)
        #expect(flow.pendingPlan == nil)
        #expect(flow.sync == nil && flow.confirmedPlan == nil && flow.advice.pendingPlan == nil)
        let archived = try #require(flow.queuedPlan(id: plan.id))
        #expect(archived.version == plan.version && archived.content == plan.content)
        #expect(archived.enteredOn == day1 && archived.effectiveScheduledDay == day1)
        #expect(archived.watchSync == .notRequested)

        // 重复触发保持幂等，不重复入队。
        #expect(try flow.activateScheduledPlanIfNeeded(today: day2) == nil)
        #expect(flow.queuedPlans.count == 1)

        // 用户仍可手动将昨日课表重新设为今日待练。
        let reactivated = try flow.activateQueuedPlan(id: plan.id, today: day2)
        #expect(reactivated.id == plan.id && reactivated.effectiveScheduledDay == day2)
        #expect(flow.pendingPlan?.id == plan.id && flow.queuedPlans.isEmpty)
        #expect(try flow.activateScheduledPlanIfNeeded(today: day2) == nil)
        #expect(flow.pendingPlan?.id == plan.id)
    }

    @Test func removingQueuedPlanCleansOnlyUnreferencedWhiteboardThumbnails() throws {
        let rig = try Rig()
        defer { rig.clean() }
        let today = try CalendarDay(year: 2026, month: 9, day: 20)
        let tomorrow = try CalendarDay(year: 2026, month: 9, day: 21)
        let later = try CalendarDay(year: 2026, month: 9, day: 22)
        let bytes = try Self.image()

        // 1. 独享图片的未来排期：删除后应回收缩略图。
        try rig.flow.begin(on: today, scheduledDay: tomorrow)
        try rig.flow.addImages([bytes])
        try rig.flow.parsePastedText(Self.course, useAI: false)
        let exclusivePlan = try rig.flow.confirm(today: today)
        let exclusiveImage = try #require(exclusivePlan.whiteboardImages.first)
        #expect(try rig.thumbnails.image(exclusiveImage).count > 0)

        // 2. 与今日待练共用图片的未来排期：删除排期后图片仍需保留给今日待练。
        try rig.flow.begin(on: today)
        try rig.flow.addImages([bytes])
        try rig.flow.parsePastedText(Self.course, useAI: false)
        let activePlan = try rig.flow.confirm(today: today)
        let sharedImage = try #require(activePlan.whiteboardImages.first)
        let repeatedQueued = try rig.flow.schedule(activePlan, on: later, today: today)
        #expect(repeatedQueued.whiteboardImages == [sharedImage])

        try rig.flow.removeQueuedPlan(id: exclusivePlan.id)
        #expect(throws: (any Error).self) { try rig.thumbnails.image(exclusiveImage) }

        try rig.flow.removeQueuedPlan(id: repeatedQueued.id)
        #expect(try rig.thumbnails.image(sharedImage).count > 0)
        #expect(rig.flow.pendingPlan?.id == activePlan.id && rig.flow.queuedPlans.isEmpty)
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
