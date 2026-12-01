import Foundation
import Testing
@testable import SlashWODCore

// 复用 T10 冻结虚构样例和 T09 真门禁假后端，无真实 AI 调用。
@MainActor private final class AdviceRig {
    let fixture: AIFixture
    let fake: FakeAIGateway
    let coordinator: AdviceCoordinator
    let input: AIAdviceInput
    init(enabled: Bool = true, consent: AIConsent = aiConsent, diagnostics: AIDiagnosticsLogger = .shared) throws {
        fixture = try AIFixture.load("normal").0
        input = try gatewayInput(fixture)
        fake = FakeAIGateway(enabled: enabled, grant: gatewayGrant(consent))
        coordinator = AdviceCoordinator(gateway: fake.gateway, grant: gatewayGrant(consent),
            recommendationRevocation: .discardInFlight, abilities: input.abilities, profile: input.profile, diagnostics: diagnostics)
    }
    func plan(id: PlanID = Fixture.planID, version: PlanVersionID? = nil,
              content: TrainingContent? = nil, synced: Bool = true) throws -> ConfirmedPlan {
        let version = version ?? input.version
        return try ConfirmedPlan(id: id, version: version, enteredOn: Fixture.day,
            content: content ?? input.content, watchSync: synced ? .acknowledged(version: version) : .notRequested,
            recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested))
    }
    func confirm() throws { try coordinator.confirm(plan(), subjects: input.subjects) }
    func request(_ index: Int) async throws -> AdviceRequest {
        await gatewayEventually { self.fake.sentCount > index }
        guard case .advice(let request) = try #require(fake.requests.dropFirst(index).first) else {
            throw ContractError.invalidValue("expected recommendation request")
        }
        return request
    }
    func output(_ index: Int, value: Int = 55) throws -> Data {
        guard case .advice(let request) = fake.requests[index] else { throw ContractError.invalidValue("expected advice") }
        var (_, output, item) = try normalAdvice()
        item["value"] = value
        item["basisIDs"] = ["course:strengthAndSkill", "ability:\(input.abilities.records[0].id.rawValue.uuidString)"] + request.body.keys.sorted()
        output["items"] = [item]
        return try aiJSON(output)
    }
    func succeed(_ index: Int = 0, value: Int = 55) async throws {
        _ = try await request(index)
        fake.complete(index, with: .success(try output(index, value: value)))
        await gatewayEventually { self.coordinator.pendingPlan?.recommendations.generation == .completed }
    }
    func changedAbility(_ weight: Decimal = 90) throws -> AbilityProfile {
        let original = input.abilities.records[0]
        let changed = try AbilityRecord(id: original.id, movement: original.movement,
            performance: .strength(.repetitions(weight: Weight(value: weight, unit: .kg), count: RepetitionCount(5))),
            performedOn: original.performedOn, enteredOn: original.enteredOn)
        return try AbilityProfile(records: [changed], selections: input.abilities.selections, deletedRecordIDs: [])
    }
    func start() throws -> SessionDriver {
        let plan = try #require(coordinator.pendingPlan)
        var driver = SessionDriver(plan: plan)
        try driver.start()
        try coordinator.trainingDidStart(#require(driver.state.snapshot))
        return driver
    }
    func finish(_ driver: inout SessionDriver) throws -> TrainingRecord {
        let completion = try driver.end(20, 21)
        return try completion.makeRecord(heartRate: .init(samples: [], gaps: []),
            activeEnergy: .init(kilocalories: nil, completeness: .missingSamples),
            notes: .init(strengthAndSkill: nil, wod: nil, conditioning: nil), localSave: .saved, phoneSync: .notRequested)
    }
}

