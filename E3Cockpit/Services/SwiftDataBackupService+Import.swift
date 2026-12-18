import Foundation
import SwiftData

extension SwiftDataBackupService {
    nonisolated static let maximumArchiveBytes = 150_000_000
    nonisolated private static let maximumPhotoBytes = 12_000_000

    /// Decodes and validates before anything in the store is touched.
    nonisolated static func decodeArchive(_ data: Data) throws -> E3BackupArchive {
        guard data.count <= maximumArchiveBytes else { throw BackupError.fileTooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(E3BackupArchive.self, from: data)
        guard E3BackupArchive.supportedSchemaVersions.contains(archive.schemaVersion) else {
            throw BackupError.unsupportedSchema(archive.schemaVersion)
        }
        for spot in archive.parkingSpots {
            guard let photo = spot.localPhotoData else { continue }
            guard photo.count <= maximumPhotoBytes, (try? ParkingRepository.checkImage(photo)) != nil else {
                throw BackupError.invalidPhoto(spot.name ?? "a rack")
            }
        }
        return archive
    }

    @discardableResult
    static func importJSON(
        _ data: Data,
        into context: ModelContext,
        mode: BackupImportMode = .merge
    ) throws -> BackupRestoreSummary {
        try restore(try decodeArchive(data), into: context.container, mode: mode)
    }

    /// Applies the whole archive in one save on a private context, so a failure changes nothing.
    @discardableResult
    static func restore(
        _ archive: E3BackupArchive,
        into container: ModelContainer,
        mode: BackupImportMode
    ) throws -> BackupRestoreSummary {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        do {
            let summary = try apply(archive, to: context, replacing: mode == .replace)
            try context.save()
            return summary
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Replace updates matching rows in place and deletes the rest, which avoids deleting and
    /// re-inserting the same unique key in one save.
    private static func apply(
        _ archive: E3BackupArchive, to context: ModelContext, replacing: Bool
    ) throws -> BackupRestoreSummary {
        let profiles = try merge(
            archive.profiles, into: context, replacing: replacing,
            key: { (model: IntelligenceProfile) in model.id }, dtoKey: { $0.id },
            make: { IntelligenceProfile(id: $0.id) }
        ) { model, dto in
            model.energyBaselines = dto.energyBaselines
            model.usableCapacityWh = dto.usableCapacityWh
            model.capacityHistory = dto.capacityHistory
            model.seasonalEnergyBins = dto.seasonalEnergyBins
            model.prepOverhead = dto.prepOverhead
            model.exitOverhead = dto.exitOverhead
            model.routines = dto.routines
            model.tradeOffWeights = dto.tradeOffWeights
            model.adaptiveReserve = dto.adaptiveReserve
            model.chargingWindows = dto.chargingWindows
            model.learningVarianceData = dto.learningVarianceData
        }
        let trips = try merge(
            archive.tripRecords, into: context, replacing: replacing,
            key: { (model: TripRecord) in model.id }, dtoKey: { $0.id },
            make: { TripRecord(id: $0.id, rideStartedAt: $0.rideStartedAt, predicted: $0.predicted, actual: $0.actual) }
        ) { model, dto in
            model.rideStartedAt = dto.rideStartedAt
            model.predicted = dto.predicted
            model.actual = dto.actual
            model.distanceMiles = dto.distanceMiles
            model.hashedSegmentIDs = dto.hashedSegmentIDs
            model.weather = dto.weather
            model.rideMode = dto.rideMode
            model.context = dto.context
            model.parkingSpotID = dto.parkingSpotID
            model.lockDuration = dto.lockDuration
            model.walkDuration = dto.walkDuration
            model.visitedPlaceIDs = dto.visitedPlaceIDs
        }
        let spots = try merge(
            archive.parkingSpots, into: context, replacing: replacing,
            key: { (model: ParkingSpot) in model.id }, dtoKey: { $0.id },
            make: { ParkingSpot(id: $0.id, source: $0.source, coordinate: $0.coordinate) }
        ) { model, dto in
            model.source = dto.source
            model.name = dto.name
            model.coordinate = dto.coordinate
            model.capacity = dto.capacity
            model.rackType = dto.rackType
            model.isCovered = dto.isCovered
            model.localPhotoFilename = dto.localPhotoFilename.map { ($0 as NSString).lastPathComponent }
            model.localPhotoData = dto.localPhotoData
            model.nearbyBuildingKey = dto.nearbyBuildingKey
            model.buildingFavoriteKey = dto.buildingFavoriteKey
            model.walkDestinationKey = dto.walkDestinationKey
            model.estimatedWalkDuration = dto.estimatedWalkDuration
            model.zoneRule = dto.zoneRule
            model.parkingRestriction = dto.parkingRestriction
            model.importAliases = dto.importAliases
            model.coordinateBeforeCorrection = dto.coordinateBeforeCorrection
            model.isHidden = dto.isHidden
        }
        let segments = try mergeSegments(archive.segmentStats, into: context, replacing: replacing)
        // A version 1 archive has no templates or venues, so replacing must not delete them.
        let templates = try archive.tripTemplates.map { list in
            try merge(
                list, into: context, replacing: replacing,
                key: { (model: TripTemplate) in model.id }, dtoKey: { $0.id },
                make: { TripTemplate(id: $0.id, name: $0.name, stops: $0.stops) }
            ) { model, dto in
                model.name = dto.name
                model.origin = dto.origin
                model.stops = dto.stops
                model.preferredRideMode = dto.preferredRideMode
                model.isPreferred = dto.isPreferred
            }
        } ?? 0
        let venues = try archive.venueBindings.map { list in
            try merge(
                list, into: context, replacing: replacing,
                key: { (model: VenueBinding) in model.id }, dtoKey: { $0.id },
                make: {
                    VenueBinding(id: $0.id, matchField: $0.matchField, matchText: $0.matchText,
                                 coordinate: $0.coordinate, preferredRackID: $0.preferredRackID)
                }
            ) { model, dto in
                model.matchField = dto.matchField
                model.matchText = dto.matchText
                model.coordinate = dto.coordinate
                model.preferredRackID = dto.preferredRackID
            }
        } ?? 0
        return BackupRestoreSummary(
            profiles: profiles, tripRecords: trips, parkingSpots: spots, segmentStats: segments,
            tripTemplates: templates, venueBindings: venues
        )
    }

    private static func merge<Model: PersistentModel, DTO, Key: Hashable>(
        _ items: [DTO], into context: ModelContext, replacing: Bool,
        key: (Model) -> Key, dtoKey: (DTO) -> Key, make: (DTO) -> Model,
        update: (Model, DTO) -> Void
    ) throws -> Int {
        var existing = Dictionary(try context.fetch(FetchDescriptor<Model>()).map { (key($0), $0) },
                                  uniquingKeysWith: { first, _ in first })
        var imported: Set<Key> = []
        for dto in items {
            let id = dtoKey(dto)
            let model: Model
            if let found = existing[id] {
                model = found
            } else {
                model = make(dto)
                context.insert(model)
                existing[id] = model
            }
            update(model, dto)
            imported.insert(id)
        }
        if replacing {
            for (id, model) in existing where !imported.contains(id) { context.delete(model) }
        }
        return imported.count
    }

    private static func mergeSegments(
        _ items: [E3BackupArchive.SegmentStatDTO], into context: ModelContext, replacing: Bool
    ) throws -> Int {
        let valid = items.filter {
            TripWeekday(rawValue: $0.weekdayCode) != nil && SegmentTimeOfDay(rawValue: $0.timeOfDayCode) != nil
        }
        return try merge(
            valid, into: context, replacing: replacing,
            key: { (model: SegmentStat) in "\(model.segmentHash)|\(model.weekdayCode)|\(model.timeOfDayCode)" },
            dtoKey: { "\($0.segmentHash)|\($0.weekdayCode)|\($0.timeOfDayCode)" },
            make: {
                // Both codes were validated above.
                SegmentStat(segmentHash: $0.segmentHash,
                            weekday: TripWeekday(rawValue: $0.weekdayCode) ?? .monday,
                            timeOfDay: SegmentTimeOfDay(rawValue: $0.timeOfDayCode) ?? .morning)
            }
        ) { model, dto in
            model.emaSpeedMPH = dto.emaSpeedMPH
            model.emaWhPerMile = dto.emaWhPerMile
            model.sampleCount = dto.sampleCount
            model.speedVariance = dto.speedVariance
            model.whPerMileVariance = dto.whPerMileVariance
            model.preferenceFlags = dto.preferenceFlags
        }
    }
}
