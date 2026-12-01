import Foundation
import Testing
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport

@MainActor private func eventually(_ check: () -> Bool) async {
    for _ in 0..<10_000 { if check() { return }; await Task.yield() }
    Issue.record("设置测试未到达预期回调边界")
}

@MainActor private final class SettingsRig {
    let repo: LocalTrainingRepository
    let store: FaultInjectingDocumentStore
    let receipt: FaultInjectingDocumentStore
    let fake: FakeAIGateway
    let advice: AdviceCoordinator
    let settings: SettingsCoordinator
    let input: AIAdviceInput
    init(consent: AIConsent = AIConsent(courseParsing: true, abilityRecommendations: true, bodyInformation: true, providerModelTraining: true),
         policy: AIRecommendationRevocationHandling = .discardInFlight) throws {
        let record = try BFixture.ability()
        let abilities = try BFixture.profile([record], current: .selected(record.id))
        let personal = PersonalProfile(nickname: "虚构测试", birthMonth: try YearMonth(year: 1995, month: 4), sex: .female,
            height: try Height(centimetres: 168), bodyWeight: try Weight(value: 155, unit: .lb))
        let content = TrainingContent(strengthAndSkill: .init(text: "前蹲 60 kg", unitStatus: .explicitInText),
            wod: .init(text: "", unitStatus: .notApplicable), conditioning: .init(text: "", unitStatus: .notApplicable))
        input = AIAdviceInput(version: PlanVersionID(UUID()), content: content,
            subjects: [AdviceSubject(id: "squat", part: .strengthAndSkill, movement: record.movement.id, original: "前蹲 60 kg")],
            abilities: abilities, profile: personal)
        let local = LocalData(trainings: [try PFixture.record(status: .saved)], deletedTrainings: [], abilities: abilities,
            personalProfile: personal, preparation: .init(draft: nil, pendingPlan: nil), retiredPlans: [],
            aiConsent: consent, displayPreferences: .init(weightUnit: .kg))
        store = FaultInjectingDocumentStore(disk: .init(bytes: try DocumentCodec.encode(PersistenceDocument(contents: local))))
        repo = try LocalTrainingRepository(store: store, initialData: PFixture.initial)
        let grant = AIConsentGrant(service: .deepseek, consent: consent)
        receipt = FaultInjectingDocumentStore(disk: .init(bytes: try JSONEncoder().encode(AIConsentReceipt(grant: grant, enabled: true))))
        fake = FakeAIGateway(enabled: true, grant: grant)
        advice = AdviceCoordinator(gateway: fake.gateway, grant: grant, recommendationRevocation: policy,
            abilities: abilities, profile: personal)
        let savedRepo = repo, liveAdvice = advice
        settings = try SettingsCoordinator(repository: repo, receiptStore: receipt, service: .deepseek,
            advice: advice, recommendationRevocation: policy, didChangeAdvice: {
                if let plan = liveAdvice.pendingPlan {
                    try? savedRepo.savePreparation(.init(draft: nil, pendingPlan: plan), retiredPlans: [])
                }
            }, didImport: {})
    }
    func restoreAdvice() throws {
        let plan = try ConfirmedPlan(id: PlanID(UUID()), version: input.version, enteredOn: PFixture.day,
            content: input.content, watchSync: .notRequested, recommendations: RecommendationSet(items: [PersonalRecommendation(part: .strengthAndSkill,
                text: "虚构旧建议 50 kg", basis: RecommendationBasis(usedMaterials: [.course(version: input.version,
                    part: .strengthAndSkill, section: input.content.strengthAndSkill), .ability(input.abilities.records[0])]))],
                insufficient: [], freshness: .outdated, generation: .completed))
        advice.restore(plan, subjects: input.subjects)
        try repo.savePreparation(.init(draft: nil, pendingPlan: plan), retiredPlans: [])
    }
    func output() throws -> Data {
        guard case .advice(let request) = fake.requests[0] else { throw PersistenceError.invalidDocument }
        return try JSONSerialization.data(withJSONObject: ["version": 1, "items": [["subjectID": "squat", "status": "suggested",
            "action": "weight", "value": 50, "unit": "kg", "abilityID": input.abilities.records[0].id.rawValue.uuidString,
            "basisIDs": ["course:strengthAndSkill", "ability:\(input.abilities.records[0].id.rawValue.uuidString)"] + request.body.keys.sorted(), "reason": NSNull()]]])
    }
}

