import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport
import Testing

@MainActor private final class CaptureRig {
    let store = PFixture.fake()
    let repository: LocalTrainingRepository
    let files: LocalDraftFiles
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let ai: FakeAIGateway
    let transport = DeterministicSyncTransport(channel: .preparation)
    let advice: AdviceCoordinator
    let flow: CaptureCoordinator
    init(old: ConfirmedPlan? = nil, decorateGateway: ((any AIGateway) -> any AIGateway)? = nil) throws {
        repository = try PFixture.repository(store)
        if let old { try repository.savePreparation(TrainingPreparation(draft: nil, pendingPlan: old), retiredPlans: []) }
        files = try LocalDraftFiles(root: root)
        let grant = AIConsentGrant(service: .deepseek, consent: AIConsent(courseParsing: true, abilityRecommendations: true,
            bodyInformation: false, providerModelTraining: false))
        ai = FakeAIGateway(enabled: true, grant: grant)
        advice = AdviceCoordinator(gateway: ai.gateway, grant: grant, recommendationRevocation: .discardInFlight,
            abilities: PFixture.initial.abilities, profile: PFixture.initial.personalProfile)
        flow = CaptureCoordinator(repository: repository, files: files, gateway: decorateGateway?(ai.gateway) ?? ai.gateway,
            transport: transport, advice: advice)
    }
    func begin(editing: Bool = false) throws { try flow.begin(on: PFixture.day, editing: editing) }
    func reopen() throws -> CaptureCoordinator {
        let repo = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        return CaptureCoordinator(repository: repo, files: files, gateway: ai.gateway, transport: transport, advice: advice)
    }
    func parse(_ sources: [WorkoutSource], _ json: String) async throws {
        let index = ai.sentCount
        try flow.parse(sources: sources)
        await until { self.ai.sentCount == index + 1 }
        ai.complete(index, with: .success(Data(json.utf8)))
        await until { self.flow.screen == .review || self.flow.failure != nil }
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}
@MainActor private func until(_ predicate: () -> Bool) async {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(3)
    while !predicate(), clock.now < deadline {
        try? await Task.sleep(for: .milliseconds(1))
    }
    if predicate() { return }
    Issue.record("等待确定性网关事件未完成")
}
private func source(_ id: String, _ text: String, occurrence: String? = nil,
                    unit: CourseUnitStatus = .unspecified) -> WorkoutSource {
    WorkoutSource(id: id, occurrence: occurrence ?? id, text: text, unitStatus: unit)
}

@Suite("T08+T11 录入、草稿与解析核对") @MainActor struct CaptureTests {
    @Test("图片上限：10 张相册＋2 张相机；第 13 张被拒且原 12 张不变；移除后可补选")
    func combinedTwelveImageLimit() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.addImages(Array(repeating: Data("相册虚构图片".utf8), count: 10))
        try r.flow.addImages(Array(repeating: Data("拍照虚构图片".utf8), count: 2))
        let twelve = r.flow.draft!
        #expect(throws: CaptureError.imageLimit) { try r.flow.addImages([Data([13])]) }
        #expect(r.flow.draft == twelve)
        #expect(r.repository.snapshot().contents.preparation.draft == twelve)
        try r.flow.removeImage(twelve.images.references[0])
        try r.flow.addImages([Data([13])])
        #expect(r.flow.draft?.images.references.count == 12)
    }
    @Test("单草稿：再次录入不可覆盖；取消后原草稿图片和修改仍在，重启可继续")
    func cancellationPreservesSingleDraft() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.addImages([Data([1])]); try r.flow.edit(.strengthAndSkill, text: "前蹲 50")
        let draft = r.flow.draft!
        #expect(throws: CaptureError.existingDraft) { try r.begin() }
        r.flow.cancel()
        let reopened = try r.reopen(); try reopened.resume()
        #expect(reopened.draft == draft)
        #expect(try reopened.image(draft.images.references[0]) == Data([1]))
        #expect(reopened.screen == .review)
    }
    @Test("草稿清理：普通离开与取消不清理，明确放弃才清理且保留待练甲")
    func explicitAbandonOnlyCleansCopies() throws {
        let r = try CaptureRig(old: PFixture.plan); defer { r.cleanup() }; try r.begin()
        try r.flow.addImages([Data([1])]); let draft = r.flow.draft!
        r.flow.cancel(); r.flow.showCapture()
        #expect(try r.files.image(id: draft.images.references[0], draft: draft.id) == Data([1]))
        try r.flow.abandon()
        #expect(r.flow.draft == nil)
        #expect(!FileManager.default.fileExists(atPath: r.root.appendingPathComponent(draft.id.rawValue.uuidString).path))
        #expect(r.flow.pendingPlan == PFixture.plan)
    }
    @Test("草稿不越权：录入编辑不会替换待练课表、不会同步或生成训练记录／建议")
    func draftNeverChangesPendingOrCreatesTraining() throws {
        let r = try CaptureRig(old: PFixture.plan); defer { r.cleanup() }; try r.begin()
        try r.flow.edit(.wod, text: "新课表乙")
        #expect(r.flow.pendingPlan == PFixture.plan)
        #expect(r.transport.submitted.isEmpty)
        #expect(r.advice.pendingPlan == nil)
        #expect(r.repository.snapshot().contents.trainings.isEmpty)
    }
    @Test("三分类：只有力量／技巧、WOD、素质；空分类不生成第四部分")
    func exactlyThreeSectionsNoWarmupField() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        #expect(TrainingPart.allCases == [.strengthAndSkill, .wod, .conditioning])
        #expect(r.flow.draft?.content.effectiveStages.isEmpty == true)
        try r.flow.edit(.wod, text: "双摇")
        let plan = try r.flow.confirm()
        #expect(plan.content.strengthAndSkill.text.isEmpty && plan.content.conditioning.text.isEmpty)
        #expect(plan.content.effectiveStages.map(\.partRole) == [.wod])
    }
    @Test("缺单位：确认时冻结默认 kg 并传到正式课表、T06 报文与训练快照")
    func missingUnitSurvivesConfirmationSyncAndSnapshot() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.edit(.strengthAndSkill, text: "前蹲 60")
        let plan = try r.flow.confirm()
        #expect(plan.content.strengthAndSkill == TrainingSection(text: "前蹲 60", unitStatus: .notApplicable, defaultWeightUnit: .kg))
        guard case .plan(let sent) = try #require(r.transport.submitted.first).message.payload else { Issue.record("未发送课表"); return }
        #expect(sent.content == plan.content)
        let snapshot = TrainingStartSnapshot(planID: sent.id, planVersion: sent.version, enteredOn: sent.enteredOn,
            content: sent.content, recommendations: sent.recommendations)
        #expect(snapshot.content.strengthAndSkill.defaultWeightUnit == .kg)
    }
    @Test("确认时读取最新偏好，切换设置不改变课表、快照和建议")
    func defaultUnitFreezesAtConfirmation() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.edit(.strengthAndSkill, text: "前蹲 60 kg；推举 40；硬拉 90 lb")
        try r.repository.saveDisplayPreferences(DisplayPreferences(weightUnit: .lb))
        let plan = try r.flow.confirm()
        #expect(plan.content.strengthAndSkill.defaultWeightUnit == .lb)
        #expect(plan.content.strengthAndSkill.text == "前蹲 60 kg；推举 40；硬拉 90 lb")
        let snapshot = TrainingStartSnapshot(planID: plan.id, planVersion: plan.version, enteredOn: plan.enteredOn,
            content: plan.content, recommendations: plan.recommendations)
        let requests = r.ai.sentCount
        try r.repository.saveDisplayPreferences(DisplayPreferences(weightUnit: .kg))
        #expect(r.flow.pendingPlan?.content == plan.content)
        #expect(snapshot.content == plan.content)
        #expect(r.ai.sentCount == requests)
        #expect(try r.reopen().pendingPlan?.content == plan.content)
        let backup = try BackupService.decode(BackupService.export(r.repository.snapshot().contents))
        #expect(backup.contents.pendingPlan?.content == plan.content)
    }
    @Test("冲突候选默认 50 kg，可直接确认")
    func defaultCandidateCanBeConfirmed() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try await parseConflictingSquats(r)
        #expect(r.flow.review?.candidates.first?.selectedSourceIDs == ["a"])
        #expect(r.flow.draft?.content.strengthAndSkill.text == "前蹲 50 kg")
        #expect(r.flow.canConfirm)
        #expect(try r.flow.confirm().content.strengthAndSkill.text == "前蹲 50 kg")
    }
    @Test("冲突候选跨重启保留，可切换单项、全部，再切回单项；手改后隐藏")
    func restoredCandidatesCanSwitchUntilManualEdit() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try await parseConflictingSquats(r)
        let reopened = try r.reopen(); try reopened.resume()
        let group = try #require(reopened.review?.candidates.first)
        #expect(!group.resolved && group.selectedSourceIDs == ["a"] && group.appliedText == "前蹲 50 kg")
        try reopened.resolve(group.id, sourceIDs: ["b"])
        #expect(reopened.draft?.content.strengthAndSkill.text == "前蹲 60 kg")
        try reopened.resolve(group.id, sourceIDs: ["a", "b"])
        #expect(reopened.draft?.content.strengthAndSkill.text == "前蹲 50 kg\n前蹲 60 kg")
        try reopened.resolve(group.id, sourceIDs: ["a"])
        #expect(reopened.draft?.content.strengthAndSkill.text == "前蹲 50 kg")
        try reopened.edit(.strengthAndSkill, text: "前蹲 55 kg")
        #expect(reopened.review?.candidates.first?.dismissedByManualEdit == true)
        #expect(throws: CaptureError.unresolvedCandidates) { try reopened.resolve(group.id, sourceIDs: ["b"]) }
        #expect(reopened.draft?.content.strengthAndSkill.text == "前蹲 55 kg")
    }
    private func parseConflictingSquats(_ r: CaptureRig) async throws {
        try await r.parse([source("a", "前蹲 50 kg", occurrence: "same", unit: .explicitInText),
                           source("b", "前蹲 60 kg", occurrence: "same", unit: .explicitInText)],
            #"{"version":1,"groups":[{"part":"strengthAndSkill","sourceIDs":["a","b"],"decision":"candidates"}]}"#)
    }

    @Test("候选优先含明确单位，再选去掉首尾空白后最长的首项")
    func preferredCandidateUsesCertainUnitThenLength() {
        #expect(CaptureCandidate.defaultSelectedSourceIDs(from: []).isEmpty)
        let uncertain = source("a", "    前蹲 5组 60    ")
        let first = source("b", "前蹲 50 kg")
        let tied = source("c", "前蹲 60 kg")
        let longest = source("d", "前蹲 60 kg 5组")
        #expect(CaptureCandidate.defaultSelectedSourceIDs(from: [uncertain, first, tied]) == ["b"])
        #expect(CaptureCandidate.defaultSelectedSourceIDs(from: [uncertain, first, tied, longest]) == ["b"])
        #expect(CaptureCandidate.defaultSelectedSourceIDs(from: [first, tied, longest]) == ["d"])
        #expect(CaptureCandidate.defaultSelectedSourceIDs(from: [source("x", "   划船   "), source("y", "划船 500 m")]) == ["y"])
    }

    @Test("旧核对 JSON 缺省新字段仍可恢复并保留已选正文")
    func legacyReviewMetadataDecodes() throws {
        let files = Data(#"{"candidates":[{"id":"00000000-0000-0000-0000-000000000001","part":"wod","sources":[],"resolved":true}],"subjects":[],"editing":false,"reviewed":true}"#.utf8)
        let legacy = try JSONDecoder().decode(CaptureReviewState.self, from: files)
        #expect(!legacy.supplementing && legacy.supplementalParsedText.isEmpty && legacy.recognizedSources == nil)
        #expect(legacy.candidates.first?.selectedSourceIDs.isEmpty == true)
        #expect(legacy.candidates.first?.appliedText.isEmpty == true)
        #expect(legacy.candidates.first?.dismissedByManualEdit == true)
    }
    @Test("明确重复同一位置只保留一次；不同阶段的正常重复保留，多图组成一份课表")
    func provenDuplicatesAndNormalRepeats() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try await r.parse([source("a", "前蹲 60 kg", occurrence: "same", unit: .explicitInText),
                           source("b", "前蹲 60 kg", occurrence: "same", unit: .explicitInText),
                           source("c", "前蹲 60 kg", unit: .explicitInText), source("d", "划船 500 m", unit: .notApplicable)],
            #"{"version":1,"groups":[{"part":"strengthAndSkill","sourceIDs":["a","b"],"decision":"duplicate"},{"part":"wod","sourceIDs":["c"],"decision":"keep"},{"part":"conditioning","sourceIDs":["d"],"decision":"keep"}]}"#)
        let plan = try r.flow.confirm()
        #expect(plan.content.strengthAndSkill.text == "前蹲 60 kg")
        #expect(plan.content.wod.text == "前蹲 60 kg")
        #expect(plan.content.conditioning.text == "划船 500 m")
        #expect(r.repository.snapshot().contents.trainings.isEmpty)
    }
    @Test("无法确定重复可显式全部保留，不能自动删正常组")
    func uncertainDuplicatesCanKeepBoth() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try await r.parse([source("a", "前蹲 5 次"), source("b", "前蹲 5 次")],
            #"{"version":1,"groups":[{"part":"wod","sourceIDs":["a","b"],"decision":"candidates"}]}"#)
        let group = try #require(r.flow.review?.candidates.first)
        try r.flow.resolve(group.id, sourceIDs: ["a", "b"])
        #expect(r.flow.draft?.content.wod.text == "前蹲 5 次\n前蹲 5 次")
    }
    @Test("手动录入：解析失败后无需解析成功即可三框编辑、确认及同步")
    func manualEntryAfterParseFailure() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.parse(sources: [source("a", "无法识别")])
        await until { r.ai.sentCount == 1 }; r.ai.complete(0, with: .failure(.offline))
        await until { r.flow.failure != nil }
        r.flow.useManualEntry(); try r.flow.edit(.wod, text: "手动填写 10 次波比")
        #expect(try r.flow.confirm().content.wod.text == "手动填写 10 次波比")
        #expect(r.transport.submitted.count == 1)
    }
    @Test("宽松解析先入草稿：双语合并与省略杂字可编辑，确认前不替换或同步，空内容不能确认")
    func relaxedBilingualDraftStillRequiresExplicitValidConfirmation() async throws {
        let r = try CaptureRig(old: PFixture.plan); defer { r.cleanup() }; try r.begin()
        try await r.parse([source("chrome", "09:41 5G"), source("en", "Front squat 4 x 4 at 50kg"),
                           source("zh", "前蹲 4组×4次 50kg"), source("rest", "Rest 90 seconds")],
            #"{"version":1,"groups":[{"part":"strengthAndSkill","sourceIDs":["zh","rest"],"decision":"keep"}]}"#)
        #expect(r.flow.screen == .review && r.flow.failure == nil)
        #expect(r.flow.draft?.content.strengthAndSkill.text == "前蹲 4组×4次 50kg\nRest 90 seconds")
        #expect(r.flow.pendingPlan == PFixture.plan && r.transport.submitted.isEmpty)
        let reopened = try r.reopen(); try reopened.resume()
        #expect(reopened.draft?.content == r.flow.draft?.content)
        try r.flow.edit(.strengthAndSkill, text: " ")
        #expect(!r.flow.canConfirm)
        #expect(throws: CaptureError.emptyContent) { try r.flow.confirm() }
        try r.flow.edit(.strengthAndSkill, text: "前蹲 4组×4次 45kg\n组间休息90秒")
        let plan = try r.flow.confirm()
        #expect(plan.content.strengthAndSkill.text == "前蹲 4组×4次 45kg\n组间休息90秒")
        #expect(r.transport.submitted.count == 1)
    }

    @Test("确认才同步：解析为 80 后修改为 50，只有确认的 50 发给 Watch")
    func onlyCorrectedConfirmationSynchronizes() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try await r.parse([source("a", "前蹲 80")],
            #"{"version":1,"groups":[{"part":"strengthAndSkill","sourceIDs":["a"],"decision":"keep"}]}"#)
        #expect(r.transport.submitted.isEmpty && r.advice.pendingPlan == nil)
        try r.flow.edit(.strengthAndSkill, text: "前蹲 50")
        #expect(r.transport.submitted.isEmpty)
        _ = try r.flow.confirm()
        guard case .plan(let sent) = r.transport.submitted[0].message.payload else { Issue.record("没有课表"); return }
        #expect(sent.content.strengthAndSkill.text == "前蹲 50")
        #expect(r.advice.pendingPlan?.content == sent.content)
    }
    @Test("重新录入：核对或解析失败保留甲；确认整份替换乙，不混入甲，旧版退休")
    func replacementIsWholeAndOnlyAtConfirmation() throws {
        let r = try CaptureRig(old: PFixture.plan); defer { r.cleanup() }; try r.begin()
        try r.flow.edit(.wod, text: "课表乙"); r.flow.reportRecognitionFailure(); r.flow.cancel()
        #expect(r.flow.pendingPlan == PFixture.plan)
        let plan = try r.flow.confirm()
        #expect(plan.content.strengthAndSkill.text.isEmpty)
        #expect(plan.content.wod.text == "课表乙")
        #expect(plan.id != PFixture.plan.id)
        #expect(r.repository.snapshot().contents.retiredPlans.contains { $0.id == PFixture.plan.id })
    }
    @Test("原图不留存：确认成功清理全部副本（含移除图），原文件不受影响，无图片进入正式编码")
    func confirmationCleansCopiesNeverSource() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        let sourceURL = r.root.appendingPathComponent("source-photo")
        try Data([7]).write(to: sourceURL)
        try r.flow.addImages([Data(contentsOf: sourceURL), Data([8])]); let draft = r.flow.draft!
        try r.flow.removeImage(draft.images.references[0])
        #expect(try r.files.image(id: draft.images.references[0], draft: draft.id) == Data([7]))
        try r.flow.edit(.wod, text: "跳绳")
        let plan = try r.flow.confirm()
        #expect(try Data(contentsOf: sourceURL) == Data([7]))
        #expect(!FileManager.default.fileExists(atPath: r.root.appendingPathComponent(draft.id.rawValue.uuidString).path))
        let json = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        #expect(!json.contains(draft.images.references[1].rawValue.uuidString) && !json.contains("images"))
    }
    @Test("保存失败：确认／放弃事务失败均保留草稿与图片，不覆盖旧课表、不发同步")
    func failedTransactionsRetainDraftAndImages() throws {
        let r = try CaptureRig(old: PFixture.plan); defer { r.cleanup() }; try r.begin()
        try r.flow.addImages([Data([1])]); try r.flow.edit(.wod, text: "乙")
        let draft = r.flow.draft!
        r.store.writes = [.fail]
        #expect(throws: PersistenceError.storageUnavailable) { try r.flow.confirm() }
        r.store.writes = [.fail]
        #expect(throws: PersistenceError.storageUnavailable) { try r.flow.abandon() }
        #expect(r.flow.draft == draft && r.flow.pendingPlan == PFixture.plan)
        #expect(try r.flow.image(draft.images.references[0]) == Data([1]))
        #expect(r.transport.submitted.isEmpty && r.advice.pendingPlan == nil)
    }
    @Test("取消在途解析后返回不覆盖原草稿；改为手动填写也隔离晚到结果")
    func lateParsingCannotOverwriteManualText() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.parse(sources: [source("a", "前蹲 80")])
        await until { r.ai.sentCount == 1 }
        r.flow.cancel(); r.flow.useManualEntry(); try r.flow.edit(.strengthAndSkill, text: "前蹲 50")
        r.ai.complete(0, with: .success(Data(#"{"version":1,"groups":[{"part":"strengthAndSkill","sourceIDs":["a"],"decision":"keep"}]}"#.utf8)))
        await until { r.ai.settledCount == 1 }
        #expect(r.flow.draft?.content.strengthAndSkill.text == "前蹲 50")
        #expect(r.transport.submitted.isEmpty)
    }
    @Test("待练直接编辑：取消保留旧版；再次确认保留身份生成新版本并重新同步，不沿用旧已同步")
    func editingCreatesNewUnsyncedVersion() throws {
        let r = try CaptureRig(old: PFixture.plan); defer { r.cleanup() }; try r.begin(editing: true)
        try r.flow.edit(.strengthAndSkill, text: "前蹲 4 组"); r.flow.cancel()
        #expect(r.flow.pendingPlan == PFixture.plan)
        let value = try r.flow.confirm()
        #expect(value.id == PFixture.plan.id && value.version != PFixture.plan.version)
        #expect(value.watchSync != .acknowledged(version: value.version))
        #expect(value.content.wod.text == PFixture.plan.content.wod.text)
        #expect(value.content.wod.defaultWeightUnit == .kg)
    }
    @Test("跨日恢复保留录入日与草稿文字，录入不产生当日训练")
    func crossDayRecoveryDoesNotExpireDraft() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.edit(.wod, text: "昨天未练的课表")
        let reopened = try r.reopen()
        #expect(reopened.draft?.enteredOn == PFixture.day)
        #expect(reopened.draft?.content.wod.text == "昨天未练的课表")
        #expect(r.repository.snapshot().contents.trainings.isEmpty)
    }
    @Test("并发本机状态改变：原课表已使用／替换时禁止草稿覆盖，保留草稿供核对")
    func changedPendingPlanBlocksStaleConfirmation() throws {
        let r = try CaptureRig(old: PFixture.plan); defer { r.cleanup() }; try r.begin(editing: true)
        try r.repository.savePreparation(TrainingPreparation(draft: r.flow.draft, pendingPlan: nil),
            retiredPlans: [RetiredPlan(id: PFixture.plan.id, version: PFixture.plan.version, reason: .used)])
        #expect(throws: CaptureError.pendingPlanChanged) { try r.flow.confirm() }
        #expect(r.flow.draft != nil && r.transport.submitted.isEmpty)
    }
    @Test("恢复资料缺失不忽略候选，保持草稿并阻止确认")
    func missingReviewMetadataFailsClosed() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin(); try r.flow.edit(.wod, text: "乙")
        try r.files.removeDraft(r.flow.draft!.id)
        let reopened = try r.reopen()
        #expect(reopened.draft != nil && reopened.failure != nil && !reopened.canConfirm)
        #expect(throws: CaptureError.noDraft) { try reopened.confirm() }
    }
    @Test("编辑落盘失败不冒报已保存，阻止确认，可重试保留原输入")
    func unsavedEditingBlocksConfirmation() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        r.store.writes = [.fail]
        #expect(throws: PersistenceError.storageUnavailable) { try r.flow.edit(.wod, text: "不能丢失的输入") }
        #expect(r.flow.unsavedEdits[.wod] == "不能丢失的输入" && !r.flow.canConfirm)
        try r.flow.edit(.wod, text: r.flow.unsavedEdits[.wod]!)
        #expect(r.flow.unsavedEdits.isEmpty && r.flow.canConfirm)
    }
    @Test("同步回执：只有 T06 匹配回执才保存已同步，断连失败不回滚确认或恢复图片")
    func syncReceiptPersistsOnlyVerifiedStatus() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.edit(.wod, text: "跳绳")
        let plan = try r.flow.confirm()
        let sent = try #require(r.transport.submitted.first)
        #expect(plan.watchSync == .awaitingAcknowledgement(sent.message.id))
        let reply = SyncPacket(channel: .preparation, sequence: sent.sequence,
            message: try DeviceMessage(id: MessageID(UUID()), sessionID: sent.message.sessionID,
                planVersion: sent.message.planVersion, payload: .receipt(replyTo: sent.message.id, result: .applied)))
        r.transport.injectReply(reply)
        r.flow.refreshConfirmedEffects()
        #expect(r.flow.confirmedPlan?.watchSync == .acknowledged(version: plan.version))
        #expect(r.repository.snapshot().contents.preparation.pendingPlan?.watchSync == .acknowledged(version: plan.version))
        r.transport.disconnect()
        try r.flow.retrySync()
        guard case .failed = r.flow.confirmedPlan?.watchSync else { Issue.record("未如实标失败"); return }
        #expect(r.flow.draft == nil && r.flow.pendingPlan?.content == plan.content)
    }
    @Test("再次确认不重复同步或创建记录；全空文本不允许生成正式课表")
    func emptyAndDuplicateConfirmationDoNotSend() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        #expect(throws: CaptureError.emptyContent) { try r.flow.confirm() }
        try r.flow.edit(.wod, text: "跳绳")
        _ = try r.flow.confirm()
        #expect(throws: CaptureError.noDraft) { try r.flow.confirm() }
        #expect(r.transport.submitted.count == 1 && r.repository.snapshot().contents.trainings.isEmpty)
    }
    @Test("清理失败明确提示，重启仅清理已确认／放弃的遗留目录，不清理活跃草稿")
    func cleanupFailureCanRetryWithoutLosingLiveDraft() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.addImages([Data([1])]); try r.flow.edit(.wod, text: "跳绳")
        let retiredID = r.flow.draft!.id
        let failing = FailingCaptureFiles(base: r.files)
        let flow = CaptureCoordinator(repository: r.repository, files: failing, gateway: r.ai.gateway,
            transport: r.transport, advice: r.advice)
        _ = try flow.confirm()
        #expect(flow.cleanupWarning != nil && flow.draft == nil)
        #expect(FileManager.default.fileExists(atPath: r.root.appendingPathComponent(retiredID.rawValue.uuidString).path))
        try flow.begin(on: PFixture.day); try flow.addImages([Data([2])])
        let live = flow.draft!
        flow.retryCleanup()
        #expect(flow.cleanupWarning == nil)
        #expect(!FileManager.default.fileExists(atPath: r.root.appendingPathComponent(retiredID.rawValue.uuidString).path))
        #expect(try flow.image(live.images.references[0]) == Data([2]))
    }
    @Test("用户核对的动作关联才传 T12；文本改变后旧关联失效")
    func userMovementAssociationDoesNotGuess() throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.edit(.strengthAndSkill, text: "前蹲 60 kg")
        #expect(r.flow.review?.subjects.isEmpty == true)
        let movement = try #require(MovementCatalog().search("前蹲").first)
        try r.flow.linkMovement(movement.id, part: .strengthAndSkill, original: "前蹲 60 kg")
        #expect(r.flow.review?.subjects.first?.movement == movement.id)
        try r.flow.edit(.strengthAndSkill, text: "后蹲 50")
        #expect(r.flow.review?.subjects.isEmpty == true)
        #expect(r.flow.draft?.content.strengthAndSkill.unitStatus == .notApplicable)
    }

}


