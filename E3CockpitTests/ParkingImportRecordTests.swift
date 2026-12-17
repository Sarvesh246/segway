import Foundation
import XCTest
@testable import E3Cockpit

final class ParkingImportRecordTests: XCTestCase {
    func testGeoJSONUsesLongitudeFirstAndIgnoresUnsupportedGeometry() throws {
        let json = #"""
        {"type":"FeatureCollection","features":[
          {"type":"Feature","geometry":{"type":"Point","coordinates":[-96.34,30.62,0]},
           "properties":{"source":"tamu","id":"tamu/1","capacity":12,"covered":true,"buildingKey":"msc"}},
          {"type":"Feature","geometry":{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]},
           "properties":{"source":"tamu","id":"tamu/2"}},
          {"type":"Feature","geometry":{"type":"Point","coordinates":[30.62,-96.34]},
           "properties":{"source":"tamu","id":"tamu/3"}}
        ]}
        """#
        let records = try ParkingImportRecord.geoJSON(Data(json.utf8))
        XCTAssertEqual(records.map(\.id), ["tamu/1"])
        XCTAssertEqual(records.first?.coordinate, GeoCoordinate(latitude: 30.62, longitude: -96.34))
        XCTAssertEqual(records.first?.capacity, 12)
        XCTAssertEqual(records.first?.isCovered, true)
        XCTAssertEqual(records.first?.nearbyBuildingKey, "msc")
    }

    func testOverpassUsesTypedIDsCentersAndParkingRestrictions() throws {
        let json = #"""
        {"elements":[
          {"type":"node","id":1,"lat":30.62,"lon":-96.34,"tags":{"amenity":"bicycle_parking","access":"private"}},
          {"type":"way","id":1,"center":{"lat":30.63,"lon":-96.34},
           "tags":{"amenity":"bicycle_parking","fee":"yes","capacity":"24","covered":"no","bicycle_parking":"stands"}},
          {"type":"relation","id":1,"center":{"lat":30.64,"lon":-96.34},"tags":{"amenity":"bicycle_parking"}},
          {"type":"node","id":2,"lat":30.62,"lon":-96.34,"tags":{"amenity":"cafe"}},
          {"type":"way","id":2,"tags":{"amenity":"bicycle_parking"}}
        ]}
        """#
        let records = try ParkingImportRecord.overpass(Data(json.utf8))
        XCTAssertEqual(records.map(\.id), ["osm/node/1", "osm/way/1", "osm/relation/1"])
        XCTAssertEqual(records.map(\.restriction), [.prohibited, .conditional, nil])
        XCTAssertEqual(records[1].coordinate.latitude, 30.63)
        XCTAssertEqual(records[1].capacity, 24)
        XCTAssertEqual(records[1].isCovered, false)
        XCTAssertEqual(records[1].rackType, "stands")
    }

    func testIncompleteOverpassResponseThrows() {
        let data = Data(#"{"elements":[],"remark":"query timed out"}"#.utf8)
        XCTAssertThrowsError(try ParkingImportRecord.overpass(data)) { error in
            XCTAssertEqual(error as? ParkingImportRecord.ImportError, .incompleteOverpassResponse("query timed out"))
        }
    }
}
