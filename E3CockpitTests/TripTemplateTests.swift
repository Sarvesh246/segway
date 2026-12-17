import Foundation
import SwiftData
import XCTest
@testable import E3Cockpit

final class TripTemplateTests: XCTestCase {
    func testSwiftDataRoundTripKeepsOrderedStopConstraints() async throws {
        try await MainActor.run {
            let container = try ModelContainer(
                for: TripTemplate.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let coordinate = GeoCoordinate(latitude: 30.62, longitude: -96.34)
            let stops = [
                StopNode(title: "Coffee", coordinate: coordinate, dwellDuration: 300),
                StopNode(
                    title: "Lab", coordinate: coordinate,
                    timing: .fixedDeadline(Date(timeIntervalSince1970: 5_000)),
                    preferredRackID: "tamu/6750"
                )
            ]
            container.mainContext.insert(TripTemplate(name: "Morning", stops: stops, preferredRideMode: .eco))
            try container.mainContext.save()

            let saved = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<TripTemplate>()).first)
            XCTAssertEqual(saved.stops, stops)
            XCTAssertEqual(saved.preferredRideMode, .eco)
        }
    }
}