@Suite("T12 个性化建议：需求可观察场景逐条验证") @MainActor
struct AdviceCoordinatorTests {
    @Test("场馆要求某动作使用 60 kg，App 给出不同的个人重量建议时，用户仍能看到场馆的 60 kg")
    func originalCourseAndAdviceStaySeparate() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let plan = try #require(r.coordinator.pendingPlan)
        #expect(plan.content == r.input.content)
        #expect(plan.content.strengthAndSkill.text.contains("60 kg"))
        #expect(plan.recommendations.items[0].text.contains("55.0 kg（仅供参考）"))
    }

    @Test("查看某部分建议时，可同时看到相关能力记录和课表要求的简短说明；若用户只提供连续完成情况，说明不能将其写成已测得的极限能力")
    func basisExplainsActualAbilityAndCourse() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let basis = try #require(r.coordinator.pendingPlan?.recommendations.items.first?.basis)
        let summary = AdviceBasisSummary.text(basis, catalog: try MovementCatalog())
        #expect(summary.contains("80 kg × 5 次（完成记录）"))
        #expect(summary.contains("前蹲 5×5，60 kg"))
        #expect(!summary.contains("单次最大"))
        #expect(basis.usedMaterials.contains(.ability(r.input.abilities.records[0])))
    }

    @Test("用户查看建议后，无需逐项点击采纳即可继续训练流程；原训练内容保持不变，也不自动产生实际完成成绩")
    func startNeedsNoAcceptanceAndCreatesNoActualResults() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        var driver = try r.start()
        let record = try r.finish(&driver)
        #expect(record.startSnapshot.content == r.input.content)
        #expect(record.notes == TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil))
        #expect(record.startSnapshot.recommendations.items.count == 1)
    }

    @Test("用户已同意相应数据处理并有足够能力资料，核对确认课表后，界面显示建议生成状态，成功后在对应部分展示；无需额外触发")
    func confirmationAutomaticallyGeneratesWithoutBlockingSync() async throws {
        let r = try AdviceRig()
        try r.coordinator.confirm(r.plan(synced: false), subjects: r.input.subjects)
        #expect(r.coordinator.pendingPlan?.recommendations.generation == .generating)
        #expect(r.coordinator.pendingPlan?.watchSync == .notRequested)
        _ = try await r.request(0)
        try r.coordinator.updateWatchSync(.acknowledged(version: r.input.version), planID: Fixture.planID, version: r.input.version)
        try await r.succeed()
        #expect(r.coordinator.pendingPlan?.recommendations.items.first?.part == .strengthAndSkill)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .current)
        #expect(r.fake.sentCount == 1)
    }

    @Test("待练课表包含前蹲，用户确认修正了当前前蹲能力，App 自动刷新建议；成功后展示依据新能力生成的结果")
    func relatedAbilityAutomaticallyRefreshesAndMarksOldBasis() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let old = try #require(r.coordinator.pendingPlan?.recommendations)
        let updated = try r.changedAbility()
        r.coordinator.abilitiesConfirmed(updated)
        #expect(r.coordinator.pendingPlan?.recommendations.items == old.items)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .outdated)
        #expect(r.coordinator.pendingPlan?.recommendations.generation == .generating)
        let request = try await r.request(1)
        #expect(request.abilities == updated.records)
        try await r.succeed(1, value: 65)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .current)
        #expect(r.coordinator.pendingPlan?.recommendations.items[0].basis.usedMaterials.contains(.ability(updated.records[0])) == true)
    }

    @Test("失败则明确提示更新失败，旧建议若保留需注明依据未更新")
    func refreshFailureRetainsOldAdviceAndOutdatedMarker() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let old = try #require(r.coordinator.pendingPlan?.recommendations)
        r.coordinator.abilitiesConfirmed(try r.changedAbility())
        _ = try await r.request(1)
        r.fake.complete(1, with: .failure(.offline))
        await gatewayEventually { r.coordinator.failure == .offline }
        #expect(r.coordinator.pendingPlan?.recommendations.items == old.items)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .outdated)
        #expect(r.coordinator.pendingPlan?.recommendations.generation == .failed(.explained(AIGatewayFailure.offline.withCode(.netOffline).message)))
        #expect(r.coordinator.offersManualRetry)
        var driver = try r.start()
        #expect(try r.finish(&driver).startSnapshot.recommendations.freshness == .outdated)
    }

    @Test("开练时已有个人建议，训练开始后更新相关动作能力，本次展示及结束后的历史建议仍保留开练时版本")
    func abilityChangesAfterStartCannotRewriteLiveOrHistory() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let expected = try #require(r.coordinator.pendingPlan?.recommendations)
        var driver = try r.start()
        r.coordinator.abilitiesConfirmed(try r.changedAbility())
        r.coordinator.personalProfileConfirmed(Fixture.profile)
        r.coordinator.retry()
        #expect(driver.state.snapshot?.recommendations == expected)
        let history = try r.finish(&driver)
        #expect(try roundTrip(history).startSnapshot.recommendations == expected)
        #expect(r.fake.sentCount == 1 && r.coordinator.pendingPlan == nil)
    }

    @Test("用户在建议仍生成时开始训练，10 秒后收到结果，本次训练页面及历史记录均不新增该建议", arguments: [false, true], [false, true])
    func lateResultCannotEnterTrainingHistoryOrNextPlan(_ hadOldAdvice: Bool, _ arrivesAfterNextPlan: Bool) async throws {
        let r = try AdviceRig(); try r.confirm()
        if hadOldAdvice {
            try await r.succeed()
            r.coordinator.abilitiesConfirmed(try r.changedAbility())
        }
        let index = hadOldAdvice ? 1 : 0
        _ = try await r.request(index)
        let expected = try #require(r.coordinator.pendingPlan?.recommendations)
        if hadOldAdvice { #expect(expected.freshness == .outdated) }
        var driver = try r.start()
        try driver.event(.checkpoint, 10)
        if !arrivesAfterNextPlan {
            r.fake.complete(index, with: .success(try r.output(index, value: 99)))
            await gatewayEventually { r.fake.settledCount == index + 1 }
            #expect(driver.state.phase == .active && driver.state.snapshot?.recommendations == expected)
        }
        let history = try r.finish(&driver)
        let next = try r.plan(id: PlanID(UUID()), version: PlanVersionID(UUID()))
        try r.coordinator.confirm(next, subjects: r.input.subjects)
        _ = try await r.request(index + 1)
        if arrivesAfterNextPlan {
            r.fake.complete(index, with: .success(try r.output(index, value: 99)))
            await gatewayEventually { r.fake.settledCount == index + 1 }
        }
        #expect(driver.state.snapshot?.recommendations == expected)
        #expect(try roundTrip(history).startSnapshot.recommendations == expected)
        #expect(r.coordinator.pendingPlan?.recommendations.items.isEmpty == true)
        try await r.succeed(index + 1, value: 45)
        #expect(r.coordinator.pendingPlan?.id == next.id)
        #expect(r.coordinator.pendingPlan?.recommendations.items[0].text.contains("45.0") == true)
        #expect(history.startSnapshot.recommendations == expected)
    }

    @Test("课表包含前蹲和双摇，前蹲的相关能力及课表依据充分，而双摇能力未填写")
    func partialEvidenceKeepsSquatAdviceAndOriginalDoubleUnders() async throws {
        let r = try AdviceRig()
        let content = TrainingContent(strengthAndSkill: r.input.content.strengthAndSkill,
            wod: .init(text: "双摇 50 次", unitStatus: .notApplicable), conditioning: Fixture.emptySection)
        let subjects = r.input.subjects + [AdviceSubject(id: "double", part: .wod,
            movement: MovementID(rawValue: "fictional-double-under"), original: "双摇 50 次")]
        try r.coordinator.confirm(r.plan(content: content), subjects: subjects)
        let request = try await r.request(0)
        #expect(request.abilities == r.input.abilities.records)
        var (_, output, item) = try normalAdvice()
        item["value"] = 55
        output["items"] = [item, ["subjectID": "double", "status": "insufficient", "action": NSNull(),
            "value": NSNull(), "unit": NSNull(), "abilityID": NSNull(), "basisIDs": [], "reason": "missingAbility"]]
        r.fake.complete(0, with: .success(try aiJSON(output)))
        await gatewayEventually { r.coordinator.pendingPlan?.recommendations.generation == .completed }
        let result = try #require(r.coordinator.pendingPlan)
        #expect(result.content == content)
        #expect(result.recommendations.items.count == 1)
        #expect(result.recommendations.insufficient == [.init(part: .wod, subject: "双摇 50 次", reason: "相关能力资料不足，保留场馆原要求")])
        var driver = try r.start(); #expect(try r.finish(&driver).startSnapshot.content.wod.text == "双摇 50 次")
    }

    @Test("训练内容已同步但推荐失败，用户能看到无可用建议的提示，并能开始记录；不会因等待建议而阻止启动")
    func failedAdviceStillAllowsSyncedTraining() async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        r.fake.complete(0, with: .failure(.generationFailed))
        await gatewayEventually { r.coordinator.failure == .generationFailed }
        #expect(r.coordinator.pendingPlan?.recommendations.items.isEmpty == true)
        var driver = try r.start()
        #expect(driver.state.phase == .active)
        #expect(try r.finish(&driver).startSnapshot.recommendations.generation == .failed(.explained(AIGatewayFailure.generationFailed(.unknown).message)))
    }

    @Test("建议因网络问题生成失败，网络恢复后仍显示失败状态和重试入口；用户点击后重新生成，也可直接开始训练")
    func networkRecoveryNeverRetriesButManualActionDoes() async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        r.fake.complete(0, with: .failure(.offline))
        await gatewayEventually { r.coordinator.failure == .offline }
        // 此层没有网络恢复入口；让出执行权也无排队请求或计时器重发。
        for _ in 0..<100 { await Task.yield() }
        r.coordinator.setEnabled(true) // 已开启不属于“重新开启”。
        try r.confirm() // 重复确认通知也不重试。
        #expect(r.fake.sentCount == 1 && r.coordinator.failure == .offline && r.coordinator.offersManualRetry)
        r.coordinator.retry(); r.coordinator.retry() // 生成中重复点击不再发请求。
        try await r.succeed(1)
        #expect(r.fake.sentCount == 2 && !r.coordinator.offersManualRetry)
    }

    @Test("用户已同意发送身体资料并填写完整，某条建议使用了体重和年龄时，依据说明中可看到这两项")
    func bodyEvidenceParticipatesAndClearingNeverReusesOldValues() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let original = try #require(r.coordinator.pendingPlan?.recommendations.items.first?.basis)
        let summary = AdviceBasisSummary.text(original, catalog: try MovementCatalog())
        for text in ["1995-4", "女", "168 cm", "64 kg"] { #expect(summary.contains(text)) }
        // 原文：“把体重清空后重新生成…不沿用旧值也不估算；性别选‘不填’…不出现性别”。
        let profile = PersonalProfile(nickname: nil, birthMonth: r.input.profile.birthMonth,
            sex: nil, height: r.input.profile.height, bodyWeight: nil)
        r.coordinator.personalProfileConfirmed(profile)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .outdated)
        let request = try await r.request(1)
        #expect(request.body["bodyWeight"] == nil && request.body["sex"] == nil)
        try await r.succeed(1)
        let current = try #require(r.coordinator.pendingPlan?.recommendations.items.first?.basis)
        let newSummary = AdviceBasisSummary.text(current, catalog: try MovementCatalog())
        #expect(!newSummary.contains("体重") && !newSummary.contains("性别"))
        #expect(Set(r.coordinator.unavailableBodyFields) == ["sex", "bodyWeight"])
    }

    @Test("未取得该同意、或用户未填写其中某项时，按依据不足的既有规则处理", arguments: [false, true])
    func unauthorizedOrEmptyBodyStillAllowsAbilityAdvice(_ authorized: Bool) async throws {
        let consent = AIConsent(courseParsing: true, abilityRecommendations: true, bodyInformation: authorized, providerModelTraining: false)
        let r = try AdviceRig(consent: consent)
        if authorized { r.coordinator.personalProfileConfirmed(Fixture.profile) }
        try r.confirm()
        let request = try await r.request(0)
        #expect(request.body.isEmpty)
        try await r.succeed()
        #expect(r.coordinator.unavailableBodyFields.count == 4)
        #expect(r.coordinator.pendingPlan?.recommendations.items[0].basis.usedMaterials.count == 2)
    }
}