@MainActor private final class FailingCaptureFiles: DraftFiles {
    let base: LocalDraftFiles
    init(base: LocalDraftFiles) { self.base = base }
    func putImage(_ data: Data, id: ImageID, draft: PlanID) throws { try base.putImage(data, id: id, draft: draft) }
    func image(id: ImageID, draft: PlanID) throws -> Data { try base.image(id: id, draft: draft) }
    func saveReview(_ review: CaptureReviewState, draft: TrainingDraft) throws { try base.saveReview(review, draft: draft) }
    func loadReview(draft: TrainingDraft) throws -> CaptureReviewState { try base.loadReview(draft: draft) }
    func removeDraft(_ id: PlanID) throws { throw PersistenceError.storageUnavailable }
    func cleanCompletedDrafts(keeping id: PlanID?) throws { try base.cleanCompletedDrafts(keeping: id) }
}


extension CaptureTests {
    @Test("T-1 待练 WOD 补拍今日本次力量和素质，确认后同 ID 新版本并刷新建议")
    func supplementFillsEmptyPartsAndUpdatesSamePlanOnlyAtConfirmation() async throws {
        let original = try supplementBasePlan()
        let r = try CaptureRig(old: original)
        defer { r.cleanup() }
        let today = try CalendarDay(year: 2026, month: 9, day: 21)
        r.advice.restore(original, subjects: original.subjects)
        try r.flow.begin(on: today, supplementing: true)
        #expect(r.flow.screen == .capture && r.flow.draft?.images.references.isEmpty == true)
        #expect(r.flow.draft?.content == original.content)
        try await parseSupplement(r)
        #expect(r.flow.draft?.content.strengthAndSkill.text == "后蹲 5×5 60 kg")
        #expect(r.flow.draft?.content.conditioning.text == "划船机 500 m")
        #expect(r.flow.draft?.content.wod == original.content.wod)
        #expect(r.flow.review?.subjects.filter { $0.part == .wod } == original.subjects)
        #expect(r.flow.review?.subjects.contains { $0.part == .strengthAndSkill && $0.original == "后蹲 5×5 60 kg" } == true)
        #expect(r.flow.review?.subjects.contains { $0.part == .conditioning && $0.original == "划船机 500 m" } == true)
        #expect(r.flow.review?.candidates.contains { $0.part == .wod } == false)
        #expect(r.flow.review?.movementSuggestions?.contains { $0.part == .wod } == false)
        #expect(r.flow.review?.supplementalParsedText == [.wod: "波比跳 10 次\n前蹲 20 kg"])
        #expect(r.flow.pendingPlan == original && r.flow.pendingPlan?.watchSync == .acknowledged(version: original.version))
        #expect(r.advice.pendingPlan == original && r.ai.sentCount == 1 && r.transport.submitted.isEmpty)
        #expect(try r.reopen().review == r.flow.review)
        let confirmed = try r.flow.confirm()
        #expect(confirmed.id == original.id && confirmed.version != original.version && confirmed.enteredOn == today)
        #expect(confirmed.content.wod == original.content.wod)
        #expect(!r.repository.snapshot().contents.retiredPlans.contains { $0.id == original.id && $0.reason == .replaced })
        guard case .plan(let sent) = try #require(r.transport.submitted.first).message.payload else {
            Issue.record("未同步更新后的课表")
            return
        }
        #expect(sent.id == confirmed.id && sent.version == confirmed.version)
        await until { r.ai.sentCount == 2 }
        guard case .advice(let request) = try #require(r.ai.requests.last) else {
            Issue.record("未为更新后的课表生成建议")
            return
        }
        #expect(request.content == confirmed.content)
        r.ai.complete(1, with: .failure(.offline))
        await until { r.ai.settledCount == 2 }
    }

    @Test("补拍的非空分类可追加并保留关联，或替换并清除原关联", arguments: [false, true])
    func appliesSupplementalTextExplicitly(replacing: Bool) async throws {
        let original = try supplementBasePlan()
        let r = try CaptureRig(old: original)
        defer { r.cleanup() }
        try r.flow.begin(on: PFixture.day, supplementing: true)
        try await parseSupplement(r)
        let extra = try #require(r.flow.review?.supplementalParsedText[.wod])
        try r.flow.applySupplementalParsedText(.wod, replacing: replacing)
        let expected = replacing ? extra : original.content.wod.text + "\n" + extra
        #expect(r.flow.draft?.content.wod.text == expected)
        #expect(r.flow.review?.subjects.filter { $0.part == .wod } == (replacing ? [] : original.subjects))
        #expect(r.flow.review?.supplementalParsedText[.wod] == nil)
        #expect(r.flow.pendingPlan == original)
        #expect(try r.reopen().draft?.content.wod.text == expected)
    }

    @Test("无待练时补拍降级为普通录入，编辑与补拍不可同时开启")
    func supplementModeRequiresPendingPlan() throws {
        let r = try CaptureRig()
        defer { r.cleanup() }
        #expect(throws: CaptureError.invalidMode) {
            try r.flow.begin(on: PFixture.day, editing: true, supplementing: true)
        }
        try r.flow.begin(on: PFixture.day, supplementing: true)
        #expect(r.flow.review?.supplementing == false && r.flow.screen == .capture)
    }

    private func supplementBasePlan() throws -> ConfirmedPlan {
        let empty = TrainingSection(text: "", unitStatus: .notApplicable)
        let wod = TrainingSection(text: "前蹲 40", unitStatus: .notApplicable, defaultWeightUnit: .lb)
        return try ConfirmedPlan(id: PFixture.planID, version: PFixture.version, enteredOn: PFixture.day,
            content: TrainingContent(strengthAndSkill: empty, wod: wod, conditioning: empty),
            watchSync: .acknowledged(version: PFixture.version), recommendations: PFixture.recommendation,
            subjects: [AdviceSubject(id: "wod", part: .wod,
                movement: MovementID(rawValue: "795f6b61-c8a0-5e83-9720-96b3788cc52c"), original: wod.text)])
    }

    private func parseSupplement(_ r: CaptureRig) async throws {
        try await r.parse([source("strength", "后蹲 5×5 60 kg"),
                           source("wodA", "前蹲 20 kg", occurrence: "wod"),
                           source("wodB", "前蹲 30 kg", occurrence: "wod"),
                           source("burpee", "波比跳 10 次"),
                           source("conditioning", "划船机 500 m")],
            """
            {"version":1,"groups":[
                {"part":"strengthAndSkill","sourceIDs":["strength"],"decision":"keep"},
                {"part":"wod","sourceIDs":["wodA","wodB"],"decision":"candidates"},
                {"part":"wod","sourceIDs":["burpee"],"decision":"keep"},
                {"part":"conditioning","sourceIDs":["conditioning"],"decision":"keep"}],
             "movements":[
                {"sourceID":"strength","movementIDs":["f5f45527-497d-5561-a0d6-a9566f91728b"]},
                {"sourceID":"burpee","movementIDs":["7384f518-180c-5682-9324-13432348d37d","795f6b61-c8a0-5e83-9720-96b3788cc52c"]},
                {"sourceID":"conditioning","movementIDs":["72c81ff5-982e-5395-a87d-a477f4c17071"]}]}
            """)
    }

    @Test("AI 关联草稿可恢复、整份确认后持久化；单位核对保留、改文清除")
    func autoMovementLinksSurviveConfirmationAndRestore() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try await r.parse([source("a", "前蹲 4×4 50kg")],
            #"{"version":1,"groups":[{"part":"strengthAndSkill","sourceIDs":["a"],"decision":"keep"}],"movements":[{"sourceID":"a","movementIDs":["795f6b61-c8a0-5e83-9720-96b3788cc52c"]}]}"#)
        #expect(r.flow.review?.subjects.count == 1)
        #expect(r.flow.pendingPlan == nil)
        let reopened = try r.reopen()
        #expect(reopened.review?.subjects.count == 1)
        try r.flow.edit(.strengthAndSkill, text: "前蹲 4×4 50kg")
        #expect(r.flow.review?.subjects.count == 1)
        let confirmed = try r.flow.confirm()
        #expect(confirmed.subjects.count == 1)
        let restored = try JSONDecoder().decode(ConfirmedPlan.self, from: JSONEncoder().encode(confirmed))
        #expect(restored.subjects == confirmed.subjects)
        let grant = AIConsentGrant(service: .deepseek, consent: AIConsent(courseParsing: true, abilityRecommendations: true, bodyInformation: false, providerModelTraining: false))
        let freshAdvice = AdviceCoordinator(gateway: r.ai.gateway, grant: grant, recommendationRevocation: .discardInFlight,
            abilities: PFixture.initial.abilities, profile: PFixture.initial.personalProfile)
        let freshFlow = CaptureCoordinator(repository: r.repository, files: r.files, gateway: r.ai.gateway,
            transport: r.transport, advice: freshAdvice)
        try freshFlow.restorePendingConnection()
        #expect(!freshAdvice.needsSubjectReview)
        #expect(freshFlow.pendingPlan?.subjects == confirmed.subjects)
        try r.begin(editing: true)
        #expect(r.flow.review?.subjects == confirmed.subjects)
        try r.flow.edit(.strengthAndSkill, text: "后蹲 5×5 40kg")
        #expect(r.flow.review?.subjects.isEmpty == true)
        // 旧备份没有新字段，仍可恢复。
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(restored)) as? [String: Any])
        old.removeValue(forKey: "subjects")
        let legacy = try JSONDecoder().decode(ConfirmedPlan.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(legacy.subjects.isEmpty)
    }
    @Test("已有课表单独关联不改变原文分类；手动编辑使晚到结果失效")
    func associateExistingTextAndIgnoreLateResult() async throws {
        let r = try CaptureRig(); defer { r.cleanup() }; try r.begin()
        try r.flow.edit(.strengthAndSkill, text: "Front Squat 50kg")
        let original = try #require(r.flow.draft?.content)
        try r.flow.associateMovements()
        #expect(!r.flow.canConfirm)
        await until { r.ai.sentCount == 1 }
        guard case .parse(let request) = try #require(r.ai.requests.first) else { Issue.record("expected parse"); return }
        let response: [String: Any] = ["version": 1, "groups": [["part":"wod", "sourceIDs":[request.sources[0].id], "decision":"keep"]],
            "movements": [["sourceID": request.sources[0].id, "movementIDs":["795f6b61-c8a0-5e83-9720-96b3788cc52c"]]]]
        r.ai.complete(0, with: .success(try JSONSerialization.data(withJSONObject: response)))
        await until { !r.flow.isAssociatingMovements }
        #expect(r.flow.draft?.content == original)
        #expect(r.flow.review?.subjects.first?.part == .strengthAndSkill)
        try r.flow.associateMovements()
        await until { r.ai.sentCount == 2 }
        try r.flow.edit(.strengthAndSkill, text: "后蹲 40kg")
        r.ai.complete(1, with: .success(try JSONSerialization.data(withJSONObject: response)))
        await Task.yield()
        #expect(r.flow.review?.subjects.isEmpty == true)
        #expect(r.flow.draft?.content.strengthAndSkill.text == "后蹲 40kg")
    }
}

