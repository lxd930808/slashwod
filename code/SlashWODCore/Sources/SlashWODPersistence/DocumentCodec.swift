import Foundation
import SlashWODCore

/// 内层格式完全沿用 T02 v1，Date 使用 Foundation 默认编码。
public enum DocumentCodec {
    public static func decode(_ data: Data) throws -> PersistenceDocument {
        do {
            let document = try JSONDecoder().decode(PersistenceDocument.self, from: data)
            try validate(document)
            return document
        } catch ContractError.unsupportedVersion(_, let found) {
            throw PersistenceError.unsupportedVersion(found)
        } catch let error as PersistenceError {
            throw error
        } catch {
            throw PersistenceError.invalidDocument
        }
    }

    public static func encode(_ document: PersistenceDocument) throws -> Data {
        try validate(document)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do { return try encoder.encode(document) }
        catch { throw PersistenceError.invalidDocument }
    }

    private static func validate(_ document: PersistenceDocument) throws {
        let data = document.contents
        guard Set(data.trainings.map(\.id)).count == data.trainings.count,
              Set(data.deletedTrainings.map(\.id)).count == data.deletedTrainings.count,
              Set(data.trainings.map(\.id)).isDisjoint(with: data.deletedTrainings.map(\.id)),
              data.preparation.pendingPlan.map({ plan in
                  !data.retiredPlans.contains { $0.id == plan.id }
              }) ?? true else { throw PersistenceError.invalidDocument }
    }
}

extension TrainingRecord {
    func withLocalSave(_ status: LocalSaveStatus) throws -> TrainingRecord {
        try TrainingRecord(id: id, startedAt: startedAt, conclusion: conclusion, segments: segments,
            pauses: pauses, heartRate: heartRate, activeEnergy: activeEnergy, startSnapshot: startSnapshot,
            notes: notes, localSave: status, phoneSync: phoneSync, rounds: rounds, strengthLog: strengthLog, heartRateLoad: heartRateLoad)
    }
}

extension PersistenceDocument {
    func replacing(trainings: [TrainingRecord]? = nil, preparation: TrainingPreparation? = nil,
                   retiredPlans: [RetiredPlan]? = nil, abilities: AbilityProfile? = nil,
                   deletedTrainings: [DeletedTraining]? = nil, personalProfile: PersonalProfile? = nil,
                   aiConsent: AIConsent? = nil, displayPreferences: DisplayPreferences? = nil) -> PersistenceDocument {
        let d = contents
        return PersistenceDocument(contents: LocalData(trainings: trainings ?? d.trainings,
            deletedTrainings: deletedTrainings ?? d.deletedTrainings, abilities: abilities ?? d.abilities, personalProfile: personalProfile ?? d.personalProfile,
            preparation: preparation ?? d.preparation, retiredPlans: retiredPlans ?? d.retiredPlans,
            aiConsent: aiConsent ?? d.aiConsent, displayPreferences: displayPreferences ?? d.displayPreferences))
    }

    func replacing(_ record: TrainingRecord) -> PersistenceDocument {
        var records = contents.trainings
        if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = record }
        else { records.append(record) }
        return replacing(trainings: records)
    }
}
