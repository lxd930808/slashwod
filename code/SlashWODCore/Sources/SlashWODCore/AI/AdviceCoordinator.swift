import Foundation

/// T12 只管理一份已确认待练内容。历史/训练中的建议只读 T02 开练快照，本类型不持有其引用。
/// 所有事件和网关交付在 MainActor 同步处理；没有网络恢复监听、定时器或自动重试队列。
@MainActor public final class AdviceCoordinator {
    public private(set) var pendingPlan: ConfirmedPlan?
    public private(set) var failure: AIGatewayFailure?
    public private(set) var unavailableBodyFields: [String] = []
    public var needsSubjectReview: Bool { pendingPlan != nil && subjects.isEmpty }
    public var offersManualRetry: Bool {
        pendingPlan != nil && gateway.isEnabled && grant.consent.abilityRecommendations
            && failure?.offersManualRetry == true
    }

    /// 本机只读规则，用于缺少当前云端建议的部分。未确认档位的历史记录不参加。
    public func localSkillGuidance(for plan: ConfirmedPlan) -> [String] {
        let selected = Set(abilities.selections.compactMap { selection -> AbilityRecordID? in
            guard case .selected(let id) = selection.current else { return nil }
            return id
        })
        let skills = Dictionary(uniqueKeysWithValues: abilities.records.compactMap { record -> (MovementID, SkillPerformance)? in
            guard selected.contains(record.id), case .skill(let skill) = record.performance, skill.tier != nil else { return nil }
            return (record.movement.id, skill)
        })
        var seen: [TrainingPart: Set<MovementID>] = [:]
        return plan.subjects.compactMap { subject in
            if plan.recommendations.freshness == .current,
               plan.recommendations.partTexts?[subject.part] != nil
                || plan.recommendations.items.contains(where: { $0.part == subject.part }) { return nil }
            guard let skill = skills[subject.movement], let tier = skill.tier,
                  seen[subject.part, default: []].insert(subject.movement).inserted else { return nil }
            return "\(subject.original) · \(tier.code) \(tier.advicePreview(maxUnbroken: skill.maxUnbroken))"
        }
    }

    private let gateway: any AIGateway
    private let diagnostics: AIDiagnosticsLogger
    private var grant: AIConsentGrant
    private var abilities: AbilityProfile
    private var profile: PersonalProfile
    private var subjects: [AdviceSubject] = []
    private var attempt: UUID?
    private var requestID: AIRequestID?

    /// 使用应用的同一授权来源；P-05 在途撤权策略必须由调用方显式指定，无产品默认值。
    public init(gateway: any AIGateway, grant: AIConsentGrant,
                recommendationRevocation: AIRecommendationRevocationHandling,
                abilities: AbilityProfile, profile: PersonalProfile, diagnostics: AIDiagnosticsLogger = .shared) {
        self.gateway = gateway; self.grant = grant
        self.diagnostics = diagnostics
        self.abilities = abilities; self.profile = profile
        gateway.updateConsent(grant, recommendationRevocation: recommendationRevocation)
    }

