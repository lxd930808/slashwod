import Foundation
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport
import Testing
@testable import SlashWODCore

@Suite("B05 同馆频道、班次与口令") @MainActor
struct B05BoxChannelTests {
    private let server = URL(string: "https://channel.example.test")!
    private let boxID = "12345678-1234-1234-1234-123456789abc"
    private let day = try! CalendarDay(year: 2026, month: 11, day: 25)

    @Test func localCreatesAndRestoresSubscriptionsVersionsAndClaims() async throws {
        let storage = temporaryStore()
        defer { try? FileManager.default.removeItem(at: storage.deletingLastPathComponent()) }
        let gateway = LocalSeededBoxChannelGateway(storageURL: storage)
        let input = try NewBoxChannel(name: "IronForge 静安", city: "上海")
        let box = try await gateway.create(input)
        #expect(try await gateway.create(input).id == box.id)
        #expect(try await gateway.search("ironforge 上海").value == [box])
        try gateway.subscribe(to: box)
        let firstInput = try publication(track: box.defaultTracks[0], text: "12min AMRAP · 25kg")
        let v1 = try await gateway.publish(boxID: box.id, publication: firstInput)
        let lifting = try await gateway.publish(boxID: box.id, publication: publication(track: box.defaultTracks[1], text: "抓举 5 × 2"))
        let v2 = try await gateway.publish(boxID: box.id, publication: publication(track: box.defaultTracks[0],
            text: "12min AMRAP · 30kg", note: "修正女子重量", base: 1))
        #expect(v1.versionNumber == 1)
        #expect(v2.versionNumber == 2)
        #expect(lifting.versionNumber == 1)
        #expect(try await gateway.publish(boxID: box.id, publication: firstInput).id == v1.id)
        await #expect(throws: BoxChannelError.conflict) {
            try await gateway.publish(boxID: box.id, publication: publication(track: box.defaultTracks[0],
                text: "过期修订", note: "旧版", base: 1))
        }
        let code = try BoxShareCode(v2.shareCode.lowercased())
        #expect(code.isLocal)
        #expect(v1.shareCode != v2.shareCode)
        #expect(gateway.parseLink(gateway.shareURL(for: .share(code))) == .share(code))
        #expect(try await gateway.preview(code).syncCount == 0)
        #expect(try await gateway.claim(code).syncCount == 1)

        let restored = LocalSeededBoxChannelGateway(storageURL: storage)
        #expect(restored.currentBox?.box == box)
        let schedule = try await restored.daily(boxID: box.id, day: day).value
        #expect(schedule.tracks.map(\.trackName) == box.defaultTracks)
        #expect(schedule.tracks[0].latest?.id == v2.id)
        #expect(schedule.tracks[0].history == [v1])
        #expect(schedule.tracks[1].latest == lifting)
        #expect(schedule.tracks[2].latest == nil)
        #expect(try await restored.claim(code).syncCount == 2)
        #expect(try await restored.claim(BoxShareCode(v1.shareCode)).trainingContent.wod.text == "12min AMRAP · 25kg")

