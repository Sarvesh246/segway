import Foundation
import XCTest
@testable import E3Cockpit

final class CockpitPreviewStateTests: XCTestCase {
    func testPreviewSharesTheSamePlanAndKeepsScooterDisconnected() async throws {
        try await MainActor.run {
            let state: any CockpitScreenState = CockpitPreviewState.sample(
                referenceDate: Date(timeIntervalSince1970: 100)
            )
            let itinerary = try XCTUnwrap(state.proposedItinerary)
            XCTAssertEqual(state.copilotMessages.last?.itinerary, itinerary)
            XCTAssertEqual(itinerary.plan.visits.first?.rackID, state.parkedCard?.id)
            XCTAssertEqual(itinerary.plan.visits.first?.stop.title, state.datebookEvents.first?.room)
            XCTAssertEqual(itinerary.feasibility.status, .undetermined)
            XCTAssertNil(state.telemetry.speedMPH.value)
            XCTAssertNil(state.parkedCard?.isLocked.value)
        }
    }
}
