import Foundation
import SwiftUI
import Testing
import SlashWODCore
import SlashWODUI

@Suite("T19 五项已裁决流程") @MainActor
struct T19FlowTests {
    private var code: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
    private func source(_ file: String) throws -> String {
        try String(contentsOf: code.appendingPathComponent(file), encoding: .utf8)
    }

    @Test("052 两个授权按钮直连原保存入口，成功后返回、失败留页")
    func consentButtonsUseExistingSaveAndFailurePath() throws {
        let consent = try source("SlashWOD/Flows/AIConsentView.swift")
        #expect(consent.contains("Button(\"同意\") { save(true) }"))
        #expect(consent.contains("Button(\"不同意\") { save(false) }"))
        #expect(consent.contains("DesignButtonStyle(primary: purpose != .providerModelTraining)"))
        #expect(consent.contains("DesignButtonStyle(primary: purpose == .providerModelTraining)"))
        #expect(consent.contains("try model.setConsent(purpose, to: value)\n            dismiss(); completed?(value)"))
        #expect(consent.contains("catch { failure = \"选择未能保存，请重试。\" }"))
        #expect(consent.contains("if let failure { ReviewNotice(failure) }"))
        // 066 为恢复数据单独提供默认关闭的开关；052 的其他用途仍直接用两个按钮保存。
        let recoveryStart = try #require(consent.range(of: "if purpose == .recoveryWording {"))
        let recoveryEnd = try #require(consent.range(of: "Divider()", range: recoveryStart.upperBound..<consent.endIndex))
        let recoveryControls = String(consent[recoveryStart.lowerBound..<recoveryEnd.upperBound])
        #expect(recoveryControls.contains("Toggle(\"上传恢复数据用于 AI 建议\", isOn: $recoveryChoice)"))
        #expect(consent.contains("@State private var recoveryChoice = false"))
        let otherControls = consent.replacingOccurrences(of: recoveryControls, with: "")
        #expect(!otherControls.contains("Toggle(") && !consent.contains("完成选择"))
        for file in ["SlashWOD/Settings/SettingsView.swift", "SlashWOD/Flows/AIConsentView.swift",
                     "SlashWODCore/Sources/SlashWODUI/Review/AbilityTextParsingView.swift"] {
            #expect(try source(file).contains("AIDataDisclosureView()"))
        }
    }

    @Test("D03/D04 分类覆盖全部128条，别名搜索与含糊候选不默认首项")
    func movementCategoriesAliasesAndExplicitSelection() throws {
        let catalog = try MovementCatalog()
        var browse = MovementBrowse(catalog: catalog)
        #expect(browse.candidates.count == 128 && browse.selected == nil)
        var all = Set<MovementID>()
        for category in [MovementBrowseCategory.strength, .skill, .aerobic] {
            browse.category = category
            #expect(!browse.candidates.isEmpty)
            all.formUnion(browse.candidates.map(\.id))
        }
        #expect(all.count == 128)
        browse.category = .all
        for query in ["双力臂", "HSPU", "TTB", "C2B"] {
            browse.query = query
            #expect(browse.candidates.count > 1)
            #expect(browse.selected == nil)
            let explicit = try #require(browse.candidates.last)
            browse.choose(explicit.id)
            #expect(browse.selected == explicit)
            browse.query = query
            #expect(browse.selected == nil)
        }
        browse.query = "实力引体"
        #expect(browse.candidates.map(\.sourceNumber) == ["CF-108"])
        browse.query = "strict pull-up"
        #expect(browse.candidates.contains { $0.sourceNumber == "CF-108" })
        browse.query = "不存在的测试动作"
        browse.choose(catalog.movements[0].id)
        #expect(browse.candidates.isEmpty && browse.selected == nil)
    }

    @Test("D04 选择器无自建入口，完整身份常显，三处入口复用内置选择器")
    func movementUIHasNoCreationAndKeepsVariantsVisible() throws {
        let selector = try source("SlashWODCore/Sources/SlashWODUI/Review/MovementSelectionView.swift")
        for required in ["movement.chineseName", "movement.englishName", "movement.variantNotes", "movement.category", "MovementBrowseCategory.allCases", "browse.candidates", "搜索中英文名或别名"] {
            #expect(selector.contains(required))
        }
        for forbidden in ["TextField(", "新建动作", "创建动作", "添加动作", "candidates.first!", "selected = candidates.first"] {
            #expect(!selector.contains(forbidden))
        }
        for file in ["SlashWOD/Flows/ManualAbilityView.swift", "SlashWOD/Capture/CaptureReviewView.swift", "SlashWODCore/Sources/SlashWODUI/Review/AbilityTextReviewView.swift"] {
            #expect(try source(file).contains("MovementSelectionView(catalog:"))
        }
        #expect(try source("SlashWODCore/Sources/SlashWODUI/Review/AbilityCandidateForm.swift").contains("MovementIdentityView(movement)"))
    }

