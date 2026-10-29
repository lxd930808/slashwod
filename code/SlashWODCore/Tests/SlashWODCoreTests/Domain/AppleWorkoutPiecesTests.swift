import Foundation
import SlashWODCore
import Testing

@Suite("054 Apple 运动类型按阶段归类") struct AppleWorkoutPiecesTests {
    @Test("力量技巧、素质归力量训练，WOD 归交叉训练") func categories() {
        #expect(TrainingPart.strengthAndSkill.appleWorkoutCategory == .traditionalStrengthTraining)
        #expect(TrainingPart.conditioning.appleWorkoutCategory == .traditionalStrengthTraining)
        #expect(TrainingPart.wod.appleWorkoutCategory == .crossTraining)
    }

    @Test("每个阶段一条，同类不合并，时长扣除跨段暂停") func onePiecePerSegment() throws {
        let end = Fixture.date.addingTimeInterval(1500)
        let record = try TrainingRecord(id: Fixture.session, startedAt: Fixture.date,
            conclusion: .ended(at: end, health: .notRequested),
            segments: [TimedSegment(part: .strengthAndSkill, interval: Fixture.interval(0, 600)),
                       TimedSegment(part: .wod, interval: Fixture.interval(600, 1200)),
                       TimedSegment(part: .conditioning, interval: Fixture.interval(1200, 1500))],
            pauses: [ActivePause(interval: Fixture.interval(100, 200)), ActivePause(interval: Fixture.interval(550, 700))],
            heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: try EstimatedActiveEnergy(kilocalories: 300, completeness: .complete),
            startSnapshot: Fixture.snapshot, notes: Fixture.notes, localSave: .saved, phoneSync: .awaitingAcknowledgement(Fixture.messageID))
        let pieces = try record.appleWorkoutPieces(end: end)
        #expect(pieces.map(\.part) == [.strengthAndSkill, .wod, .conditioning])
        #expect(pieces.map(\.category) == [.traditionalStrengthTraining, .crossTraining, .traditionalStrengthTraining])
        #expect(pieces.map(\.duration) == [450, 500, 300])
        for (piece, segment) in zip(pieces, record.segments) {
            #expect(piece.interval == segment.interval)
            #expect(piece.duration == segment.totalDuration(excluding: record.pauses))
        }
        #expect(pieces[1].activeIntervals == [DateInterval(start: Fixture.date.addingTimeInterval(700), end: Fixture.date.addingTimeInterval(1200))])
    }

    @Test("无分段时间线时整次写为一条交叉训练") func wholeRecordFallback() throws {
        let end = Fixture.date.addingTimeInterval(600)
        let record = try TrainingRecord(id: Fixture.session, startedAt: Fixture.date,
            conclusion: .ended(at: end, health: .notRequested), segments: [], pauses: [],
            heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: try EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
            startSnapshot: Fixture.snapshot, notes: Fixture.notes, localSave: .saved, phoneSync: .awaitingAcknowledgement(Fixture.messageID))
        let pieces = try record.appleWorkoutPieces(end: end)
        #expect(pieces.count == 1 && pieces[0].part == nil && pieces[0].category == .crossTraining && pieces[0].duration == 600)
    }
}
