import Foundation
import SwiftData
import XCTest
@testable import E3Cockpit

@MainActor
final class TripFixture: TripSourcing, TripPositioning {
    let start = GeoCoordinate(latitude: 30.616, longitude: -96.345)
    let venue = GeoCoordinate(latitude: 30.6172, longitude: -96.3479)
    var update: ((GeoCoordinate, Date, Double, Double) -> Void)?
    var failure: (() -> Void)?
    var configurationError: TripSources.Missing?
    var denyCalendar = false
    func checkConfiguration() throws {
        if let configurationError { throw configurationError }
    }

    func origin() async throws -> GeoCoordinate { start }

    func track(_ update: ((GeoCoordinate, Date, Double, Double) -> Void)?, failure: (() -> Void)?) {
        self.update = update
        self.failure = failure
    }

    func classes(now: Date) async throws -> [DatebookEvent] {
        if denyCalendar { throw TripSources.Missing("Calendar denied") }
        return [.init(id: "lecture", title: "Lab", start: .measured(now.addingTimeInterval(3600), at: now),
               end: .measured(now.addingTimeInterval(7200), at: now), locationText: "Lecture Hall")]
    }

    func errands(now: Date) async throws -> [DatebookTask] {
        [.init(id: "book", title: "Collect book", dueAt: .measured(now.addingTimeInterval(5400), at: now),
               locationText: "Library")]
    }

    func search(_ text: String, near origin: GeoCoordinate, food: Bool) async throws -> [StopNode] {
        [.init(title: text, coordinate: venue, placeID: "test-venue")]
    }

    func path(from a: GeoCoordinate, to b: GeoCoordinate, walking: Bool) async throws -> TripEngine.Path {
        .init(points: [a, b], steps: [.init(instruction: "Test turn", end: b)],
              seconds: walking ? 90 : 300, miles: walking ? 0.1 : 1)
    }

    func connected(_ ride: CockpitRide) throws -> CopilotProvider {
        ride.speechCoordinator = NavigationAnnouncementCoordinator(speaker: SilentSpeechService())
        let container = try ModelContainer(for: ParkingSpot.self, IntelligenceProfile.self, VenueBinding.self,
                                           TripRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let provider = CopilotProvider(ride: ride, context: container.mainContext, sources: self,
                                       location: self, roadControlFetcher: EmptyRoadControlFetcher())
        provider.connect()
        return provider
    }
}

@MainActor
private final class SilentSpeechService: NavigationSpeaking {
    var isSpeaking = false
    func speak(_ text: String, priority: SpeechPriority, settings: NavigationAudioSettings) {}
    func stopImmediately() {}
}

private struct EmptyRoadControlFetcher: RoadControlFetching {
    func fetchControls(along points: [GeoCoordinate]) async -> [RoadControlFeature] { [] }
}

final class CopilotProviderTests: XCTestCase {
    @MainActor func testFourPromptsAndThreeActions() async throws {
        let ride = CockpitRide()
        let fixture = TripFixture()
        let provider = try fixture.connected(ride)
        defer { withExtendedLifetime(provider) {} }
        let session = ride.copilot
        ride.data.parking = .init(id: "saved", title: "My rack", coordinate: fixture.start, source: .user,
            parkedAt: .measured(.now, at: .now), isLocked: .unavailable(reason: "No lock signal"),
            walkDuration: .unavailable(reason: "No walk"))
        for prompt in CopilotSession.prompts {
            session.ask(prompt, ride: ride)
            while session.waiting { await Task.yield() }
        }
        XCTAssertEqual(session.entries.count, 8)
        let food = session.entries[1]
        let classes = session.entries[3]
        XCTAssertEqual(session.entries[5].parking?.title, "My rack")
        XCTAssertEqual(session.entries[7].message.itinerary?.plan.visits.first?.stop.title, "Collect book · Library")
        XCTAssertEqual(classes.message.itinerary?.plan.visits.first?.stop.title, "Lab · Lecture Hall")
        XCTAssertNil(food.details?.returnCharge.value)
        XCTAssertEqual(food.message.itinerary?.feasibility.status, .undetermined)
        XCTAssertTrue(session.perform(.accept, entry: classes, ride: ride))
        XCTAssertEqual(ride.planning.result?.plan, classes.message.itinerary?.plan)
        XCTAssertTrue(session.perform(.start, entry: classes, ride: ride))
        XCTAssertEqual(ride.stop?.leg.turn.value?.instruction, "Test turn")
        XCTAssertTrue(session.perform(.decline, entry: food, ride: ride))
        XCTAssertNil(session.entries[1].message.itinerary)
        let again = try await provider.reply(CopilotSession.prompts[0])
        XCTAssertNil(again.message.itinerary)
        ride.navigate?(.end)
        XCTAssertNil(ride.stop)
    }

    @MainActor func testStaleDisconnectedAndMotionLock() async throws {
        let ride = CockpitRide()
        let fixture = TripFixture()
        let provider = try fixture.connected(ride)
        let date = Date(timeIntervalSince1970: 100)
        ride.data.telemetry.stateOfChargePercent = .measured(72, at: date)
        let entry = try await provider.reply(CopilotSession.prompts[0])
        XCTAssertEqual(entry.scooterSource, .stale(lastMeasured: date))
        XCTAssertNil(entry.details?.returnCharge.value)
        ride.copilot.entries = [entry]
        ride.data.telemetry.speedMPH = .measured(1.0, at: .now)
        XCTAssertFalse(ride.data.moving)
        XCTAssertTrue(ride.data.telemetry.speedMPH.displayed(connected: false).provenance.isStale)
        ride.data.connected = true
        XCTAssertTrue(ride.data.moving)
        for action in [CopilotItineraryCard.Action.start, .accept, .decline] {
            XCTAssertFalse(ride.copilot.perform(action, entry: entry, ride: ride))
        }
        ride.copilot.ask("food", ride: ride)
        XCTAssertEqual(ride.copilot.entries.count, 1)
    }
}