    @Test("D05 删除确认含联动说明且只有明确状态可报告健康已删除")
    func deletionCopySeparatesConfirmedResults() throws {
        #expect(TrainingDeletionText.confirmation.contains("同时删除健康训练条目"))
        #expect(TrainingDeletionText.confirmation.contains("能力保留"))
        #expect(try source("SlashWODCore/Sources/SlashWODUI/Review/TrainingDetailView.swift").contains("Text(TrainingDeletionText.confirmation)"))
        #expect(TrainingDeletionText.healthResult(.deleted).contains("已确认删除"))
        #expect(TrainingDeletionText.healthResult(.notApplicable).contains("无对应"))
        for status in [HealthDeletionStatus.awaitingConfirmation(workout: nil), .retryPending(workout: nil, failure: .unknown)] {
            #expect(!TrainingDeletionText.healthResult(status).contains("已确认删除"))
        }
        let settings = try source("SlashWOD/Settings/SettingsView.swift")
        #expect(settings.contains("NavigationLink {\n                        HealthDeletionQueueView(services: services)"))
        #expect(settings.contains("Text(\"健康删除待处理\")"))
        #expect(settings.contains("if !services.health.pendingDeletions.isEmpty"))
        #expect(try source("SlashWOD/Flows/HealthDeletionViews.swift").contains("NavigationLink(\"处理健康删除\")"))
        #expect(try source("SlashWOD/Flows/HealthDeletionViews.swift").contains("services.health.retryDeletion(deleted.id)"))
    }

    @Test("D07 导出未确认写出不报成功，失败与取消不沿用上次成功")
    func exportRequiresSystemWriteConfirmation() throws {
        let url = URL(fileURLWithPath: "/private/tmp/fictional-backup.json")
        var progress = BackupExportProgress()
        #expect(progress.state == .idle)
        progress.completed(.success(url))
        #expect(progress.state == .idle)
        progress.prepared()
        #expect(progress.state == .choosingDestination)
        progress.cancelled()
        #expect(progress.state == .idle)
        progress.completed(.success(url))
        #expect(progress.state == .idle)
        progress.prepared(); progress.completed(.failure(CocoaError(.fileWriteNoPermission)))
        #expect(progress.state == .failed)
        progress.prepared(); progress.completed(.success(url))
        #expect(progress.state == .saved(url))
        progress.prepared()
        #expect(progress.state == .choosingDestination)
        progress.completed(.failure(CocoaError(.userCancelled)))
        #expect(progress.state == .idle)
        let ui = try source("SlashWOD/Settings/SettingsView.swift")
        #expect(ui.contains(".fileExporter("))
        #expect(ui.contains("exportProgress.completed(result)"))
        #expect(ui.contains("case .saved(let url): exportResult = ExportResultRoute(url: url)"))
        #expect(ui.contains("onCancellation: { exportProgress.cancelled()"))
        #expect(!ui.contains("ShareLink("))
    }

    @Test("D08 独立导入结果页逐项呈现，成功落盘后才导航")
    func importHasIndependentResultDestination() throws {
        let settings = try source("SlashWOD/Settings/SettingsView.swift")
        #expect(settings.contains(".navigationDestination(item: $importResult)"))
        #expect(settings.contains("try model.importBackup(bytes)\n                    importResult ="))
        let result = try source("SlashWOD/Flows/BackupResultViews.swift")
        #expect(result.contains("result.notices.dropFirst(2).enumerated()"))
        #expect(result.contains("navigationTitle(\"导入已完成\")"))
    }

    @Test("D09/D10 年月无默认且不含日，完整才可使用，清空只改资料草稿")
    func birthMonthEmptySelectionAndDraftOnlySave() throws {
        var selection = BirthMonthSelection(nil)
        #expect(selection.year == nil && selection.month == nil && selection.value == nil)
        selection.year = 1990
        #expect(selection.value == nil && selection.draftText == nil)
        selection.month = 4
        #expect(selection.draftText == "1990-04")
        let old = PersonalProfile(nickname: nil, birthMonth: try YearMonth(year: 1989, month: 9), sex: nil, height: nil, bodyWeight: nil)
        var draft = try PersonalProfileDraft(profile: old, preferences: .init(weightUnit: .kg))
        draft.birthMonth = selection.draftText!
        #expect(draft.original == old) // 内层确认尚未保存。
        draft.birthMonth = ""
        #expect(draft.original.birthMonth == old.birthMonth)
        #expect(try draft.confirmed().birthMonth == nil)
        let reopened = BirthMonthSelection(old.birthMonth)
        #expect(reopened.year == 1989 && reopened.month == 9)
        let encoded = String(decoding: try JSONEncoder().encode(selection.value!), as: UTF8.self)
        #expect(!encoded.contains("day"))
        let picker = try source("SlashWOD/Flows/BirthMonthPickerView.swift")
        #expect(!picker.contains("DatePicker(") && !picker.contains("saveProfile(") && !picker.contains("setConsent("))
        #expect(picker.contains("Button(\"不填\") { use(\"\"); dismiss() }"))
        #expect(picker.contains("Button(\"取消\") { dismiss() }"))
        #expect(picker.contains(".disabled(selection.value == nil)"))
        let outer = try source("SlashWOD/Settings/ProfileInfoView.swift")
        #expect(outer.contains("Button(\"完成\")") && outer.contains("saveProfile(draft.confirmed(), expecting: draft.original)"))
    }

