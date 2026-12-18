import SwiftData
import XCTest
@testable import E3Cockpit

final class CopilotToolRegistryTests: XCTestCase {
    @MainActor
    func testAllSchemasEncodeAndInvalidArgsReturnStructuredError() async throws {
        let container = try ModelContainer(
            for: IntelligenceProfile.self, TripTemplate.self, TripRecord.self, ParkingSpot.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let ride = CockpitRide()
        let past = Date(timeIntervalSince1970: 1_750_000_000)
        var telemetry = ScooterTelemetry.unavailable(reason: "offline")
        telemetry.stateOfChargePercent = .measured(78, at: past)
        ride.data.telemetry = telemetry
        ride.data.connected = false

        let handlers = CopilotToolHandlers(ride: ride, modelContext: container.mainContext)
        let registry = CopilotToolRegistry(handlers: handlers)

        XCTAssertEqual(registry.declarations.count, CopilotToolName.allCases.count)
        let declJSON = try registry.declarationsJSONData()
        XCTAssertFalse(declJSON.isEmpty)

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601

        // 1. Stale provenance + warning preserved in get_scooter_status
        let statusData = await registry.execute(toolName: "get_scooter_status", argumentsJSON: Data())
        let status = try dec.decode(ScooterStatusResult.self, from: statusData)
        XCTAssertEqual(status.socPercent.provenance, "stale")
        XCTAssertNotNil(status.socPercent.staleWarning)

        // 2. Invalid/missing args return structured JSON error rather than throwing
        let badData = await registry.execute(toolName: "find_scooter_parking", argumentsJSON: Data("{\"bad\":1}".utf8))
        let err = try dec.decode(CopilotToolErrorPayload.self, from: badData)
        XCTAssertEqual(err.error, "invalid_arguments")
        XCTAssertEqual(err.tool, "find_scooter_parking")

        // 3. Unknown tool returns structured JSON error
        let unknownData = await registry.execute(toolName: "nonexistent_tool", argumentsJSON: Data())
        let unknownErr = try dec.decode(CopilotToolErrorPayload.self, from: unknownData)
        XCTAssertEqual(unknownErr.error, "unknown_tool")

        // 4. propose_itinerary + explain_recommendation round-trip
        let proposeArgs = """
        {"stops":[{"title":"Zachry","coordinate":{"latitude":30.6213,"longitude":-96.3404}}],"template_name":"Morning Lab"}
        """
        let propData = await registry.execute(toolName: "propose_itinerary", argumentsJSON: Data(proposeArgs.utf8))
        let proposed = try dec.decode(ProposeItineraryResult.self, from: propData)
        XCTAssertEqual(proposed.title, "Morning Lab")
        XCTAssertNotNil(handlers.lastProposedItinerary)

        let expArgs = "{\"recommendation_id\":\"\(proposed.recommendationID)\"}"
        let expData = await registry.execute(toolName: "explain_recommendation", argumentsJSON: Data(expArgs.utf8))
        let explained = try dec.decode(ExplainRecommendationResult.self, from: expData)
        XCTAssertEqual(explained.recommendationID, proposed.recommendationID)
    }
}