@Suite("072 录入解析生命周期") @MainActor
struct CaptureBackgroundParseTests {
    private static let sources = [source("a", "划船机 500 m")]
    private static let response = Data(#"{"version":1,"groups":[{"part":"conditioning","sourceIDs":["a"],"decision":"keep"}]}"#.utf8)

    @Test("收起后模拟 30 秒到期仅释放后台断言，55 秒有效回包仍落盘")
    func expirationAllowsBackgroundResponseToPersist() async throws {
        var gateway: CaptureCancellationSpy?
        let r = try CaptureRig { base in
            let spy = CaptureCancellationSpy(base)
            gateway = spy
            return spy
        }
        defer { r.cleanup() }
        try r.begin()
        try r.flow.addImages([Data([1])])
        let ocr = GatedCaptureOCR()
        let background = CaptureBackgroundExecutionStub()
        let controller = CaptureParseController(coordinator: r.flow, ocr: ocr, backgroundExecution: background)
        controller.startParsing()
        let version = r.flow.draft?.version
        await ocr.finishWhenStarted(Self.sources)
        await until { r.ai.sentCount == 1 }
        #expect(controller.isParsing && r.flow.screen == .parsing)
        #expect(try r.reopen().review?.recognizedSources == Self.sources)
        #expect(r.flow.draft?.version == version)
        // 关闭面板没有生命周期回调。只有系统断言到期，服务仍在等待结果。
        background.expire()
        #expect(background.tasks.first?.endCount == 1)
        #expect(controller.isParsing && gateway?.cancelled.isEmpty == true)
        let started = try #require(controller.progress.aiStartedAt)
        #expect(controller.progress.detail(.organizing, at: started.addingTimeInterval(55)) == "已用时 0:55")
        r.ai.complete(0, with: .success(Self.response))
        await until { !controller.isParsing }
        #expect(controller.progress.isComplete && !controller.showingProgress)
        #expect(r.flow.screen == .review && background.tasks.first?.endCount == 1)
        let restored = try r.reopen()
        try restored.resume()
        #expect(restored.screen == .review && restored.draft?.content.conditioning.text == "划船机 500 m")
    }

    @Test("主动取消在途 OCR／AI 并释放断言，晚到结果不能改写草稿")
    func explicitCancellationStopsWorkAndIsolatesLateResponses() async throws {
        var gateway: CaptureCancellationSpy?
        let r = try CaptureRig { base in
            let spy = CaptureCancellationSpy(base)
            gateway = spy
            return spy
        }
        defer { r.cleanup() }
        try r.begin()
        try r.flow.addImages([Data([1])])
        let ocr = GatedCaptureOCR()
        let background = CaptureBackgroundExecutionStub()
        let controller = CaptureParseController(coordinator: r.flow, ocr: ocr, backgroundExecution: background)
        controller.startParsing()
        await ocr.waitUntilStarted()
        controller.cancel()
        #expect(background.tasks.first?.endCount == 1 && !controller.isParsing)
        await ocr.finishWhenStarted(Self.sources)
        await ocr.waitForCancellation()
        #expect(r.flow.review?.recognizedSources == nil && r.ai.sentCount == 0)
        controller.startParsing()
        await ocr.finishWhenStarted(Self.sources)
        await until { r.ai.sentCount == 1 }
        controller.cancel()
        #expect(background.tasks.last?.endCount == 1 && !controller.showingProgress)
        #expect(gateway?.cancelled.count == 1)
        let draft = r.flow.draft
        r.ai.complete(0, with: .success(Self.response))
        await until { r.ai.settledCount == 1 }
        #expect(r.flow.draft == draft && r.flow.screen == .capture)
        #expect(try r.reopen().draft == draft)
    }

    @Test("AI 失败后重开重试复用来源；增删图片使识别缓存失效")
    func retryReusesPersistedRecognitionUntilImagesChange() async throws {
        let r = try CaptureRig()
        defer { r.cleanup() }
        try r.begin()
        try r.flow.addImages([Data([1])])
        let ocr = GatedCaptureOCR()
        let controller = CaptureParseController(coordinator: r.flow, ocr: ocr)
        controller.startParsing()
        await ocr.finishWhenStarted(Self.sources)
        await until { r.ai.sentCount == 1 }
        r.ai.complete(0, with: .failure(.offline))
        await until { controller.progress.canReuseRecognition && !controller.isParsing }
        let restored = try r.reopen()
        let retry = CaptureParseController(coordinator: restored, ocr: ocr)
        retry.startParsing()
        await until { r.ai.sentCount == 2 }
        #expect(await ocr.callCount == 1)
        r.ai.complete(1, with: .success(Self.response))
        await until { restored.screen == .review }
        #expect(restored.review?.recognizedSources == Self.sources)
        try restored.addImages([Data([2])])
        #expect(restored.review?.recognizedSources == nil)
        try restored.saveRecognizedSources(Self.sources)
        try restored.removeImage(try #require(restored.draft?.images.references.last))
        #expect(restored.review?.recognizedSources == nil)
    }
}

private actor GatedCaptureOCR: CaptureImageOCR {
    private var pending: CheckedContinuation<[WorkoutSource], Never>?
    private(set) var callCount = 0
    private var cancelled = false

    func recognize(_ images: [(ImageID, Data)], progress: @Sendable (Int) async -> Void) async throws -> [WorkoutSource] {
        callCount += 1
        let sources = await withCheckedContinuation { pending = $0 }
        cancelled = Task.isCancelled
        try Task.checkCancellation()
        await progress(images.count)
        return sources
    }

    func waitUntilStarted() async {
        let deadline = ContinuousClock.now + .seconds(3)
        while pending == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        if pending == nil { Issue.record("OCR 未启动") }
    }

    func finishWhenStarted(_ sources: [WorkoutSource]) async {
        await waitUntilStarted()
        let continuation = pending
        pending = nil
        continuation?.resume(returning: sources)
    }

    func waitForCancellation() async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !cancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        if !cancelled { Issue.record("OCR 未取消") }
    }
}

@MainActor private final class CaptureBackgroundExecutionStub: BackgroundExecutionProvider {
    @MainActor final class Assertion: BackgroundExecutionTask {
        private(set) var endCount = 0
        func end() { endCount += 1 }
    }

