import Foundation
import SwiftData

@MainActor
final class ParkingRepository {
    enum RepositoryError: Error, Equatable {
        case missingSeed
        case rackNotFound(String)
        case invalidCoordinate
        case duplicateRack(String)
        case invalidBuildingKey
        case invalidPhoto
        case invalidWalkDuration
    }

    private static let duplicateDistance = 12.0
    private static let searchRadius = 800.0
    private let context: ModelContext

    init(container: ModelContainer) {
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    @discardableResult
    func importBundledSeed(from bundle: Bundle = .main) throws -> Int {
        guard let url = bundle.url(forResource: "tamu_bike_racks", withExtension: "geojson") else {
            throw RepositoryError.missingSeed
        }
        return try importGeoJSON(Data(contentsOf: url))
    }

    @discardableResult
    func importGeoJSON(_ data: Data) throws -> Int {
        try saveImported(ParkingImportRecord.geoJSON(data))
    }

    @discardableResult
    func importOverpassJSON(_ data: Data) throws -> Int {
        try saveImported(ParkingImportRecord.overpass(data))
    }

    func racks() throws -> [ParkingSpot] {
        try storedRacks().filter { $0.isHidden != true }
    }

    func rack(id: String) throws -> ParkingSpot {
        guard let spot = try racks().first(where: { $0.id == id || $0.importAliases?.contains(id) == true }) else {
            throw RepositoryError.rackNotFound(id)
        }
        return spot
    }

    @discardableResult
    func addRack(at coordinate: GeoCoordinate, name: String? = nil) throws -> ParkingSpot {
        try checkCoordinate(coordinate)
        try checkForDuplicate(at: coordinate)
        let spot = ParkingSpot(id: UUID().uuidString, source: .user, coordinate: coordinate, name: name)
        context.insert(spot)
        try save()
        return spot
    }

    func correctCoordinates(for id: String, to coordinate: GeoCoordinate) throws {
        try checkCoordinate(coordinate)
        let spot = try rack(id: id)
        guard spot.coordinate != coordinate else { return }
        try checkForDuplicate(at: coordinate, excluding: spot.id)
        if spot.source != .user || spot.importAliases != nil {
            spot.coordinateBeforeCorrection = spot.coordinateBeforeCorrection ?? spot.coordinate
        }
        spot.coordinate = coordinate
        spot.walkDestinationKey = nil
        spot.estimatedWalkDuration = .unavailable(reason: "Rack coordinates changed")
        try save()
    }

    /// Pass nil to remove the local photo. Data is stored with the rack in the app's local store.
    @discardableResult
    func attachPhoto(_ data: Data?, filename: String = "rack-photo", to id: String,
                     parkedAt coordinate: GeoCoordinate? = nil) throws -> String {
        if let data { try Self.validatePhoto(data) }
        let data = data.map(Self.compressedPhoto)
        let spot: ParkingSpot
        if let coordinate, data != nil {
            try checkCoordinate(coordinate)
            // Never replace another rack's saved photo just because it is close by.
            if let nearby = nearestMatch(to: coordinate, among: try racks()), nearby.localPhotoData == nil {
                spot = nearby
            } else {
                spot = ParkingSpot(id: UUID().uuidString, source: .user, coordinate: coordinate, name: "Parked E3 Pro")
                context.insert(spot)
            }
        } else {
            spot = try rack(id: id)
        }
        spot.localPhotoData = data
        spot.localPhotoFilename = data.map { _ in (filename as NSString).lastPathComponent }
        try save()
        return spot.id
    }

    func setBuildingFavorite(_ buildingKey: String?, for id: String) throws {
        let key = Self.buildingKey(buildingKey)
        if buildingKey != nil, key == nil { throw RepositoryError.invalidBuildingKey }
        let spot = try rack(id: id)
        Self.assignFavorite(key, to: spot)
        try save()
    }

    static func assignFavorite(_ normalizedKey: String?, to spot: ParkingSpot) {
        // Keep estimates from older stores tied to their original destination.
        spot.walkDestinationKey = spot.walkDestinationKey ?? buildingKey(spot.buildingFavoriteKey)
        spot.buildingFavoriteKey = normalizedKey
    }

    func setWalkEstimate(_ duration: ProvenancedValue<TimeInterval>, to buildingKey: String, for id: String) throws {
        guard let key = Self.buildingKey(buildingKey) else { throw RepositoryError.invalidBuildingKey }
        if let value = duration.value, !value.isFinite || value < 0 { throw RepositoryError.invalidWalkDuration }
        let spot = try rack(id: id)
        spot.walkDestinationKey = key
        spot.estimatedWalkDuration = duration
        try save()
    }

    func setZoneRule(_ rule: ParkingZoneRule, for id: String) throws {
        try rack(id: id).zoneRule = rule
        try save()
    }

    func deleteRack(id: String) throws {
        let spot = try rack(id: id)
        if spot.source == .user, spot.importAliases == nil {
            context.delete(spot)
        } else {
            // Keep imported source IDs so a later refresh respects the deletion.
            spot.isHidden = true
            spot.localPhotoData = nil
            spot.localPhotoFilename = nil
            spot.buildingFavoriteKey = nil
            spot.walkDestinationKey = nil
            spot.estimatedWalkDuration = .unavailable(reason: "Rack removed")
        }
        try save()
    }

    /// Searches within 800 m of the walking destination. Restricted parking and approach rules
    /// take precedence over favorites. Dismount and no-ride flags remain visible on the result.
    func recommendRacks(
        near destination: GeoCoordinate, buildingKey: String? = nil, preferFavorites: Bool = true
    ) throws -> [ParkingRackRecommendation] {
        try checkCoordinate(destination)
        let key = Self.buildingKey(buildingKey)
        let results = try racks().compactMap { spot -> ParkingRackRecommendation? in
            guard spot.coordinate.isValid, spot.parkingRestriction != .prohibited else { return nil }
            let distance = destination.distance(to: spot.coordinate)
            guard distance <= Self.searchRadius else { return nil }
            let favorite = key != nil && key == Self.buildingKey(spot.buildingFavoriteKey)
            let walkKey = Self.buildingKey(spot.walkDestinationKey ?? spot.buildingFavoriteKey)
            // Approximate walking distance with a detour factor and a 1.3 m/s walking pace.
            var walk: ProvenancedValue<TimeInterval> = .estimated(distance * 1.25 / 1.3, confidence: 0.35, sampleCount: 0)
            if key != nil, key == walkKey, let seconds = spot.estimatedWalkDuration.value,
               seconds.isFinite, seconds >= 0 {
                walk = spot.estimatedWalkDuration
            }
            return ParkingRackRecommendation(spot: spot, distanceMeters: distance, walkDuration: walk, isBuildingFavorite: favorite)
        }
        return results.sorted { rank($0, preferFavorites) < rank($1, preferFavorites) }
    }

    private func rank(_ rack: ParkingRackRecommendation, _ preferFavorites: Bool) -> (Int, Int, Int, Double, Double, String) {
        let approach: Int
        switch rack.spot.zoneRule {
        case .unrestricted: approach = 0
        case .dismount: approach = 1
        case .unknown: approach = 2
        case .noRide: approach = 3
        }
        let parking = rack.spot.parkingRestriction == .conditional ? 1 : 0
        let favorite = preferFavorites && rack.isBuildingFavorite ? 0 : 1
        let walkSeconds = rack.walkDuration.value ?? .infinity
        return (parking, approach, favorite, walkSeconds + rack.distanceMeters / 5, rack.distanceMeters, rack.spot.id)
    }

    private func saveImported(_ records: [ParkingImportRecord]) throws -> Int {
        var spots = try storedRacks()
        var identities: [String: ParkingSpot] = [:]
        for spot in spots {
            identities[spot.id] = spot
            for alias in spot.importAliases ?? [] { identities[alias] = spot }
        }
        var inserted = 0
        for record in records {
            if let match = identities[record.id] ?? nearestMatch(to: record.coordinate, among: spots) {
                if identities[record.id] == nil {
                    match.importAliases = (match.importAliases ?? []) + [record.id]
                    identities[record.id] = match
                }
                if match.isHidden != true { record.fillMetadata(on: match) }
            } else {
                let spot = ParkingSpot(id: record.id, source: record.source, coordinate: record.coordinate)
                record.fillMetadata(on: spot)
                context.insert(spot)
                spots.append(spot)
                identities[spot.id] = spot
                inserted += 1
            }
        }
        try save()
        return inserted
    }

    private func nearestMatch(to coordinate: GeoCoordinate, among spots: [ParkingSpot]) -> ParkingSpot? {
        var best: ParkingSpot?
        var bestDistance = Self.duplicateDistance
        for spot in spots {
            let current = coordinate.distance(to: spot.coordinate)
            let original = spot.coordinateBeforeCorrection.map { coordinate.distance(to: $0) } ?? current
            let distance = min(current, original)
            if distance <= Self.duplicateDistance, best == nil || distance < bestDistance {
                best = spot
                bestDistance = distance
            }
        }
        return best
    }

    private func checkForDuplicate(at coordinate: GeoCoordinate, excluding id: String? = nil) throws {
        if let duplicate = try racks().first(where: { $0.id != id && coordinate.distance(to: $0.coordinate) <= Self.duplicateDistance }) {
            throw RepositoryError.duplicateRack(duplicate.id)
        }
    }

    private func checkCoordinate(_ coordinate: GeoCoordinate) throws {
        guard coordinate.isValid else { throw RepositoryError.invalidCoordinate }
    }

    private func storedRacks() throws -> [ParkingSpot] {
        try context.fetch(FetchDescriptor<ParkingSpot>(sortBy: [SortDescriptor(\ParkingSpot.id)]))
    }

    private func save() throws {
        guard context.hasChanges else { return }
        do { try context.save() } catch {
            context.rollback()
            throw error
        }
    }
}
