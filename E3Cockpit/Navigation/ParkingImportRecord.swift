import Foundation

struct ParkingImportRecord {
    let id: String
    let source: ParkingSource
    let coordinate: GeoCoordinate
    let name: String?
    let capacity: Int?
    let rackType: String?
    let isCovered: Bool?
    let nearbyBuildingKey: String?
    let restriction: ParkingRestriction?

    enum ImportError: Error, Equatable {
        case expectedFeatureCollection
        case incompleteOverpassResponse(String)
    }

    static func geoJSON(_ data: Data) throws -> [Self] {
        let input = try JSONDecoder().decode(FeatureCollection.self, from: data)
        guard input.type == "FeatureCollection" else { throw ImportError.expectedFeatureCollection }
        return input.features.compactMap { feature in
            guard feature.type == "Feature", let geometry = feature.geometry, geometry.type == "Point",
                  let coordinates = geometry.coordinates, coordinates.count >= 2,
                  let properties = feature.properties, let id = properties.id, let source = properties.source,
                  source != .user, id.hasPrefix("\(source.rawValue)/"), id.count > source.rawValue.count + 1 else {
                return nil
            }
            let coordinate = GeoCoordinate(latitude: coordinates[1], longitude: coordinates[0])
            guard coordinate.isValid else { return nil }
            return Self(
                id: id, source: source, coordinate: coordinate, name: properties.name,
                capacity: nonnegative(properties.capacity), rackType: properties.rackType,
                isCovered: properties.covered, nearbyBuildingKey: properties.buildingKey,
                restriction: restriction(access: properties.access, fee: properties.fee, conditional: nil)
            )
        }
    }

    /// Request `out center;` from Overpass to provide coordinates for ways and relations.
    static func overpass(_ data: Data) throws -> [Self] {
        let input = try JSONDecoder().decode(OverpassResponse.self, from: data)
        if let remark = input.remark, !remark.isEmpty { throw ImportError.incompleteOverpassResponse(remark) }
        return input.elements.compactMap { element in
            guard ["node", "way", "relation"].contains(element.type), element.id > 0,
                  let tags = element.tags, tags["amenity"] == "bicycle_parking",
                  let coordinate = element.coordinate, coordinate.isValid else { return nil }
            return Self(
                id: "osm/\(element.type)/\(element.id)", source: .osm, coordinate: coordinate,
                name: tags["name"], capacity: nonnegative(tags["capacity"].flatMap { Int($0) }),
                rackType: tags["bicycle_parking"], isCovered: yesNo(tags["covered"]), nearbyBuildingKey: nil,
                restriction: restriction(access: tags["access"], fee: yesNo(tags["fee"]), conditional: tags["access:conditional"])
            )
        }
    }

    @MainActor
    func fillMetadata(on spot: ParkingSpot) {
        if spot.name == nil, let name { spot.name = name }
        if spot.capacity == nil, let capacity { spot.capacity = capacity }
        if spot.rackType == nil, let rackType { spot.rackType = rackType }
        if spot.isCovered == nil, let isCovered { spot.isCovered = isCovered }
        if spot.nearbyBuildingKey == nil, let nearbyBuildingKey { spot.nearbyBuildingKey = nearbyBuildingKey }
        // Keep the more restrictive access when two sources disagree.
        switch (spot.parkingRestriction, restriction) {
        case (nil, _?), (.publicAccess, .conditional), (.publicAccess, .prohibited), (.conditional, .prohibited):
            spot.parkingRestriction = restriction
        default: break
        }
    }

    private static func nonnegative(_ number: Int?) -> Int? {
        guard let number, number >= 0 else { return nil }
        return number
    }

    private static func yesNo(_ text: String?) -> Bool? {
        switch text?.lowercased() {
        case "yes", "true", "1": true
        case "no", "false", "0": false
        default: nil
        }
    }

    private static func restriction(access: String?, fee: Bool?, conditional: String?) -> ParkingRestriction? {
        switch access?.lowercased() {
        case "no", "private": return .prohibited
        case "customers", "members", "permit", "destination", "residents", "restricted": return .conditional
        default: break
        }
        if fee == true || conditional?.isEmpty == false { return .conditional }
        switch access?.lowercased() {
        case "yes", "public", "permissive", "designated": return .publicAccess
        default: return nil
        }
    }

    private struct FeatureCollection: Decodable {
        let type: String
        let features: [Feature]
    }

    private struct Feature: Decodable {
        let type: String
        let geometry: Geometry?
        let properties: Properties?

        struct Geometry: Decodable {
            let type: String
            let coordinates: [Double]?

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                type = try container.decode(String.self, forKey: .type)
                coordinates = type == "Point" ? try? container.decode([Double].self, forKey: .coordinates) : nil
            }

            private enum CodingKeys: String, CodingKey { case type, coordinates }
        }

        struct Properties: Decodable {
            let id: String?
            let source: ParkingSource?
            let name: String?
            let capacity: Int?
            let rackType: String?
            let covered: Bool?
            let buildingKey: String?
            let access: String?
            let fee: Bool?

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decodeIfPresent(String.self, forKey: .id)
                source = try? container.decode(ParkingSource.self, forKey: .source)
                name = try container.decodeIfPresent(String.self, forKey: .name)
                capacity = try container.decodeIfPresent(Int.self, forKey: .capacity)
                rackType = try container.decodeIfPresent(String.self, forKey: .rackType)
                covered = (try? container.decode(Bool.self, forKey: .covered))
                    ?? yesNo(try? container.decode(String.self, forKey: .covered))
                buildingKey = try container.decodeIfPresent(String.self, forKey: .buildingKey)
                access = try container.decodeIfPresent(String.self, forKey: .access)
                fee = (try? container.decode(Bool.self, forKey: .fee))
                    ?? yesNo(try? container.decode(String.self, forKey: .fee))
            }

            private enum CodingKeys: String, CodingKey { case id, source, name, capacity, rackType, covered, buildingKey, access, fee }
        }
    }

    private struct OverpassResponse: Decodable {
        let elements: [Element]
        let remark: String?

        struct Element: Decodable {
            let type: String
            let id: Int64
            let lat: Double?
            let lon: Double?
            let center: Center?
            let tags: [String: String]?

            var coordinate: GeoCoordinate? {
                if let lat, let lon { return GeoCoordinate(latitude: lat, longitude: lon) }
                guard let center else { return nil }
                return GeoCoordinate(latitude: center.lat, longitude: center.lon)
            }

            struct Center: Decodable { let lat: Double; let lon: Double }
        }
    }
}