    @Test("D01/D02 首启不请求权限，拒绝后只指向系统设置，模型训练仅设置入口")
    func permissionAndConsentNavigationStructure() throws {
        let permission = try source("SlashWOD/Flows/PermissionViews.swift")
        let welcome = try #require(permission.components(separatedBy: "struct SystemSettingsLink:").first)
        #expect(!welcome.contains("requestAccess") && !welcome.contains("requestAuthorization") && !welcome.contains("setConsent"))
        #expect(permission.contains("if status == .notDetermined"))
        #expect(permission.contains("UIApplication.openSettingsURLString"))
        #expect(!permission.contains("再次请求"))
        let watch = try source("SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutView.swift")
        #expect(watch.contains("if presentation.controller?.authorization == .workoutWriteNotDetermined"))
        #expect(watch.contains("if presentation.controller?.authorization == .available { start() }"))
        let controller = try source("SlashWODCore/Sources/SlashWODWorkout/WorkoutController.swift")
        #expect(controller.contains("guard current == .workoutWriteNotDetermined else { return current }"))
        let capture = try source("SlashWOD/Capture/CaptureFlowView.swift")
        #expect(capture.contains("consentPurpose = .courseParsing"))
        #expect(capture.contains("settings.needsExplanation(.abilityRecommendations)"))
        #expect(!capture.contains("providerModelTraining"))
        let settings = try source("SlashWOD/Settings/SettingsView.swift")
        for purpose in AIConsentPurpose.allCases { #expect(settings.contains("ConsentChoiceLink(purpose: .\(purpose.rawValue)")) }
        let consent = try source("SlashWOD/Flows/AIConsentView.swift")
        #expect(consent.contains("留存期限尚未查明；撤回不会删除已发送的数据。"))
        #expect(consent.contains("try model.setConsent(purpose, to: value)"))
    }
}

@MainActor struct GapsAppWiringTests {
    private func source(_ file: String) throws -> String {
        let code = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: code.appendingPathComponent(file), encoding: .utf8)
    }
    @Test("G02 App 配置镜像且训练页无阶段切换按钮或命令")
    func phonePageHasNoStageSwitchEntry() throws {
        let page = try source("SlashWODCore/Sources/SlashWODUI/Watch/PhoneLiveWorkoutView.swift")
        #expect(page.contains("ForEach(model.controls"))
        for forbidden in [".advance(", ".advanceTo(", ".switchPart", ".undo", "WatchWorkoutCommand", "Button(\"切换", "Button(\"跳过"] {
            #expect(!page.contains(forbidden))
        }
        #expect(try source("SlashWOD/Capture/CaptureServices.swift").contains("workoutMirror.configure(coordinator:"))
        #expect(try source("SlashWOD/Capture/CaptureEntryView.swift").contains("PhoneLiveWorkoutView(model: liveWorkout)"))
    }
    @Test("G03/G04/G07 维护、持久待处理与健康增量均接实际 App 入口")
    func maintenanceDeferredAndHealthEntrypointsAreWired() throws {
        #expect(try source("SlashWOD/SlashWODApp.swift").contains("AbilityProfileView(services:"))
        #expect(try source("SlashWOD/Settings/AbilityProfileView.swift").contains("AbilityMaintenanceView(services:"))
        let ability = try source("SlashWOD/Flows/AbilityMaintenanceView.swift")
        for operation in [".correct(recordID:", ".delete(recordID:", ".confirmCurrent(recordID:"] { #expect(ability.contains(operation)) }
        let watch = try source("SlashWODWatch/SlashWODWatchApp.swift")
        #expect(watch.contains("deferSave: workout.deferLocalSave"))
        #expect(watch.contains("ForEach(workout.pendingSaves"))
        #expect(watch.contains("workout.retryPendingSave(record.id)"))
        #expect(try source("SlashWOD/Capture/CaptureServices.swift").contains("transport.receiveHealthUpdate ="))
        #expect(try source("SlashWODWatch/WatchWorkoutRuntime.swift").contains("healthDelivery?.retain(record)"))
    }
}