    private(set) var tasks: [Assertion] = []
    private var expiration: (@MainActor () -> Void)?

    func beginTask(named name: String, onExpire: @escaping @MainActor () -> Void) -> any BackgroundExecutionTask {
        #expect(name == "SlashWOD.CaptureParse")
        let task = Assertion()
        tasks.append(task)
        expiration = onExpire
        return task
    }

    func expire() { expiration?() }
}

@MainActor private final class CaptureCancellationSpy: AIGateway {
    private let base: any AIGateway
    private(set) var cancelled: [AIRequestID] = []

    init(_ base: any AIGateway) { self.base = base }
    var isEnabled: Bool { base.isEnabled }
    func setEnabled(_ enabled: Bool) { base.setEnabled(enabled) }
    func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling) {
        base.updateConsent(grant, recommendationRevocation: recommendationRevocation)
    }
    func cancel(_ id: AIRequestID) {
        cancelled.append(id)
        base.cancel(id)
    }
    func parse(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        base.parse(sources: sources, receive: receive)
    }
    func recommend(_ input: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID {
        base.recommend(input, receive: receive)
    }
    func parseAbilities(sources: [AbilityTextSource], receive: @escaping @MainActor (Result<AbilityParseResult, AIGatewayFailure>) -> Void) -> AIRequestID {
        base.parseAbilities(sources: sources, receive: receive)
    }
    func parseStrengthLog(_ input: StrengthLogParseInput, receive: @escaping @MainActor (Result<[ParsedStrengthLogRow], AIGatewayFailure>) -> Void) -> AIRequestID {
        base.parseStrengthLog(input, receive: receive)
    }
}

@MainActor private final class BackgroundCaptureTransport: DeviceSyncTransport {
    let channel = SyncChannel.preparation
    let isReachable = false
    let supportsBackgroundPlans = true
    var sent: [SyncPacket] = []
    func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        sent.append(packet); completion(.backgroundQueued)
    }
}