    /// 仅在用户确认新课表/确认编辑/确认替换时调用。编辑草稿、取消编辑、同步回执不能调用此入口。
    /// 同一确认重复交付不再次请求；不同内容必须有新版本。新课表不继承旧课表建议。
    public func confirm(_ plan: ConfirmedPlan, subjects: [AdviceSubject]) throws {
        if let current = pendingPlan, current.id == plan.id, current.version == plan.version {
            guard current.content == plan.content, self.subjects == subjects else {
                throw ContractError.invalidValue("changed course requires a new plan version")
            }
            return
        }
        invalidateAttempt()
        self.subjects = subjects
        pendingPlan = plan
        failure = nil
        unavailableBodyFields = []
        setRecommendations(RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested))
        generate()
    }

    /// 恢复已保存内容不是重新确认，不清空旧建议、不自动发请求。
    /// v1 备份没有经用户核对的动作关联；缺少关联时保留建议并提示重新核对，不能猜动作。
    public func restore(_ plan: ConfirmedPlan, subjects: [AdviceSubject]) {
        invalidateAttempt()
        pendingPlan = plan
        self.subjects = subjects
        failure = nil
        if case .failed(.explained(let message)) = plan.recommendations.generation {
            failure = AIGatewayFailure.retryableMatch(forDisplayMessage: message)
        }
        unavailableBodyFields = []
    }

    /// 导入只接回已存资料，供之后的请求使用；不将导入误当用户确认刷新事件。
    public func restoreSavedInputs(abilities: AbilityProfile, profile: PersonalProfile) {
        self.abilities = abilities
        self.profile = profile
    }

    func applySavedSessionCue(_ plan: ConfirmedPlan) {
        guard pendingPlan?.id == plan.id, pendingPlan?.version == plan.version else { return }
        pendingPlan = plan
    }

    /// 只替换同步事实，不触发建议；调用方仍须使用 T06 的真实回执，不推断设备已同步。
    public func updateWatchSync(_ status: PlanSyncStatus, planID: PlanID, version: PlanVersionID) throws {
        guard let plan = pendingPlan, plan.id == planID, plan.version == version else {
            throw ContractError.invalidValue("sync belongs to another pending plan")
        }
        pendingPlan = try plan.withSyncStatus(status)
    }

    /// 确认当前能力发生相关变化才刷新；无关动作、仅历史改变、重排和重复事件不触发请求。
    public func abilitiesConfirmed(_ newValue: AbilityProfile) {
        let old = relevantAbilities(abilities)
        abilities = newValue
        guard old != relevantAbilities(newValue), pendingPlan != nil else { return }
        basisChanged()
    }

    /// 四个身体字段按已确认的同类刷新规则处理；昵称及未授权身体资料不触发推荐。
    public func personalProfileConfirmed(_ newValue: PersonalProfile) {
        let changed = profile.birthMonth != newValue.birthMonth || profile.sex != newValue.sex
            || profile.height != newValue.height || profile.bodyWeight != newValue.bodyWeight
        profile = newValue
        guard changed, grant.consent.bodyInformation, pendingPlan != nil else { return }
        basisChanged()
    }

    public func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling) {
        let revoked = self.grant.consent.abilityRecommendations && !grant.consent.abilityRecommendations
        let trainingRevoked = self.grant.consent.providerModelTraining && !grant.consent.providerModelTraining
        self.grant = grant
        gateway.updateConsent(grant, recommendationRevocation: recommendationRevocation)
        if trainingRevoked {
            stopAttempt(reason: .serviceUseNotAllowed)
        } else if revoked && recommendationRevocation == .discardInFlight {
            stopAttempt(reason: .consentRequired)
        }
        // 单独授权变更后的旧建议处置/自动生成尚无裁决；不等同于关闭、重开总开关。
    }

    public func setEnabled(_ enabled: Bool) {
        let wasEnabled = gateway.isEnabled
        gateway.setEnabled(enabled)
        if !enabled {
            stopAttempt(reason: .disabled)
        } else if !wasEnabled, let plan = pendingPlan, !plan.recommendations.hasAdvice {
            generate() // 新事件、新身份，只补当前缺少建议的正式待练课表。
        }
    }

    /// 只由用户明确点击触发；使用调用时的当前课表/资料，重新经过 T09 全部门禁。
    public func retry() {
        guard offersManualRetry else { return }
        generate()
    }

    /// 在 T03/T07 确认实际开始后，同步交入其权威值快照；不能在点击开始或启动失败时调用。
    /// 与本机开始事务之间不得 await；跨设备用 Watch 的实际快照，不用后来生成的手机值重建。
    /// 本层只移出匹配的待练槽，不另存一份可变的“本次建议”，也不修改传入快照。
    public func trainingDidStart(_ snapshot: TrainingStartSnapshot) throws {
        guard let plan = pendingPlan, plan.id == snapshot.planID, plan.version == snapshot.planVersion,
              plan.content == snapshot.content else {
            throw ContractError.invalidValue("start belongs to another pending plan")
        }
        clearPending()
    }

    /// 将当前待练移回排期或清空今日槽时调用；取消在途请求，避免晚到结果写回。
    public func clearPending() {
        invalidateAttempt()
        pendingPlan = nil
        subjects = []
        failure = nil
        unavailableBodyFields = []
    }

    private func relevantAbilities(_ value: AbilityProfile) -> [AbilityRecordID: AbilityRecord] {
        let movements = Set(subjects.map(\.movement))
        let ids = Set(value.selections.compactMap { selection -> AbilityRecordID? in
            guard case .selected(let id) = selection.current else { return nil }; return id
        })
        return Dictionary(uniqueKeysWithValues: value.records.filter {
            ids.contains($0.id) && movements.contains($0.movement.id)
        }.map { ($0.id, $0) })
    }

    private func basisChanged() {
        guard let old = pendingPlan?.recommendations else { return }
        setRecommendations(RecommendationSet(items: old.items, insufficient: old.insufficient,
            freshness: .outdated, generation: old.generation, introduction: old.introduction, partTexts: old.partTexts))
        generate()
    }

    private func generate() {
        guard let plan = pendingPlan else { return }
        invalidateAttempt()
        failure = nil
        let context = AIRequestDiagnostics(.advice)
        guard gateway.isEnabled else { finishLocalFailure(.disabled, context: context); return }
        guard grant.consent.abilityRecommendations else { finishLocalFailure(.consentRequired, context: context); return }
        let input = AIAdviceInput(version: plan.version, content: plan.content, subjects: subjects,
            abilities: abilities, profile: profile)
        // 复用 T09/T10 的输入白名单；只判断有无候选依据，充分性仍由模型与 AdviceValidator 判定。
        let request: AdviceRequest
        do { request = try input.authorizedRequest(consent: grant.consent) }
        catch { finishLocalFailure(.invalidInput, context: context); return }
        unavailableBodyFields = request.unavailableBodyFields
        let token = UUID()
        attempt = token
        setGeneration(.generating)
        let id = gateway.recommend(input) { [weak self] result in
            guard let self, self.attempt == token, let current = self.pendingPlan,
                  current.id == plan.id, current.version == plan.version, self.gateway.isEnabled else { return }
            self.attempt = nil
            self.requestID = nil
            switch result {
            case .success(let value):
                guard value.originalContent == current.content else {
                    self.finishLocalFailure(.invalidResponse(.advSync), context: AIRequestDiagnostics.current ?? context); return
                }
                self.setRecommendations(value.recommendations)
                self.unavailableBodyFields = value.unavailableBodyFields
                self.failure = nil
            case .failure(let failure): self.finishFailure(failure)
            }
        }
        // 协议允许同步失败回调，不能把已完成的请求重新登记为在途。
        if attempt == token { requestID = id }
    }

    private func finishLocalFailure(_ reason: AIGatewayFailure, context: AIRequestDiagnostics) {
        let failure = reason.withDefaultDiagnostic()
        diagnostics.record(failure, context: context)
        finishFailure(failure)
    }

    private func finishFailure(_ reason: AIGatewayFailure) {
        failure = reason
        if reason == .insufficientInformation, let old = pendingPlan?.recommendations {
            setRecommendations(RecommendationSet(items: old.items,
                insufficient: subjects.map { InsufficientRecommendation(part: $0.part, subject: $0.original,
                    reason: "相关能力资料不足，保留场馆原要求") },
                freshness: old.freshness, generation: .insufficientInformation, introduction: old.introduction, partTexts: old.partTexts))
        } else {
            setGeneration(.failed(.explained(reason.message)))
        }
    }

    private func stopAttempt(reason: AIGatewayFailure) {
        let wasGenerating = attempt != nil
        invalidateAttempt()
        if wasGenerating { finishFailure(reason.withDefaultDiagnostic()) }
    }

    private func invalidateAttempt() {
        attempt = nil
        if let id = requestID { gateway.cancel(id) }
        requestID = nil
    }

    private func setGeneration(_ generation: RecommendationGeneration) {
        guard let old = pendingPlan?.recommendations else { return }
        setRecommendations(RecommendationSet(items: old.items, insufficient: old.insufficient,
            freshness: old.freshness, generation: generation, introduction: old.introduction, partTexts: old.partTexts))
    }

    private func setRecommendations(_ value: RecommendationSet) {
        guard let plan = pendingPlan else { return }
        // 唯一可抛错约束是同步回执版本；这里完整保留已验证 plan 的身份与同步值。
        pendingPlan = try! plan.withSyncStatus(plan.watchSync, recommendations: value)
    }
}
