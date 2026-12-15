import Foundation
import SlashWODCore
import Testing

@Test("全部契约类型与枚举分支可往返，包括失败、空值、显式成功")
func allContractVariantsRoundTrip() throws {
    // 以下聚合值覆盖保存的结构和标识，循环覆盖枚举分支。
    for value in [WeightUnit.kg, .lb] { _ = try roundTrip(value) }
    for value in [DistanceUnit.m, .km] { _ = try roundTrip(value) }
    for value in [KnownSex.female, .male] { _ = try roundTrip(value) }
    for value in [DataCompleteness.complete, .incomplete] { _ = try roundTrip(value) }
    for value in [ConfirmationStatus.draft, .confirmed] { _ = try roundTrip(value) }
    for value in [CourseUnitStatus.notApplicable, .explicitInText, .unspecified] { _ = try roundTrip(value) }
    for value in [OperationFailure.unknown, .explained("虚构失败原因")] { _ = try roundTrip(value) }
    for value in [LocalSaveStatus.notSaved, .saving, .saved, .failed(.unknown), .deferred(.explained("稍后处理"))] {
        _ = try roundTrip(value)
    }
    for value in [WatchToPhoneSyncStatus.notRequested, .awaitingAcknowledgement(Fixture.messageID), .acknowledged, .failed(.unknown)] {
        _ = try roundTrip(value)
    }
    for value in [PlanSyncStatus.notRequested, .awaitingAcknowledgement(Fixture.messageID), .acknowledged(version: Fixture.version), .failed(.unknown)] {
        _ = try roundTrip(value)
    }
    for value in [HealthWriteStatus.notRequested, .awaitingConfirmation, .saved(Fixture.healthID), .retryPending(.unknown), .needsAuthorization, .notApplicable] {
        _ = try roundTrip(value)

    }
    for value in [EndedHealthWriteStatus.notRequested, .awaitingConfirmation, .saved(Fixture.healthID),
                  .retryPending(.unknown), .needsAuthorization] {
        _ = try roundTrip(TrainingConclusion.ended(at: Fixture.date, health: value))
    }
    for value in [HealthDeletionStatus.notApplicable, .awaitingConfirmation(workout: nil), .awaitingConfirmation(workout: Fixture.healthID),
                  .retryPending(workout: nil, failure: .unknown), .retryPending(workout: Fixture.healthID, failure: .explained("虚构失败")), .deleted] {
        _ = try roundTrip(DeletedTraining(id: Fixture.session, healthDeletion: value))
    }
    for value in [RetiredPlanReason.used, .replaced, .deleted] {
        _ = try roundTrip(RetiredPlan(id: Fixture.planID, version: Fixture.version, reason: value))
    }
    for value in [RecommendationGeneration.notRequested, .generating, .completed, .insufficientInformation, .failed(.unknown)] {
        for freshness in [BasisFreshness.current, .outdated] {
            _ = try roundTrip(RecommendationSet(items: [], insufficient: [], freshness: freshness, generation: value))
        }
    }
    let allMaterials: [UsedMaterial] = [.course(version: Fixture.version, part: .wod, section: Fixture.content.wod),
        .ability(Fixture.ability), .birthMonth(try YearMonth(year: 1990, month: 6)), .sex(.male),
        .height(try Height(centimetres: 170)), .bodyWeight(Fixture.weight)]
    _ = try roundTrip(RecommendationBasis(usedMaterials: allMaterials))
    for value in [StrengthPerformance.repetitions(weight: Fixture.weight, count: try RepetitionCount(5)), .oneRepMax(weight: Fixture.weight)] {
        _ = try roundTrip(AbilityPerformance.strength(value))
    }
    for machine in [AerobicMachine.rower, .airBike, .skiErg] {
        let record = try AbilityRecord(id: AbilityRecordID(UUID()),
            movement: MovementDefinition(id: MovementID(rawValue: "fixture-\(machine.rawValue)"), capability: .aerobic(machine: machine)),
            performance: .aerobic(.machineCalories(try MachineCalories(value: 20), elapsed: try PositiveDuration(60), machineModel: "虚构器械型号")),
            performedOn: nil, enteredOn: Fixture.day)
        _ = try roundTrip(record)
    }
    for target in [AbilityTarget.strengthRepetitions(try RepetitionCount(5)), .oneRepMax, .skill, .distanceMetres(try PositiveDecimal(2000)), .machineCalories(try MachineCalories(value: 20))] {
        for current in [CurrentAbility.neverSet, .cleared, .selected(Fixture.abilityID)] {
            _ = try roundTrip(AbilitySelection(key: AbilityKey(movement: Fixture.ability.movement.id, target: target), current: current))
        }
    }
    for completeness in EnergyCompleteness.allCases {
        _ = try roundTrip(try EstimatedActiveEnergy(kilocalories: 200, completeness: completeness))
    }
    _ = try roundTrip(HeartRateSummary.available(average: try HeartRateValue(123), maximum: try HeartRateValue(156), completeness: .complete))
    for command in [SessionCommand.start(part: .wod), .advance(to: .conditioning), .undoLastAdvance, .pause, .resume, .confirmEnd] {
        _ = try roundTrip(DeviceMessage(id: Fixture.messageID, sessionID: Fixture.session, planVersion: Fixture.version, payload: .command(command)))
    }
    for payload in [DevicePayload.plan(Fixture.plan), .record(try Fixture.training()),
                    .receipt(replyTo: Fixture.messageID, result: .applied), .receipt(replyTo: Fixture.messageID, result: .rejected(.unknown))] {
        _ = try roundTrip(DeviceMessage(id: Fixture.messageID, sessionID: Fixture.session, planVersion: Fixture.version, payload: payload))
    }
    for delivery in [CommandDelivery.awaitingAcknowledgement(Fixture.messageID), .confirmed(replyTo: Fixture.messageID, receipt: .applied),
                     .confirmed(replyTo: Fixture.messageID, receipt: .rejected(.unknown)), .failed(.unknown)] {
        _ = try roundTrip(delivery)
    }
    for disposition in [MessageDisposition.eligible, .duplicate, .wrongSession, .stalePlanVersion] { _ = try roundTrip(disposition) }
    _ = try roundTrip(Fixture.snapshot)
    _ = try roundTrip(Fixture.draft)
    _ = try roundTrip(Fixture.abilities)
    _ = try roundTrip(Fixture.backup())
}