@MainActor struct CaptureBackgroundReceiptTests {
    @Test("手机业务仓库重启后迟到回执正确落盘，移除／替换待练槽时忽略", arguments: ["current", "used", "replaced"])
    func durableReceiptUpdatesOnlyCurrentSlot(mode: String) throws {
        let r = try CaptureRig(old: PFixture.plan); defer { r.cleanup() }
        let disk = FaultInjectingDocumentStore.Disk()
        let transport = BackgroundCaptureTransport()
        func reopen() throws -> CaptureCoordinator {
            let repo = try PFixture.repository(FaultInjectingDocumentStore(disk: r.store.disk))
            let grant = AIConsentGrant(service: .deepseek, consent: AIConsent(courseParsing: false, abilityRecommendations: false,
                bodyInformation: false, providerModelTraining: false))
            let advice = AdviceCoordinator(gateway: r.ai.gateway, grant: grant, recommendationRevocation: .discardInFlight,
                abilities: PFixture.initial.abilities, profile: PFixture.initial.personalProfile)
            let flow = CaptureCoordinator(repository: repo, files: r.files, gateway: r.ai.gateway, transport: transport, advice: advice,
                planDelivery: try PlanDeliveryLedger(store: FaultInjectingDocumentStore(disk: disk)))
            try flow.restorePendingConnection()
            return flow
        }
        var flow = try reopen()
        try flow.retrySync()
        let p = try #require(transport.sent.last)
        let reply = SyncPacket(channel: p.channel, sequence: p.sequence,
            message: try DeviceMessage(id: p.message.id, sessionID: p.message.sessionID, planVersion: p.message.planVersion,
                payload: .receipt(replyTo: p.message.id, result: .applied)))
        #expect(flow.pendingPlan?.watchSync == .backgroundPending(p.message.id))
        flow = try reopen()
        #expect(flow.pendingPlan?.watchSync == .backgroundPending(p.message.id))
        if mode == "used" {
            let plan = try #require(flow.pendingPlan)
            try flow.trainingDidStart(TrainingStartSnapshot(planID: plan.id, planVersion: plan.version,
                enteredOn: plan.enteredOn, content: plan.content, recommendations: plan.recommendations))
        } else if mode == "replaced" {
            try flow.begin(on: PFixture.day)
            try flow.edit(.wod, text: "完全虚构新课表：AMRAP 10 min，5 次俯卧撑，10 次深蹲")
            _ = try flow.confirm()
        }
        let before = flow.pendingPlan
        flow.receivePlanReceipt(reply)
        if mode == "current" {
            #expect(flow.pendingPlan?.watchSync == .acknowledged(version: p.message.planVersion))
            flow = try reopen()
            #expect(flow.pendingPlan?.watchSync == .acknowledged(version: p.message.planVersion))
        } else {
            #expect(flow.pendingPlan == before)
            if mode == "used" { #expect(flow.pendingPlan == nil) }
            else { #expect(flow.pendingPlan?.version != p.message.planVersion) }
        }
    }
}