@Suite("T12 AI 关闭重开、编辑与时机边界") @MainActor
struct AdviceTimingBoundaryTests {
    @Test("关闭 AI 后打开历史训练，仍可看到当时的建议与依据；确认新课表或修改能力时不发起新的 AI 请求")
    func disabledKeepsHistoryAndOldOutdatedAdviceWithoutSending() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let old = try #require(r.coordinator.pendingPlan?.recommendations)
        r.coordinator.setEnabled(false)
        r.coordinator.abilitiesConfirmed(try r.changedAbility())
        r.coordinator.retry()
        #expect(r.fake.sentCount == 1)
        #expect(r.coordinator.pendingPlan?.recommendations.items == old.items)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .outdated)
        #expect(!r.coordinator.offersManualRetry)
        var driver = try r.start()
        let record = try r.finish(&driver)
        try r.coordinator.confirm(r.plan(id: PlanID(UUID()), version: PlanVersionID(UUID())), subjects: r.input.subjects)
        #expect(r.coordinator.pendingPlan?.recommendations.items.isEmpty == true)
        #expect(record.startSnapshot.recommendations.items == old.items)
        #expect(record.startSnapshot.recommendations.freshness == .outdated)
        #expect(r.fake.sentCount == 1)
    }

    @Test("课表解析或建议尚未完成时关闭 AI，随后收到结果…也不新增建议；之后重新开启 AI，也不能将这次已失效请求的晚到结果作为新的有效结果使用", arguments: [false, true])
    func disableDiscardsLateAdviceEvenAfterReopening(_ reopenFirst: Bool) async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        r.coordinator.setEnabled(false)
        if reopenFirst { r.coordinator.setEnabled(true); _ = try await r.request(1) }
        r.fake.complete(0, with: .success(try r.output(0, value: 99)))
        await gatewayEventually { r.fake.settledCount == 1 }
        #expect(r.coordinator.pendingPlan?.recommendations.items.isEmpty == true)
        if !reopenFirst { r.coordinator.setEnabled(true) }
        try await r.succeed(1, value: 45)
        #expect(r.coordinator.pendingPlan?.recommendations.items[0].text.contains("45.0") == true)
        #expect(r.fake.sentCount == 2)
    }

    @Test("关闭 AI 时手动确认了一份课表但未开练，重新开启且条件具备后自动生成该课表建议；历史训练的无建议状态保持不变")
    func reopenOnlyGeneratesForCurrentConfirmedPendingPlan() async throws {
        let r = try AdviceRig(enabled: false); try r.confirm()
        var driver = try r.start()
        let history = try r.finish(&driver)
        let frozen = history.startSnapshot
        r.coordinator.setEnabled(true)
        #expect(r.fake.sentCount == 0 && r.coordinator.pendingPlan == nil)
        r.coordinator.setEnabled(false)
        let next = try r.plan(id: PlanID(UUID()), version: PlanVersionID(UUID()))
        try r.coordinator.confirm(next, subjects: r.input.subjects)
        #expect(r.fake.sentCount == 0)
        r.coordinator.setEnabled(true)
        let request = try await r.request(0)
        #expect(request.version == next.version)
        #expect(r.fake.requests.allSatisfy { if case .advice = $0 { true } else { false } })
        try await r.succeed()
        #expect(try roundTrip(history).startSnapshot == frozen)
        #expect(frozen.recommendations.items.isEmpty)
    }

    @Test("重新开启 AI 后，当前已确认且尚未开练的课表缺少建议时…自动生成建议")
    func reopenDoesNotRegenerateExistingAdviceOrClearOutdatedFlag() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        r.coordinator.abilitiesConfirmed(try r.changedAbility()); _ = try await r.request(1)
        let old = try #require(r.coordinator.pendingPlan?.recommendations)
        r.coordinator.setEnabled(false)
        r.coordinator.setEnabled(true)
        r.fake.complete(1, with: .success(try r.output(1, value: 99)))
        await gatewayEventually { r.fake.settledCount == 2 }
        #expect(r.fake.sentCount == 2)
        #expect(r.coordinator.pendingPlan?.recommendations.items == old.items)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .outdated)
    }

    @Test("个人资料不足或推荐失败、没有可用个性化建议时，仍允许开始训练")
    func noCurrentAbilityNeverFallsBackToHistoryOrBodyAlone() async throws {
        let r = try AdviceRig(enabled: false)
        let empty = try AbilityProfile(records: r.input.abilities.records,
            selections: [.init(key: r.input.abilities.records[0].key, current: .cleared)], deletedRecordIDs: [])
        r.coordinator.abilitiesConfirmed(empty)
        try r.confirm(); r.coordinator.setEnabled(true)
        #expect(r.coordinator.pendingPlan?.recommendations.generation == .generating)
        let request = try await r.request(0)
        #expect(request.abilities.isEmpty)
        r.fake.complete(0, with: .success(Data(#"{"version":2,"text":"本次以力量练习为主，目前没有可用个人能力记录，请按教练指导选择重量。"}"#.utf8)))
        await gatewayEventually { r.coordinator.pendingPlan?.recommendations.generation == .completed }
        #expect(r.coordinator.pendingPlan?.recommendations.introduction != nil)
        #expect(r.fake.sentCount == 1)
        var driver = try r.start(); #expect(try r.finish(&driver).startSnapshot.content == r.input.content)
    }

    @Test("未获将相关个人能力发送给 AI 用于推荐的同意时，不发起个人推荐请求")
    func consentAndAISettingCannotBeBypassedByManualRetry() async throws {
        let off = AIConsent(courseParsing: true, abilityRecommendations: false, bodyInformation: true, providerModelTraining: true)
        let r = try AdviceRig(consent: off); try r.confirm()
        r.coordinator.retry(); r.coordinator.abilitiesConfirmed(try r.changedAbility())
        #expect(r.fake.sentCount == 0 && r.coordinator.failure == .consentRequired)
        #expect(!r.coordinator.offersManualRetry)
        r.coordinator.updateConsent(gatewayGrant(), recommendationRevocation: .discardInFlight)
        // 明确的新课表触发，不替未裁决的“单独重新授权”制定自动生成规则。
        try r.coordinator.confirm(r.plan(version: PlanVersionID(UUID())), subjects: r.input.subjects)
        _ = try await r.request(0)
        r.fake.complete(0, with: .failure(.offline))
        await gatewayEventually { r.coordinator.failure == .offline }
        r.coordinator.updateConsent(gatewayGrant(off), recommendationRevocation: .discardInFlight)
        r.coordinator.retry()
        #expect(r.fake.sentCount == 1 && !r.coordinator.offersManualRetry)
        r.coordinator.updateConsent(gatewayGrant(), recommendationRevocation: .discardInFlight)
        r.coordinator.setEnabled(false); r.coordinator.retry()
        #expect(r.fake.sentCount == 1 && !r.coordinator.offersManualRetry)
    }

    @Test("尚未开练，用户将前蹲从 5 组改为 4 组并确认…建议如重新生成，须依据 4 组课表")
    func editedCourseGeneratesFromNewVersionAndRequiresResync() async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        let old = try #require(r.coordinator.pendingPlan)
        let content = TrainingContent(strengthAndSkill: .init(text: "前蹲 4×5，60 kg", unitStatus: .explicitInText),
            wod: Fixture.emptySection, conditioning: Fixture.emptySection)
        // 编辑/取消没有正式确认事件，原待练值与在途请求保持；只有以下确认才生效。
        #expect(r.coordinator.pendingPlan == old)
        let edited = try r.plan(version: PlanVersionID(UUID()), content: content, synced: false)
        let subject = AdviceSubject(id: "squat", part: .strengthAndSkill,
            movement: r.input.subjects[0].movement, original: content.strengthAndSkill.text)
        try r.coordinator.confirm(edited, subjects: [subject])
        let request = try await r.request(1)
        #expect(request.version == edited.version && request.content == content)
        r.fake.complete(0, with: .success(try r.output(0, value: 99)))
        await gatewayEventually { r.fake.settledCount == 1 }
        #expect(r.coordinator.pendingPlan?.recommendations.items.isEmpty == true)
        var driver = SessionDriver(plan: r.coordinator.pendingPlan)
        #expect(throws: SessionRejection.planNotSynced(.notRequested)) { try driver.start() }
        try r.coordinator.updateWatchSync(.failed(.unknown), planID: edited.id, version: edited.version)
        #expect(r.coordinator.pendingPlan?.watchSync == .failed(.unknown))
        try await r.succeed(1)
        #expect(r.coordinator.pendingPlan?.recommendations.items[0].basis.usedMaterials.contains(
            .course(version: edited.version, part: .strengthAndSkill, section: content.strengthAndSkill)) == true)
        try r.coordinator.updateWatchSync(.acknowledged(version: edited.version), planID: edited.id, version: edited.version)
        driver = try r.start()
        #expect(driver.state.snapshot?.content == content)
    }

    @Test("重新录入并确认替换课表后，按新的已确认内容生成建议")
    func replacementDoesNotInheritAdviceOrReceiveOldResult() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        r.coordinator.abilitiesConfirmed(try r.changedAbility()); _ = try await r.request(1)
        let next = try r.plan(id: PlanID(UUID()), version: PlanVersionID(UUID()))
        try r.coordinator.confirm(next, subjects: r.input.subjects)
        _ = try await r.request(2)
        r.fake.complete(1, with: .success(try r.output(1, value: 99)))
        await gatewayEventually { r.fake.settledCount == 2 }
        #expect(r.coordinator.pendingPlan?.recommendations.items.isEmpty == true)
        try await r.succeed(2, value: 45)
        #expect(r.coordinator.pendingPlan?.id == next.id)
        #expect(r.coordinator.pendingPlan?.recommendations.items[0].basis.usedMaterials.contains(
            .course(version: next.version, part: .strengthAndSkill, section: next.content.strengthAndSkill)) == true)
    }

    @Test("尚未开练时，用户确认更新了与当前课表相关的个人能力，自动按新能力刷新个人建议")
    func newerAbilityRequestWinsEvenWhenOldOneFinishesLast() async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        let updated = try r.changedAbility(100)
        r.coordinator.abilitiesConfirmed(updated); _ = try await r.request(1)
        try await r.succeed(1, value: 70)
        let expected = r.coordinator.pendingPlan
        r.fake.complete(0, with: .success(try r.output(0, value: 99)))
        await gatewayEventually { r.fake.settledCount == 2 }
        #expect(r.coordinator.pendingPlan == expected)
        #expect(expected?.recommendations.items[0].basis.usedMaterials.contains(.ability(updated.records[0])) == true)
    }

    @Test("建议依据已确认的课表与相关个人能力生成")
    func irrelevantHistoryNicknameAndDuplicateUpdatesDoNotGenerate() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let old = r.coordinator.pendingPlan
        let original = r.input.abilities.records[0]
        let history = try AbilityRecord(id: AbilityRecordID(UUID()), movement: original.movement,
            performance: original.performance, performedOn: nil, enteredOn: original.enteredOn)
        let unrelated = try AbilityRecord(id: AbilityRecordID(UUID()),
            movement: .init(id: .init(rawValue: "fictional-back-squat"), capability: .strength),
            performance: original.performance, performedOn: nil, enteredOn: original.enteredOn)
        r.coordinator.abilitiesConfirmed(try .init(records: [history, unrelated, original],
            selections: r.input.abilities.selections + [.init(key: unrelated.key, current: .selected(unrelated.id))], deletedRecordIDs: []))
        let p = r.input.profile
        r.coordinator.personalProfileConfirmed(.init(nickname: "虚构昵称", birthMonth: p.birthMonth,
            sex: p.sex, height: p.height, bodyWeight: p.bodyWeight))
        r.coordinator.abilitiesConfirmed(r.input.abilities)
        try r.confirm()
        #expect(r.coordinator.pendingPlan == old && r.fake.sentCount == 1)
    }

    @Test("模型输出不符合规则时，按建议生成失败或对应项资料不足处理")
    func invalidResponsePreservesOldOutdatedAdviceAndNeverRetries() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let old = try #require(r.coordinator.pendingPlan?.recommendations.items)
        r.coordinator.abilitiesConfirmed(try r.changedAbility()); _ = try await r.request(1)
        r.fake.complete(1, with: .success(Data("{\"unsafe\":true}".utf8)))
        await gatewayEventually { r.coordinator.failure == .invalidResponse }
        #expect(r.coordinator.pendingPlan?.recommendations.items == old)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .outdated)
        #expect(r.fake.sentCount == 2 && r.coordinator.offersManualRetry)
    }

    @Test("资料是否充分须结合该项建议所需的已确认能力与课表信息判断；不能仅因存在一条能力记录就认定足够")
    func modelMayReportInsufficientDespiteHavingAnAbility() async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        let output: [String: Any] = ["version": 1, "items": [["subjectID": "squat", "status": "insufficient",
            "action": NSNull(), "value": NSNull(), "unit": NSNull(), "abilityID": NSNull(),
            "basisIDs": [], "reason": "insufficientEvidence"]]]
        r.fake.complete(0, with: .success(try aiJSON(output)))
        await gatewayEventually { r.coordinator.pendingPlan?.recommendations.generation == .insufficientInformation }
        #expect(r.coordinator.pendingPlan?.recommendations.items.isEmpty == true)
        #expect(r.coordinator.pendingPlan?.content == r.input.content)
        #expect(r.coordinator.pendingPlan?.recommendations.insufficient.first?.reason == "本项目依据不足，保留场馆原要求")
        #expect(r.fake.sentCount == 1)
    }

    @Test("不能把旧课表标成最新版已同步")
    func staleSyncAndWrongStartCannotConsumeCurrentPreparation() async throws {
        let r = try AdviceRig(); try r.confirm(); try await r.succeed()
        let old = r.coordinator.pendingPlan
        #expect(throws: (any Error).self) {
            try r.coordinator.updateWatchSync(.acknowledged(version: PlanVersionID(UUID())),
                planID: Fixture.planID, version: r.input.version)
        }
        #expect(throws: (any Error).self) {
            try r.coordinator.trainingDidStart(.init(planID: Fixture.planID, planVersion: PlanVersionID(UUID()),
                enteredOn: Fixture.day, content: r.input.content, recommendations: old!.recommendations))
        }
        let changed = TrainingContent(strengthAndSkill: .init(text: "不同内容", unitStatus: .notApplicable),
            wod: Fixture.emptySection, conditioning: Fixture.emptySection)
        #expect(throws: (any Error).self) {
            try r.coordinator.confirm(r.plan(content: changed), subjects: r.input.subjects)
        }
        #expect(r.coordinator.pendingPlan == old && r.fake.sentCount == 1)
    }
}