        let another = try await restored.create(NewBoxChannel(name: "East Box", city: "苏州"))
        try restored.subscribe(to: another)
        try restored.subscribe(to: box)
        let switched = LocalSeededBoxChannelGateway(storageURL: storage)
        #expect(switched.subscriptions.map(\.id) == [box.id, another.id])
    }

    @Test func unsubscribesAndDeletesUserCreatedLocalBoxesOnly() async throws {
        let storage = temporaryStore()
        defer { try? FileManager.default.removeItem(at: storage.deletingLastPathComponent()) }
        let gateway = LocalSeededBoxChannelGateway(storageURL: storage)
        #expect(!gateway.isCloudConfigured)

        let samples = try await gateway.search("").value
        #expect(samples.count == 1)
        let sample = try #require(try await gateway.search("CrossFit Slash").value.first)
        #expect(sample.name == "CrossFit Slash")
        #expect(!gateway.canDeleteLocally(sample))
        try gateway.subscribe(to: sample)

        let custom = try await gateway.create(NewBoxChannel(name: "待删除本机馆", city: "杭州"))
        #expect(gateway.canDeleteLocally(custom))
        try gateway.subscribe(to: custom)
        let published = try await gateway.publish(boxID: custom.id,
            publication: publication(track: custom.defaultTracks[0], text: "10min EMOM · 10 俯卧撑"))
        #expect(gateway.currentBox?.id == custom.id)

        // Built-in samples can be unsubscribed but not deleted locally.
        #expect(throws: BoxChannelError.notFound) {
            try gateway.deleteLocalBox(id: sample.id)
        }

        // Unsubscribing the active box promotes the next subscribed box.
        try gateway.unsubscribe(boxID: custom.id)
        #expect(gateway.currentBox?.id == sample.id)
        #expect(gateway.subscriptions.map(\.id) == [sample.id])
        #expect(try await gateway.search("待删除本机馆").value == [custom])

        // Re-subscribing and deleting removes the box, its subscription, and its local versions.
        try gateway.subscribe(to: custom)
        try gateway.deleteLocalBox(id: custom.id)
        #expect(gateway.currentBox?.id == sample.id)
        #expect(try await gateway.search("待删除本机馆").value.isEmpty)
        await #expect(throws: BoxChannelError.notFound) {
            try await gateway.box(id: custom.id)
        }
        await #expect(throws: BoxChannelError.notFound) {
            try await gateway.preview(BoxShareCode(published.shareCode))
        }

        // Unsubscribing the sample leaves no active box, and persists across reloads.
        try gateway.unsubscribe(boxID: sample.id)
        let reloaded = LocalSeededBoxChannelGateway(storageURL: storage)
        #expect(reloaded.currentBox == nil)
        #expect(reloaded.subscriptions.isEmpty)
        #expect(try await reloaded.search("待删除本机馆").value.isEmpty)
        #expect(try await reloaded.search("CrossFit Slash").value.first?.id == sample.id)
    }

    @Test func cloudGatewayAllowsUnsubscribingCloudBoxAndDeletingLocalBox() async throws {
        let storage = temporaryStore()
        defer { try? FileManager.default.removeItem(at: storage.deletingLastPathComponent()) }
        let box = boxJSON()
        let gateway = try URLSessionBoxChannelGateway(baseURL: server, storageURL: storage,
                                                      transport: Transport([.init(200, ["boxes": [box]])]))
        #expect(gateway.isCloudConfigured)
        let cloud = try #require(try await gateway.search("Cloud").value.first)
        #expect(!gateway.canDeleteLocally(cloud))
        try gateway.subscribe(to: cloud)

        let local = try await gateway.create(NewBoxChannel(name: "离线临时馆", city: "上海"), locally: true)
        #expect(gateway.canDeleteLocally(local))
        try gateway.subscribe(to: local)
        #expect(gateway.currentBox?.id == local.id)

        #expect(throws: BoxChannelError.notFound) {
            try gateway.deleteLocalBox(id: cloud.id)
        }

        try gateway.deleteLocalBox(id: local.id)
        #expect(gateway.currentBox?.id == cloud.id)

        try gateway.unsubscribe(boxID: cloud.id)
        #expect(gateway.currentBox == nil)
        #expect(gateway.subscriptions.isEmpty)
    }

    @Test func publishesAndImportsSeparateDaysWithStageSemantics() async throws {
        let gateway = LocalSeededBoxChannelGateway()
        let box = try await gateway.create(NewBoxChannel(name: "编排测试馆", city: "上海"))
        let future = try CalendarDay(year: 2026, month: 11, day: 27)
        let track = box.defaultTracks[0]
        let cooldown = WorkoutStage(id: "cooldown", title: "放松", partRole: .conditioning,
            text: "拉伸 5 分钟", isWarmup: true, stageKind: .cooldown)
        let first = try await gateway.publish(boxID: box.id, publication: publication(track: track, text: "12 min AMRAP"))
        let next = WorkoutStage(id: "wod", title: "WOD", partRole: .wod, text: "For Time 跳箱",
            timer: .forTime(capMinutes: 10), stageKind: .wod)
        let second = try await gateway.publish(boxID: box.id, publication: BoxWorkoutPublication(day: future,
            trackName: track, content: .fromStages([next, cooldown])))
        let firstSchedule = try await gateway.daily(boxID: box.id, day: day).value
        let secondSchedule = try await gateway.daily(boxID: box.id, day: future).value
        #expect(firstSchedule.tracks.first?.latest?.id == first.id)
        #expect(secondSchedule.tracks.first?.latest?.id == second.id)
        #expect(secondSchedule.tracks.first?.latest?.stages == [next, cooldown])
        #expect(second.versionNumber == 1)
        let claimed = try await gateway.claim(BoxShareCode(second.shareCode))
        #expect(claimed.workoutDate == future.isoDateString)
        #expect(claimed.trainingContent.effectiveStages == [next, cooldown])
    }

    @Test func seededExampleIncludesThreeTracksAndOneRevision() async throws {
        let gateway = LocalSeededBoxChannelGateway()
        let box = try #require(try await gateway.search("CrossFit Slash").value.first)
        let result = try await gateway.daily(boxID: box.id, day: day).value
        #expect(result.tracks.compactMap(\.latest).count == 3)
        #expect(result.tracks[0].latest?.versionNumber == 2)
        #expect(result.tracks[0].latest?.revisionNote?.contains("30kg") == true)
        #expect(result.tracks[0].history.first?.versionNumber == 1)
        #expect(try await gateway.daily(boxID: box.id, day: day).value == result)
    }

    @Test func httpUsesRESTContractForCreationTracksRevisionsAndClaims() async throws {
        let track = BoxChannel.defaultTracks[0]
        let firstInput = try publication(track: track, text: "12min AMRAP · 25kg")
        let secondInput = try publication(track: track, text: "12min AMRAP · 30kg", note: "修正重量", base: 1)
        let box = boxJSON()
        let first = try versionJSON(firstInput, code: "ABC123", version: 1)
        let second = try versionJSON(secondInput, code: "DEF456", version: 2)
        let lifting = try versionJSON(publication(track: BoxChannel.defaultTracks[1], text: "抓举 5 × 2"),
                                      code: "GHI789", version: 1)
        let transport = Transport([
            .init(201, box),
            .init(200, ["boxes": [box]]),
            .init(201, first),
            .init(201, second),
            .init(200, scheduleJSON(box: box, latest: second, history: [first], lifting: lifting)),
            .init(200, second),
            .init(200, second.merging(["sync_count": 1]) { _, new in new }),
            .init(200, box),
        ])
        let gateway = try URLSessionBoxChannelGateway(baseURL: server, transport: transport)
        let created = try await gateway.create(NewBoxChannel(name: "Cloud Club", city: "上海"))
        #expect(created.id == boxID)
        #expect(try await gateway.search("上海 Cloud").value.map(\.id) == [boxID])
        try gateway.subscribe(to: created)
        #expect(gateway.currentBox?.id == boxID)
        let a = try await gateway.publish(boxID: boxID, publication: firstInput)
        let b = try await gateway.publish(boxID: boxID, publication: secondInput)
        let schedule = try await gateway.daily(boxID: boxID, day: day).value
        #expect(schedule.tracks.map(\.trackName) == BoxChannel.defaultTracks)
        #expect(schedule.tracks[0].latest == b)
        #expect(schedule.tracks[0].history == [a])
        #expect(schedule.tracks[1].latest?.trainingContent.wod.text == "抓举 5 × 2")
        #expect(schedule.tracks[2].latest == nil)
        let share = try BoxShareCode(b.shareCode)
        #expect(try await gateway.preview(share).syncCount == 0)
        #expect(try await gateway.claim(share).syncCount == 1)
        #expect(try await gateway.box(id: boxID) == created)
        #expect(gateway.shareURL(for: .share(share)).absoluteString == "https://channel.example.test/s/DEF456")
        #expect(gateway.parseLink(gateway.shareURL(for: .share(share))) == .share(share))
        #expect(gateway.parseLink(gateway.shareURL(for: .invitation(boxID))) == .invitation(boxID))
        #expect(gateway.parseLink(URL(string: "https://other.example.test/s/DEF456")!) == nil)

        let requests = transport.requests
        #expect(requests.map { $0.url?.path } == [
            "/api/v1/boxes", "/api/v1/boxes", "/api/v1/boxes/\(boxID)/daily",
            "/api/v1/boxes/\(boxID)/daily", "/api/v1/boxes/\(boxID)/daily",
            "/api/v1/share-codes/DEF456", "/api/v1/share-codes/DEF456/claim", "/api/v1/boxes/\(boxID)",
        ])
        #expect(requests.map(\.httpMethod) == ["POST", "GET", "POST", "POST", "GET", "GET", "POST", "GET"])
        #expect(requests[1].url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems == [.init(name: "q", value: "上海 Cloud")])
        #expect(requests[4].url?.query == "date=2026-11-25")
        #expect(requests.allSatisfy { $0.timeoutInterval <= 4 })
        let body = try dictionary(#require(requests[3].httpBody))
        #expect(body["based_on_version"] as? Int == 1)
        #expect(body["revision_note"] as? String == "修正重量")
        #expect(Set(body.keys) == ["publication_id", "workout_date", "track_name", "content", "stages", "revision_note", "based_on_version"])
    }

    @Test func httpFallbackRestoresCachedReadsAndKeepsWritesExplicit() async throws {
        let storage = temporaryStore()
        defer { try? FileManager.default.removeItem(at: storage.deletingLastPathComponent()) }
        let box = boxJSON()
        let input = try publication(track: BoxChannel.defaultTracks[0], text: "12min AMRAP")
        let version = try versionJSON(input, code: "ABC123", version: 1)
        let online = try URLSessionBoxChannelGateway(baseURL: server, storageURL: storage, transport: Transport([
            .init(200, ["boxes": [box]]), .init(200, scheduleJSON(box: box, latest: version)),
        ]))
        let found = try #require(try await online.search("Cloud").value.first)
        try online.subscribe(to: found)
        _ = try await online.daily(boxID: boxID, day: day)

        let offline = try URLSessionBoxChannelGateway(baseURL: server, storageURL: storage, transport: Transport([]))
        #expect(offline.currentBox?.id == boxID)
        let results = try await offline.search("Cloud")
        #expect(results.isCached)
        #expect(results.value == [found])
        #expect(try await offline.daily(boxID: boxID, day: day).isCached)
        #expect(try await offline.claim(BoxShareCode("ABC123")).syncCount == 0)
        await #expect(throws: BoxChannelError.unavailable) {
            try await offline.claim(BoxShareCode("ZZ9999"))
        }
        await #expect(throws: BoxChannelError.unavailable) {
            try await offline.publish(boxID: boxID, publication: input)
        }
        let local = try await offline.create(NewBoxChannel(name: "临时训练馆", city: "上海"), locally: true)
        let shared = try await offline.publish(boxID: local.id, publication: input)
        #expect(try await offline.claim(BoxShareCode(shared.shareCode)).id == shared.id)
        #expect(offline.parseLink(offline.shareURL(for: .invitation(local.id))) == .invitation(local.id))
    }

    @Test func shareDeepLinkRequiresOneValidCodeAndNoExtraComponents() throws {
        let code = try BoxShareCode("aB1c2D")
        let link = BoxChannelLink.share(code)
        #expect(link.appURL.absoluteString == "slashwod://share?code=AB1C2D")
        #expect(BoxChannelLink(appURL: link.appURL) == link)
        for raw in ["slashwod://share?code=AB123", "slashwod://share?code=AB1234&code=CD1234",
                    "slashwod://share/extra?code=AB1234", "slashwod://share?code=AB1234#x",
                    "https://share?code=AB1234", "slashwod://share?code=AB1234&extra=1"] {
            #expect(BoxChannelLink(appURL: try #require(URL(string: raw))) == nil)
        }
        #expect(throws: BoxChannelError.invalidCode) { try BoxShareCode("ＡＢ１２３４") }
    }

    @Test func importingUsesTodayQueueAndPreservesDraftAndSenderUnits() async throws {
        let storage = temporaryStore()
        defer { try? FileManager.default.removeItem(at: storage.deletingLastPathComponent()) }
        let gateway = LocalSeededBoxChannelGateway()
        let box = try await gateway.create(NewBoxChannel(name: "Rig Box", city: "上海"))
        let first = try await gateway.publish(boxID: box.id, publication: publication(track: box.defaultTracks[0],
            text: "12min AMRAP · 5 Thrusters at 95", unit: .lb))
        let second = try await gateway.publish(boxID: box.id, publication: publication(track: box.defaultTracks[1],
            text: "5 × 2 抓举"))
        let consent = AIConsent(courseParsing: false, abilityRecommendations: false, bodyInformation: false, providerModelTraining: false)
        let grant = AIConsentGrant(service: .deepseek, consent: consent)
        let data = LocalData(trainings: [], deletedTrainings: [], abilities: Fixture.abilities, personalProfile: Fixture.profile,
            preparation: .init(draft: nil, pendingPlan: nil), retiredPlans: [], aiConsent: consent, displayPreferences: .init(weightUnit: .kg))
        let repository = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: .init()), initialData: data)
        let fake = FakeAIGateway(enabled: false, grant: grant)
        let coordinator = CaptureCoordinator(repository: repository,
            files: try LocalDraftFiles(root: storage.deletingLastPathComponent()), gateway: fake.gateway,
            transport: DeterministicSyncTransport(channel: .preparation),
            advice: AdviceCoordinator(gateway: fake.gateway, grant: grant, recommendationRevocation: .discardInFlight,
                                      abilities: data.abilities, profile: data.personalProfile))
        let plan = try coordinator.importBoxWorkout(first, today: day)
        #expect(plan.boxReference == first.reference)
        #expect(plan.content.wod.defaultWeightUnit == .lb)
        #expect(plan.whiteboardImages.isEmpty)
        #expect(try coordinator.importBoxWorkout(first, today: day).id == plan.id)
        let next = try coordinator.importBoxWorkout(second, today: day)
        #expect(coordinator.queuedPlans.map(\.id) == [plan.id])
        #expect(try coordinator.importBoxWorkout(first, today: day).id == plan.id)
        #expect(coordinator.queuedPlans.map(\.id) == [next.id])
        try coordinator.begin(on: day)
        #expect(throws: CaptureError.existingDraft) { try coordinator.importBoxWorkout(second, today: day) }
        #expect(coordinator.pendingPlan?.id == plan.id)
        #expect(coordinator.draft != nil)
        try coordinator.discardDraftIfEmpty()
        try coordinator.begin(on: day, editing: true)
        try coordinator.discardDraftIfEmpty()
        let future = try CalendarDay(year: 2026, month: 11, day: 26)
        let scheduled = try coordinator.importBoxWorkout(second, today: day, on: future, resolution: .replace)
        #expect(coordinator.pendingPlan?.id == plan.id)
        #expect(scheduled.effectiveScheduledDay == future)
        #expect(try coordinator.activateScheduledPlanIfNeeded(today: future)?.id == scheduled.id)
        let appended = try coordinator.importBoxWorkout(second, today: future, resolution: .appendStages)
        #expect(appended.id == scheduled.id)
        #expect(appended.version != scheduled.version)
        #expect(appended.content.effectiveStages.map(\.text) == Array(repeating: second.stages[0].text, count: 2))
    }

    private func publication(track: String, text: String, note: String? = nil, base: Int? = nil,
                             unit: WeightUnit? = nil) throws -> BoxWorkoutPublication {
        let stage = WorkoutStage(id: "wod", title: "WOD", partRole: .wod, text: text, timer: .infer(from: text))
        return try .init(day: day, trackName: track, content: .fromStages([stage], defaultWeightUnit: unit),
                         revisionNote: note, basedOnVersion: base)
    }

    private func boxJSON() -> [String: Any] {
        ["id": boxID, "name": "Cloud Club", "city": "上海", "default_tracks": BoxChannel.defaultTracks,
         "member_count": 0, "created_at": "2026-11-25T12:00:00Z"]
    }

    private func versionJSON(_ input: BoxWorkoutPublication, code: String, version: Int) throws -> [String: Any] {
        var object = try dictionary(JSONEncoder().encode(input))
        object["id"] = object.removeValue(forKey: "publication_id")
        object.removeValue(forKey: "based_on_version")
        object["box_id"] = boxID
        object["box_name"] = "Cloud Club"
        object["version_number"] = version
        object["share_code"] = code
        object["share_path"] = "/s/" + code
        object["sync_count"] = 0
        object["created_at"] = "2026-11-25T12:01:00Z"
        return object
    }

    private func scheduleJSON(box: [String: Any], latest: [String: Any],
                              history: [[String: Any]] = [], lifting: [String: Any]? = nil) -> [String: Any] {
        ["box": box, "workout_date": "2026-11-25", "tracks": [
            ["track_name": BoxChannel.defaultTracks[0], "latest": latest, "history": history],
            ["track_name": BoxChannel.defaultTracks[1], "latest": lifting as Any? ?? NSNull(), "history": []],
            ["track_name": BoxChannel.defaultTracks[2], "latest": NSNull(), "history": []],
        ]]
    }

    private func dictionary(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func temporaryStore() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("box.json")
    }

    private final class Transport: BoxChannelHTTPTransport {
        struct Reply {
            let status: Int
            let body: [String: Any]
            init(_ status: Int, _ body: [String: Any]) { self.status = status; self.body = body }
        }
        var replies: [Reply]
        var requests: [URLRequest] = []
        init(_ replies: [Reply]) { self.replies = replies }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            guard !replies.isEmpty else { throw URLError(.notConnectedToInternet) }
            let reply = replies.removeFirst()
            let response = try #require(HTTPURLResponse(url: request.url!, statusCode: reply.status,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            return (try JSONSerialization.data(withJSONObject: reply.body), response)
        }
    }
}
