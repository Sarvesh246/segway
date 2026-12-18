import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum BackupImportMode: String, CaseIterable, Sendable {
    case merge = "Merge"
    case replace = "Replace"
}

struct BackupRestoreSummary: Equatable, Sendable {
    let profiles: Int
    let tripRecords: Int
    let parkingSpots: Int
    let segmentStats: Int
    var tripTemplates = 0
    var venueBindings = 0
}

enum BackupError: LocalizedError {
    case unsupportedSchema(Int)
    case invalidPhoto(String)
    case fileTooLarge

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let version):
            return "Unsupported backup version (\(version))."
        case .invalidPhoto(let rack):
            return "The photo for \(rack) is damaged or too large."
        case .fileTooLarge:
            return "That file is too large to be a Segway + backup."
        }
    }
}

@MainActor
enum SwiftDataBackupService {
    static func exportJSON(from context: ModelContext) throws -> Data {
        let profiles = try context.fetch(FetchDescriptor<IntelligenceProfile>()).map {
            E3BackupArchive.ProfileDTO(
                id: $0.id,
                energyBaselines: $0.energyBaselines,
                usableCapacityWh: $0.usableCapacityWh,
                capacityHistory: $0.capacityHistory,
                seasonalEnergyBins: $0.seasonalEnergyBins,
                prepOverhead: $0.prepOverhead,
                exitOverhead: $0.exitOverhead,
                routines: $0.routines,
                tradeOffWeights: $0.tradeOffWeights,
                adaptiveReserve: $0.adaptiveReserve,
                chargingWindows: $0.chargingWindows,
                learningVarianceData: $0.learningVarianceData
            )
        }
        let trips = try context.fetch(FetchDescriptor<TripRecord>()).map {
            E3BackupArchive.TripRecordDTO(
                id: $0.id,
                rideStartedAt: $0.rideStartedAt,
                predicted: $0.predicted,
                actual: $0.actual,
                distanceMiles: $0.distanceMiles,
                hashedSegmentIDs: $0.hashedSegmentIDs,
                weather: $0.weather,
                rideMode: $0.rideMode,
                context: $0.context,
                parkingSpotID: $0.parkingSpotID,
                lockDuration: $0.lockDuration,
                walkDuration: $0.walkDuration,
                visitedPlaceIDs: $0.visitedPlaceIDs
            )
        }
        let spots = try context.fetch(FetchDescriptor<ParkingSpot>()).map {
            E3BackupArchive.ParkingSpotDTO(
                id: $0.id,
                source: $0.source,
                name: $0.name,
                coordinate: $0.coordinate,
                capacity: $0.capacity,
                rackType: $0.rackType,
                isCovered: $0.isCovered,
                localPhotoFilename: $0.localPhotoFilename,
                localPhotoData: $0.localPhotoData,
                nearbyBuildingKey: $0.nearbyBuildingKey,
                buildingFavoriteKey: $0.buildingFavoriteKey,
                walkDestinationKey: $0.walkDestinationKey,
                estimatedWalkDuration: $0.estimatedWalkDuration,
                zoneRule: $0.zoneRule,
                parkingRestriction: $0.parkingRestriction,
                importAliases: $0.importAliases,
                coordinateBeforeCorrection: $0.coordinateBeforeCorrection,
                isHidden: $0.isHidden
            )
        }
        let segments = try context.fetch(FetchDescriptor<SegmentStat>()).map {
            E3BackupArchive.SegmentStatDTO(
                segmentHash: $0.segmentHash,
                weekdayCode: $0.weekdayCode,
                timeOfDayCode: $0.timeOfDayCode,
                emaSpeedMPH: $0.emaSpeedMPH,
                emaWhPerMile: $0.emaWhPerMile,
                sampleCount: $0.sampleCount,
                speedVariance: $0.speedVariance,
                whPerMileVariance: $0.whPerMileVariance,
                preferenceFlags: $0.preferenceFlags
            )
        }
        let templates = try context.fetch(FetchDescriptor<TripTemplate>()).map {
            E3BackupArchive.TripTemplateDTO(
                id: $0.id, name: $0.name, origin: $0.origin, stops: $0.stops,
                preferredRideMode: $0.preferredRideMode, isPreferred: $0.isPreferred
            )
        }
        let venues = try context.fetch(FetchDescriptor<VenueBinding>()).map {
            E3BackupArchive.VenueBindingDTO(
                id: $0.id, matchField: $0.matchField, matchText: $0.matchText,
                coordinate: $0.coordinate, preferredRackID: $0.preferredRackID
            )
        }
        let archive = E3BackupArchive(
            profiles: profiles,
            tripRecords: trips,
            parkingSpots: spots,
            segmentStats: segments,
            tripTemplates: templates,
            venueBindings: venues
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(archive)
    }
}

struct BackupJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = Data()) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
