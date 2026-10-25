import Foundation
import SlashWODCore
@testable import SlashWODUI
import SwiftUI
import Testing

@Suite("056 相对容量展示") @MainActor struct RelativeVolumeViewTests {
    @Test("详情核对与月度卡片深浅色、辅助字号下完整渲染", arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility3])
    func renders(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let catalog = try MovementCatalog()
        let movement = try #require(catalog.movements.first { $0.chineseName == "后蹲" })
        let entry = try StrengthLogEntry(movement: movement.id, weight: Weight(value: 80, unit: .kg), repetitions: RepetitionCount(5), sets: 5)
        let reference = try OneRepMaxReference(movement: movement.id, weight: Weight(value: 100, unit: .kg), source: .recorded(AbilityRecordID(UUID())))
        let log = try StrengthLog(entries: [entry], references: [reference], confirmedAt: ReviewFixture.start)
        let record = try ReviewFixture.record().deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(log))
        let parts = ReviewFixture.calendar.dateComponents([.year, .month], from: record.startedAt)
        let month = try YearMonth(year: parts.year!, month: parts.month!)
        let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 16) {
            ReviewCard { StrengthVolumeSummary(log: log, catalog: catalog) }
            RelativeVolumeStatisticsCard(records: [record], month: month, calendar: ReviewFixture.calendar, catalog: catalog)
        }.padding(20).frame(width: 393).background(SlashWODColor.background.color(for: scheme))
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
        let image = try #require(renderer.cgImage)
        #expect(image.width == 393)
        #expect(image.height > 400)
    }
}