extension AdviceCoordinatorTests {
    @Test func asynchronousAdviceForDifferentContentIsRejectedAndLogged() async throws {
        let diagnostics = AIDiagnosticsLogger()
        let r = try AdviceRig(diagnostics: diagnostics)
        try r.confirm()
        _ = try await r.request(0)
        let changed = TrainingContent(strengthAndSkill: .init(text: "另一份待练课表", unitStatus: .notApplicable),
            wod: Fixture.emptySection, conditioning: Fixture.emptySection)
        r.coordinator.applySavedSessionCue(try r.plan(content: changed))
        r.fake.complete(0, with: .success(try r.output(0)))
        await gatewayEventually { r.coordinator.failure != nil }
        #expect(r.coordinator.failure?.diagnosticCode == .advSync)
        #expect(r.coordinator.pendingPlan?.content == changed)
        #expect(r.coordinator.pendingPlan?.recommendations.hasAdvice == false)
        #expect(diagnostics.recentEvents().map(\.code) == [.advSync])
    }

    @Test func restoredInvalidResponseCanBeRetriedWithoutAutomaticUpload() async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        r.fake.complete(0, with: .success(Data("{}".utf8)))
        await gatewayEventually { r.coordinator.failure == .invalidResponse }
        let saved = try #require(r.coordinator.pendingPlan)
        let persisted = try JSONDecoder().decode(ConfirmedPlan.self, from: JSONEncoder().encode(saved))
        let restored = AdviceCoordinator(gateway: r.fake.gateway, grant: gatewayGrant(),
            recommendationRevocation: .discardInFlight, abilities: r.input.abilities, profile: r.input.profile)
        restored.restore(persisted, subjects: r.input.subjects)
        #expect(restored.failure?.diagnosticCode == .jsonKeys)
        #expect(restored.offersManualRetry)
        #expect(r.fake.sentCount == 1)
        restored.retry()
        _ = try await r.request(1)
    }
}


