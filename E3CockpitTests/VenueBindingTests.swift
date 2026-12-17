import SwiftData
import XCTest
@testable import E3Cockpit

final class VenueBindingTests: XCTestCase {
    func testRoomMatchingUsesTheSelectedFieldAcrossPersistence() async throws {
        try await MainActor.run {
            let container = try ModelContainer(
                for: VenueBinding.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let coordinate = GeoCoordinate(latitude: 30.62, longitude: -96.34)
            container.mainContext.insert(VenueBinding(
                matchField: .room, matchText: "ENG 216 Lab", coordinate: coordinate,
                preferredRackID: "tamu/6750"
            ))
            try container.mainContext.save()

            let saved = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<VenueBinding>()).first)
            var event = DatebookEvent(
                id: "datebook/lab", title: "ENG 216 Lab",
                start: .unavailable(reason: "No start"), end: .unavailable(reason: "No end")
            )
            XCTAssertFalse(saved.matches(event))
            event.room = " eng   216 lab "
            XCTAssertTrue(saved.matches(event))
            XCTAssertEqual(saved.coordinate, coordinate)
            XCTAssertEqual(saved.preferredRackID, "tamu/6750")
        }
    }
}
