import Foundation
import SwiftUI
import Testing
import SlashWODCore
import SlashWODUI

@Suite("T19 动作检索、删除状态、备份导出与出生年月逻辑") @MainActor
struct T19FlowTests {
    @Test("分类覆盖全部内置动作，别名搜索与含糊候选不默认首项")
    func movementCategoriesAliasesAndExplicitSelection() throws {
        let catalog = try MovementCatalog()
        var browse = MovementBrowse(catalog: catalog)
        #expect(browse.candidates.count >= 128 && browse.selected == nil)
        var all = Set<MovementID>()
        for category in [MovementBrowseCategory.strength, .skill, .aerobic] {
            browse.category = category
            #expect(!browse.candidates.isEmpty)
            all.formUnion(browse.candidates.map(\.id))
        }
        #expect(all.count == catalog.movements.count)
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

    @Test("只有明确状态可报告健康已删除")
    func deletionCopySeparatesConfirmedResults() {
        #expect(TrainingDeletionText.healthResult(.deleted).contains("已确认删除"))
        #expect(TrainingDeletionText.healthResult(.notApplicable).contains("无对应"))
        for status in [HealthDeletionStatus.awaitingConfirmation(workout: nil), .retryPending(workout: nil, failure: .unknown)] {
            #expect(!TrainingDeletionText.healthResult(status).contains("已确认删除"))
        }
    }

    @Test("导出未确认写出不报成功，失败与取消不沿用上次成功")
    func exportRequiresSystemWriteConfirmation() {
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
    }

    @Test("年月无默认且不含日，完整才可使用，清空只改资料草稿")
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
        #expect(draft.original == old)
        draft.birthMonth = ""
        #expect(draft.original.birthMonth == old.birthMonth)
        #expect(try draft.confirmed().birthMonth == nil)
        let reopened = BirthMonthSelection(old.birthMonth)
        #expect(reopened.year == 1989 && reopened.month == 9)
        let encoded = String(decoding: try JSONEncoder().encode(selection.value!), as: UTF8.self)
        #expect(!encoded.contains("day"))
    }
}
