import XCTest
@testable import E3Cockpit

final class CrossDayErrandOptimizerTests: XCTestCase {
    func testFindsLowestWhGeographicPairingAcrossDays() async {
        let tz = TimeZone(identifier: "America/Chicago")!
        let optimizer = CrossDayErrandOptimizer(timeZone: tz)
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let origin = GeoCoordinate(latitude: 30.615, longitude: -96.342)

        // Tuesday: far north campus (30.640)
        let tue = now.addingTimeInterval(86_400)
        let tueEvent = ResolvedDatebookEvent(
            event: DatebookEvent(id: "tue-1", title: "North Lab", start: .measured(tue.addingTimeInterval(3_600), at: now), end: .measured(tue.addingTimeInterval(7_200), at: now)),
            coordinate: GeoCoordinate(latitude: 30.640, longitude: -96.342),
            preferredRackID: nil, needsVenueBinding: false
        )

        // Thursday: near grocery store (30.620, -96.335)
        let thu = now.addingTimeInterval(3 * 86_400)
        let thuEvent = ResolvedDatebookEvent(
            event: DatebookEvent(id: "thu-1", title: "ENG 216 Lab", start: .measured(thu.addingTimeInterval(3_600), at: now), end: .measured(thu.addingTimeInterval(7_200), at: now)),
            coordinate: GeoCoordinate(latitude: 30.620, longitude: -96.336),
            preferredRackID: nil, needsVenueBinding: false
        )

        let groceryTask = ErrandCandidate(
            task: DatebookTask(id: "err-1", title: "Groceries", dueAt: .measured(now.addingTimeInterval(5 * 86_400), at: now)),
            coordinate: GeoCoordinate(latitude: 30.6205, longitude: -96.3355)
        )

        let learning = LearningSnapshot(
            capturedAt: now,
            baselines: EnergyBaselines(),
            usableCapacityWh: .estimated(340, confidence: 0.8, sampleCount: 10),
            adaptiveReservePercent: .estimated(10, confidence: 0.5, sampleCount: 5),
            prepOverhead: .estimated(120, confidence: 0.5, sampleCount: 5),
            exitOverhead: .estimated(60, confidence: 0.5, sampleCount: 5),
            tradeOffWeights: TripTradeOffWeights(),
            seasonalBins: [],
            segmentIndex: [:],
            modeSpeeds: [:],
            etaBiasSeconds: PersonalETAModel.priorBias()
        )

        let pairings = await optimizer.optimize(
            tasks: [groceryTask],
            dailySchedules: [(day: tue, events: [tueEvent]), (day: thu, events: [thuEvent])],
            origin: .measured(origin, at: now),
            chargePercent: .measured(90, at: now),
            learning: learning,
            now: now
        )

        XCTAssertEqual(pairings.count, 1)
        XCTAssertEqual(pairings.first?.anchorLabel, "ENG 216 Lab")
        XCTAssertNotNil(pairings.first?.updatedPlan)
        XCTAssertEqual(pairings.first?.feasibility?.status, .feasible)
    }
}