extension AdviceCoordinatorTests {
    @Test func paragraphSurvivesFailurePersistenceAndStartFreeze() async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        let paragraph = "今天关注动作质量，按课表安排组间休息。"
        r.fake.complete(0, with: .success(try aiJSON(["version":2,"text":paragraph])))
        await gatewayEventually { r.coordinator.pendingPlan?.recommendations.generation == .completed }
        let saved = try #require(r.coordinator.pendingPlan)
        let decoded = try JSONDecoder().decode(ConfirmedPlan.self, from: JSONEncoder().encode(saved))
        #expect(decoded.recommendations.introduction == paragraph)
        r.coordinator.setEnabled(false); r.coordinator.setEnabled(true)
        #expect(r.fake.sentCount == 1) // 已有文字不能当作空建议重复生成。
        r.coordinator.abilitiesConfirmed(try r.changedAbility()); _ = try await r.request(1)
        r.fake.complete(1, with: .failure(.offline))
        await gatewayEventually { r.coordinator.failure == .offline }
        #expect(r.coordinator.pendingPlan?.recommendations.introduction == paragraph)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .outdated)
        var driver = try r.start()
        #expect(try r.finish(&driver).startSnapshot.recommendations.introduction == paragraph)
    }
    @Test func partTextsSurviveFailurePersistenceAndStartFreeze() async throws {
        let r = try AdviceRig(); try r.confirm(); _ = try await r.request(0)
        let paragraph = "今天关注动作质量，按课表安排组间休息。"
        r.fake.complete(0, with: .success(try aiJSON(["version":3,"parts":["strengthAndSkill":paragraph]])))
        await gatewayEventually { r.coordinator.pendingPlan?.recommendations.generation == .completed }
        let saved = try #require(r.coordinator.pendingPlan)
        let decoded = try JSONDecoder().decode(ConfirmedPlan.self, from: JSONEncoder().encode(saved))
        #expect(decoded.recommendations.partTexts?[.strengthAndSkill] == paragraph)
        r.coordinator.setEnabled(false); r.coordinator.setEnabled(true)
        #expect(r.fake.sentCount == 1) // 已有文字不能当作空建议重复生成。
        r.coordinator.abilitiesConfirmed(try r.changedAbility()); _ = try await r.request(1)
        r.fake.complete(1, with: .failure(.offline))
        await gatewayEventually { r.coordinator.failure == .offline }
        #expect(r.coordinator.pendingPlan?.recommendations.partTexts?[.strengthAndSkill] == paragraph)
        #expect(r.coordinator.pendingPlan?.recommendations.freshness == .outdated)
        var driver = try r.start()
        #expect(try r.finish(&driver).startSnapshot.recommendations.partTexts?[.strengthAndSkill] == paragraph)
    }
    @Test func noMovementLinksStillAllowsGeneralParagraphWithoutUnrelatedAbilities() async throws {
        let r = try AdviceRig()
        try r.coordinator.confirm(r.plan(), subjects: [])
        let request = try await r.request(0)
        #expect(request.abilities.isEmpty && request.subjects.isEmpty)
        r.fake.complete(0, with: .success(Data(#"{"version":2,"text":"先阅读课表并核对动作，缺少相关能力记录时以教练指导为准。"}"#.utf8)))
        await gatewayEventually { r.coordinator.pendingPlan?.recommendations.generation == .completed }
        #expect(r.coordinator.pendingPlan?.recommendations.hasAdvice == true)
    }
}