@MainActor @Suite("T18 设置、独立同意与个人资料") struct SettingsTests {
    @Test("066 恢复用途独立持久化，不改课表建议与其请求")
    func recoveryConsentIsIndependent() throws {
        let rig = try SettingsRig()
        try rig.restoreAdvice()
        let original = rig.repo.snapshot().contents.preparation.pendingPlan
        #expect(!rig.settings.consent.recoveryWording && rig.settings.recoveryGrant == nil)
        try rig.settings.setConsent(.recoveryWording, to: true)
        #expect(rig.settings.recoveryGrant?.consent.recoveryWording == true)
        #expect(rig.repo.snapshot().contents.preparation.pendingPlan == original)
        #expect(rig.advice.pendingPlan == original && rig.fake.sentCount == 0)
        let reopened = try SettingsCoordinator(repository: rig.repo, receiptStore: rig.receipt, service: .deepseek,
            advice: rig.advice, recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
        #expect(reopened.consent.recoveryWording && reopened.recoveryGrant != nil)
        try reopened.setConsent(.recoveryWording, to: false)
        #expect(reopened.recoveryGrant == nil && reopened.consent.abilityRecommendations)
        #expect(rig.repo.snapshot().contents.preparation.pendingPlan == original && rig.fake.sentCount == 0)
    }
    @Test("051 切换重量显示单位不改变冻结课表或刷新建议")
    func frozenPlanSurvivesPreferenceChanges() throws {
        let r = try SettingsRig()
        let recommendations = RecommendationSet(items: [], insufficient: [], freshness: .current,
            generation: .completed, partTexts: PartAdviceTexts(strengthAndSkill: "虚构建议 50 lb"))
        let plan = try ConfirmedPlan(id: PlanID(UUID()), version: r.input.version, enteredOn: PFixture.day,
            content: r.input.content.freezingWeightUnit(.lb), watchSync: .notRequested, recommendations: recommendations)
        r.advice.restore(plan, subjects: r.input.subjects)
        try r.repo.savePreparation(.init(draft: nil, pendingPlan: plan), retiredPlans: [])
        for unit in [WeightUnit.kg, .lb, .kg] {
            try r.settings.setWeightUnit(unit)
            #expect(r.repo.snapshot().contents.preparation.pendingPlan == plan)
            #expect(r.advice.pendingPlan == plan)
            #expect(r.fake.sentCount == 0)
        }
    }
    @Test("关闭任一授权保留其他用途状态和各自请求行为", arguments: AIConsentPurpose.allCases, Array(0..<32))
    func independentSwitches(_ purpose: AIConsentPurpose, _ bits: Int) async throws {
        let original = AIConsent(courseParsing: bits & 1 != 0, abilityRecommendations: bits & 2 != 0,
            bodyInformation: bits & 4 != 0, providerModelTraining: bits & 8 != 0, abilityParsing: bits & 16 != 0)
        let r = try SettingsRig(consent: original)
        try r.settings.setConsent(purpose, to: false)
        let current = r.settings.consent
        for other in AIConsentPurpose.allCases where other != purpose {
            #expect(other.value(in: current) == other.value(in: original))
        }
        #expect(!purpose.value(in: current))
        #expect(r.repo.snapshot().contents.aiConsent == current)
        #expect(r.fake.gateway.isEnabled) // 撤回用途不是全局关闭。
        var parseFailure: AIGatewayFailure?
        var adviceFailure: AIGatewayFailure?
        var abilityFailure: AIGatewayFailure?
        r.fake.gateway.parse(sources: [WorkoutSource(id: "one", occurrence: "one", text: "前蹲 60 kg", unitStatus: .explicitInText)]) {
            if case .failure(let error) = $0 { parseFailure = error }
        }
        r.fake.gateway.recommend(r.input) { if case .failure(let error) = $0 { adviceFailure = error } }
        r.fake.gateway.parseAbilities(sources: [.init(id: "selected-note", text: "前蹲 60 kg 做5次")]) {
            if case .failure(let error) = $0 { abilityFailure = error }
        }
        let expected = (current.abilityParsing ? 1 : 0) + (current.courseParsing ? 1 : 0) + (current.abilityRecommendations ? 1 : 0)
        await eventually { r.fake.sentCount == expected && (current.courseParsing || parseFailure != nil) && (current.abilityRecommendations || adviceFailure != nil) && (current.abilityParsing || abilityFailure != nil) }
        if !current.abilityParsing { #expect(abilityFailure == .consentRequired) }
        if !current.courseParsing { #expect(parseFailure == .consentRequired) }
        if !current.abilityRecommendations { #expect(adviceFailure == .consentRequired) }
        for (index, request) in r.fake.requests.enumerated() {
            if case .advice(let request) = request {
                #expect(request.body.isEmpty == !current.bodyInformation)
                #expect(request.abilities == r.input.abilities.records)
            }
            if case .parse(let request) = request {
                let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
                #expect(Set(object.keys) == ["sources", "movements"])
            }
            r.fake.complete(index, with: .failure(.offline))
        }
        await eventually { r.fake.settledCount == expected }
        // 关闭供应商训练用途时，上面的不训练服务仍正常收到已授权请求。
        let reopened = try SettingsCoordinator(repository: r.repo, receiptStore: r.receipt, service: .deepseek, advice: r.advice,
            recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
        #expect(reopened.consent == current && !reopened.needsServiceConfirmation)
    }

    @Test("暂停 AI 保留旧建议、依据未更新及历史；晚到结果不写回")
    func pauseKeepsAdviceAndOutdatedMarker() async throws {
        let r = try SettingsRig(); try r.restoreAdvice()
        let old = try #require(r.advice.pendingPlan?.recommendations.items)
        var draft = try PersonalProfileDraft(profile: r.input.profile, preferences: .init(weightUnit: .kg))
        draft.height = "169"
        try r.settings.saveProfile(draft.confirmed(), expecting: r.input.profile)
        await eventually { r.fake.sentCount == 1 }
        #expect(r.advice.pendingPlan?.recommendations.freshness == .outdated)
        let history = r.repo.snapshot().contents.trainings
        let consent = r.settings.consent
        try r.settings.setEnabled(false)
        let paused = r.advice.pendingPlan
        r.fake.complete(0, with: .success(try r.output()))
        await eventually { r.fake.settledCount == 1 }
        #expect(r.advice.pendingPlan == paused)
        #expect(r.advice.pendingPlan?.recommendations.items == old)
        #expect(r.advice.pendingPlan?.recommendations.freshness == .outdated)
        #expect(r.repo.snapshot().contents.preparation.pendingPlan?.recommendations.items == old)
        #expect(r.repo.snapshot().contents.preparation.pendingPlan?.recommendations.freshness == .outdated)
        #expect(r.settings.consent == consent && r.repo.snapshot().contents.trainings == history)
        var rejected = false
        r.fake.gateway.recommend(r.input) { if case .failure(.disabled) = $0 { rejected = true } }
        #expect(rejected && r.fake.sentCount == 1)
        try r.settings.setEnabled(true)
        #expect(r.advice.pendingPlan == paused && r.fake.sentCount == 1)
    }

    @Test("重量切换及打开资料后直接完成，不回写换算值也不重新生成建议")
    func unitsAreDisplayOnly() async throws {
        let r = try SettingsRig(); try r.restoreAdvice()
        let original = r.repo.snapshot().contents
        let oldAdvice = r.advice.pendingPlan
        for unit in [WeightUnit.lb, .kg, .lb, .kg] {
            try r.settings.setWeightUnit(unit)
            let d = r.repo.snapshot().contents
            #expect(d.abilities == original.abilities && d.trainings == original.trainings)
            #expect(d.personalProfile == original.personalProfile && d.preparation == original.preparation)
            let draft = try PersonalProfileDraft(profile: d.personalProfile, preferences: d.displayPreferences)
            try r.settings.saveProfile(draft.confirmed(), expecting: d.personalProfile)
            #expect(r.repo.snapshot().contents.personalProfile == original.personalProfile)
            #expect(r.advice.pendingPlan == oldAdvice)
        }
        for _ in 0..<100 { await Task.yield() }
        #expect(r.fake.sentCount == 0)
        let reopened = try LocalTrainingRepository(store: r.store, initialData: PFixture.initial)
        #expect(reopened.snapshot().contents.personalProfile.bodyWeight == (try Weight(value: 155, unit: .lb)))
        #expect(reopened.snapshot().contents.displayPreferences.weightUnit == .kg)
    }

    @Test("五项可清空，不填性别不推定；授权后请求仍不带未知身体字段")
    func emptyProfileDoesNotInventValues() async throws {
        let r = try SettingsRig()
        var draft = try PersonalProfileDraft(profile: r.input.profile, preferences: .init(weightUnit: .lb))
        draft.nickname = "  "; draft.birthMonth = ""; draft.sex = nil; draft.height = ""; draft.bodyWeight = ""
        let empty = try draft.confirmed()
        #expect(empty == PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil))
        try r.settings.saveProfile(empty, expecting: r.input.profile)
        let reopened = try LocalTrainingRepository(store: r.store, initialData: PFixture.initial)
        let emptyDraft = try PersonalProfileDraft(profile: reopened.snapshot().contents.personalProfile, preferences: .init(weightUnit: .kg))
        #expect(emptyDraft.nickname.isEmpty && emptyDraft.birthMonth.isEmpty && emptyDraft.sex == nil && emptyDraft.height.isEmpty && emptyDraft.bodyWeight.isEmpty)
        let input = AIAdviceInput(version: r.input.version, content: r.input.content, subjects: r.input.subjects, abilities: r.input.abilities, profile: empty)
        r.fake.gateway.recommend(input) { _ in }
        await eventually { r.fake.sentCount == 1 }
        guard case .advice(let request) = r.fake.requests[0] else { Issue.record("expected advice"); return }
        #expect(request.body.isEmpty && request.abilities == r.input.abilities.records)
        r.fake.complete(0, with: .failure(.offline))
        await eventually { r.fake.settledCount == 1 }
    }

    @Test("P-05 两种显式选项只影响撤回后的在途建议", arguments: [false, true])
    func explicitRevocationPolicy(_ finish: Bool) async throws {
        let r = try SettingsRig(policy: finish ? .finishInFlight : .discardInFlight)
        try r.advice.confirm(ConfirmedPlan(id: PlanID(UUID()), version: r.input.version, enteredOn: PFixture.day,
            content: r.input.content, watchSync: .notRequested, recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested)), subjects: r.input.subjects)
        await eventually { r.fake.sentCount == 1 }
        try r.settings.setConsent(.abilityRecommendations, to: false)
        r.fake.complete(0, with: .success(try r.output()))
        await eventually { r.fake.settledCount == 1 }
        #expect(r.advice.pendingPlan?.recommendations.items.isEmpty == !finish)
        #expect(r.settings.consent.courseParsing && r.settings.consent.bodyInformation && r.settings.consent.providerModelTraining)
    }

    @Test("缺失或变化的服务收据不能复用旧授权")
    func serviceIdentityRequiresReconfirmation() throws {
        let r = try SettingsRig()
        let changed = try SettingsCoordinator(repository: r.repo, receiptStore: r.receipt,
            service: AIServiceIdentity(service: "different-service", scopeVersion: 2), advice: r.advice,
            recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
        #expect(changed.needsServiceConfirmation && changed.consent == SettingsCoordinator.noConsent)
        try changed.setConsent(.bodyInformation, to: true)
        #expect(changed.consent.bodyInformation && !changed.consent.courseParsing && !changed.consent.abilityRecommendations && !changed.consent.providerModelTraining)
    }

    @Test(arguments: [false, true])
    func legacyReceiptsDecodeAndRequireDeepSeekConsent(_ includesCompanion: Bool) throws {
        let r = try SettingsRig()
        let old = AIServiceIdentity(service: includesCompanion ? "legacy-hybrid-service" : "bailian-beijing-qwen3.8-max-api",
            scopeVersion: 1)
        let consent = r.repo.snapshot().contents.aiConsent
        let receipt = AIConsentReceipt(grant: .init(service: old, consent: consent), enabled: true,
            companionService: includesCompanion ? "bailian-beijing-qwen3.8-max-api" : nil)
        let bytes = try JSONEncoder().encode(receipt)
        #expect(try JSONDecoder().decode(AIConsentReceipt.self, from: bytes) == receipt)
        try r.receipt.replace(with: bytes, expecting: r.receipt.read())
        let reopened = try SettingsCoordinator(repository: r.repo, receiptStore: r.receipt, service: .deepseek,
            advice: r.advice, recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
        #expect(reopened.needsServiceConfirmation && reopened.consent == SettingsCoordinator.noConsent)
        try reopened.enableQuickAI(whiteboardImageUpload: false, providerModelTraining: true)
        #expect(reopened.consent.providerModelTraining && reopened.consent.courseParsing)
        #expect(!reopened.consent.whiteboardImageUpload && !reopened.consent.recoveryWording)
        let saved = try r.receipt.read()
        let current = try JSONDecoder().decode(AIConsentReceipt.self, from: #require(saved))
        #expect(current.matches(.deepseek, consent: reopened.consent))
    }

    @Test("保存失败不冒报成功，不放行新授权或改写资料")
    func failedSaveDoesNotApply() throws {
        let r = try SettingsRig(consent: SettingsCoordinator.noConsent)
        let original = r.repo.snapshot()
        r.receipt.writes = [.fail]
        #expect(throws: (any Error).self) { try r.settings.setConsent(.courseParsing, to: true) }
        #expect(r.settings.consent == SettingsCoordinator.noConsent && r.repo.snapshot() == original)
        r.store.writes = [.fail]
        #expect(throws: (any Error).self) { try r.settings.setWeightUnit(.lb) }
        #expect(r.repo.snapshot() == original)
    }

    @Test("备份入口保留旧建议，导入结果逐项展示已有/已使用课表与冲突跳过原因")
    func backupEntryReportsSkippedItems() throws {
        let r = try SettingsRig(); try r.restoreAdvice()
        let bytes = try r.settings.exportBackup()
        #expect(try BackupService.decode(bytes).contents.personalProfile == r.input.profile)
        let other = try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: PFixture.day,
            content: PFixture.content, watchSync: .notRequested, recommendations: PFixture.recommendation)
        let incoming = BFixture.data(pending: other)
        try r.settings.importBackup(BackupService.export(incoming))
        #expect(r.settings.importNotices?.contains { $0.contains("已有本机待练") } == true)
        try r.repo.savePreparation(.init(draft: nil, pendingPlan: nil), retiredPlans: [.init(id: other.id, version: other.version, reason: .used)])
        try r.settings.importBackup(BackupService.export(incoming))
        #expect(r.settings.importNotices?.contains { $0.contains("已使用") } == true)
        #expect(r.settings.importNotices?.contains { $0.contains("个人资料冲突") } == true)
        #expect(r.repo.snapshot().contents.preparation.pendingPlan == nil)
    }

    @Test("导入待练内容接回同步入口，保留旧建议，不自动上传或开练")
    func importedPlanReconnectsWithoutClearingAdvice() throws {
        let r = try SettingsRig(); try r.restoreAdvice()
        let saved = try #require(r.repo.snapshot().contents.preparation.pendingPlan)
        let grant = AIConsentGrant(service: .deepseek, consent: r.settings.consent)
        let freshAdvice = AdviceCoordinator(gateway: r.fake.gateway, grant: grant, recommendationRevocation: .discardInFlight,
            abilities: r.input.abilities, profile: r.input.profile)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = DeterministicSyncTransport(channel: .preparation)
        let capture = CaptureCoordinator(repository: r.repo, files: try LocalDraftFiles(root: root),
            gateway: r.fake.gateway, transport: transport, advice: freshAdvice)
        try capture.restorePendingConnection()
        #expect(capture.sync != nil && capture.pendingPlan?.watchSync == .notRequested)
        #expect(freshAdvice.pendingPlan?.recommendations == saved.recommendations)
        #expect(transport.submitted.isEmpty && r.fake.sentCount == 0)
        // 当前 v1 未保存核对过的动作关联；不能猜关联或把旧建议当新建议。
        freshAdvice.setEnabled(false); freshAdvice.setEnabled(true)
        #expect(freshAdvice.pendingPlan?.recommendations == saved.recommendations)
        #expect(r.fake.sentCount == 0)
    }

    @Test("服务收据真实文件往返；暂停状态重启仍保留，备份不携带同意")
    func receiptFileAndPauseSurviveRestart() throws {
        let r = try SettingsRig()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("receipt.json")
        let disk = AIConsentReceiptFileStore(url: url)
        #expect(try disk.read() == nil)
        let bytes = try #require(r.receipt.disk.bytes)
        try disk.replace(with: bytes, expecting: nil)
        let live = try SettingsCoordinator(repository: r.repo, receiptStore: disk, service: .deepseek,
            advice: r.advice, recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
        try live.setEnabled(false)
        let reopened = try SettingsCoordinator(repository: r.repo, receiptStore: AIConsentReceiptFileStore(url: url),
            service: .deepseek, advice: r.advice, recommendationRevocation: .finishInFlight, didChangeAdvice: {}, didImport: {})
        #expect(!reopened.isEnabled && reopened.consent == r.settings.consent)
        let backup = String(decoding: try reopened.exportBackup(), as: UTF8.self)
        #expect(!backup.contains("aiConsent") && !backup.contains("scopeVersion"))
    }

    @Test("无效数字/年月保留输入供修改，不静默转成空或默认值")
    func invalidInputsAreRejected() throws {
        let r = try SettingsRig()
        var draft = try PersonalProfileDraft(profile: r.input.profile, preferences: .init(weightUnit: .kg))
        for value in ["70abc", "-1", "0", "NaN"] {
            draft.bodyWeight = value
            #expect(throws: (any Error).self) { try draft.confirmed() }
        }
        draft.bodyWeight = "74"
        draft.birthMonth = "1990-13"
        #expect(throws: (any Error).self) { try draft.confirmed() }
    }
}

@MainActor @Suite("T19 独立用途说明与资料保存")
struct T19ConsentPersistenceTests {
    @Test("052 同意与不同意都持久保存，其他用途不变", arguments: AIConsentPurpose.allCases, [false, true])
    func bothConsentChoicesPersist(_ purpose: AIConsentPurpose, _ choice: Bool) throws {
        let initial = purpose.setting(!choice, in: SettingsCoordinator.noConsent)
        let r = try SettingsRig(consent: initial)
        try r.settings.setConsent(purpose, to: choice)
        let reopened = try SettingsCoordinator(repository: r.repo, receiptStore: r.receipt, service: .deepseek,
            advice: r.advice, recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
        #expect(purpose.value(in: reopened.consent) == choice)
        #expect(!reopened.needsExplanation(purpose))
        #expect(r.repo.snapshot().contents.aiConsent == reopened.consent)
        for other in AIConsentPurpose.allCases where other != purpose {
            #expect(other.value(in: reopened.consent) == other.value(in: initial))
        }
    }

    @Test("052 两种选择保存失败保留原授权，可重试", arguments: AIConsentPurpose.allCases, [false, true])
    func bothConsentChoicesFailWithoutApplying(_ purpose: AIConsentPurpose, _ choice: Bool) throws {
        for failReceipt in [false, true] {
            let initial = purpose.setting(!choice, in: SettingsCoordinator.noConsent)
            let r = try SettingsRig(consent: initial)
            let before = r.repo.snapshot().contents
            let neededExplanation = r.settings.needsExplanation(purpose)
            if failReceipt { r.receipt.writes = [.fail] } else { r.store.writes = [.fail] }
            #expect(throws: (any Error).self) { try r.settings.setConsent(purpose, to: choice) }
            #expect(r.settings.consent == initial)
            #expect(r.repo.snapshot().contents == before)
            #expect(r.settings.needsExplanation(purpose) == neededExplanation)
            try r.settings.setConsent(purpose, to: choice)
            #expect(purpose.value(in: r.settings.consent) == choice)
            #expect(!r.settings.needsExplanation(purpose))
        }
    }

    @Test("D01 四项开启互不影响，拒绝也记住同服务已选择，重启不重复询问")
    func allFourChoicesAreIndependentAndRemembered() throws {
        for purpose in AIConsentPurpose.allCases {
            let r = try SettingsRig(consent: SettingsCoordinator.noConsent)
            #expect(r.settings.needsExplanation(purpose))
            try r.settings.setConsent(purpose, to: false)
            #expect(!r.settings.needsExplanation(purpose))
            #expect(r.settings.consent == SettingsCoordinator.noConsent)
            let reopened = try SettingsCoordinator(repository: r.repo, receiptStore: r.receipt, service: .deepseek,
                advice: r.advice, recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
            #expect(!reopened.needsExplanation(purpose))
            for other in AIConsentPurpose.allCases where other != purpose { #expect(reopened.needsExplanation(other)) }
            try reopened.setConsent(purpose, to: true)
            for other in AIConsentPurpose.allCases { #expect(other.value(in: reopened.consent) == (purpose == other)) }
            let changed = try SettingsCoordinator(repository: r.repo, receiptStore: r.receipt,
                service: AIServiceIdentity(service: "test-new-scope", scopeVersion: 2), advice: r.advice,
                recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
            #expect(changed.reviewedPurposes.isEmpty)
        }
    }
    @Test("D01 同意落盘失败不跳过首次说明，也不开放发送", arguments: [AIConsentPurpose.abilityRecommendations, .abilityParsing])
    func failedChoiceRemainsUnreviewed(_ purpose: AIConsentPurpose) throws {
        let r = try SettingsRig(consent: SettingsCoordinator.noConsent)
        r.receipt.writes = [.fail]
        #expect(throws: (any Error).self) { try r.settings.setConsent(purpose, to: true) }
        #expect(r.settings.needsExplanation(purpose))
        #expect(r.settings.consent == SettingsCoordinator.noConsent)
    }
    @Test("D10 出生年月面板清空不保存，外层完成保存且不改变四项同意")
    func clearBirthMonthOnlyOnOuterConfirmation() throws {
        let r = try SettingsRig()
        let original = r.repo.snapshot().contents.personalProfile
        let consent = r.settings.consent
        var draft = try PersonalProfileDraft(profile: original, preferences: .init(weightUnit: .kg))
        draft.birthMonth = ""
        #expect(r.repo.snapshot().contents.personalProfile == original)
        try r.settings.saveProfile(draft.confirmed(), expecting: original)
        let reopened = try LocalTrainingRepository(store: r.store, initialData: PFixture.initial)
        #expect(reopened.snapshot().contents.personalProfile.birthMonth == nil)
        #expect(r.settings.consent == consent)
    }
    @Test("D08 重复导入逐项说明，能力入历史不误计跳过，落盘失败无成功结果")
    func importResultExplainsDuplicatesAndCommitFailures() throws {
        let r = try SettingsRig()
        let bytes = try r.settings.exportBackup()
        try r.settings.importBackup(bytes)
        let notices = try #require(r.settings.importNotices)
        #expect(notices.contains { $0 == "跳过 2 条记录／课表" })
        #expect(notices.filter { $0.contains("重复记录，未再添加") }.count == 2)
        let another = try BFixture.ability()
        let incoming = BFixture.data(abilities: try BFixture.profile([another], current: .selected(another.id)))
        try r.settings.importBackup(BackupService.export(incoming))
        #expect(r.settings.importNotices?.contains { $0.contains("已合并到历史") } == true)
        #expect(r.settings.importNotices?.contains { $0.contains("跳过 0") } == true)
        let before = r.repo.snapshot()
        r.store.writes = [.fail]
        #expect(throws: (any Error).self) { try r.settings.importBackup(bytes) }
        #expect(r.settings.importNotices == nil)
        #expect(r.repo.snapshot() == before)
    }
}
