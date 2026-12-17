import Foundation

struct ElevationCellKey: Hashable, Codable, Sendable {
    let gridVersion: Int
    let datasetRevision: String
    let source: ContextSource
    let row: Int
    let column: Int
}

protocol ElevationGridStoring: Sendable {
    func load(revision: String) -> [ElevationCellKey: HeightSample]
    func save(_ cells: [ElevationCellKey: HeightSample], revision: String)
}

struct FileElevationGridStore: ElevationGridStoring {
    private let fileURL: URL

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = base.appendingPathComponent("e3cockpit_elevation_grid_v1.json")
    }

    func load(revision: String) -> [ElevationCellKey: HeightSample] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([StoredEntry].self, from: data) else { return [:] }
        var out: [ElevationCellKey: HeightSample] = [:]
        for entry in entries where entry.key.source != .google {
            if entry.key.source == .campusDEM && entry.key.datasetRevision != revision { continue }
            out[entry.key] = entry.sample
        }
        return out
    }

    func save(_ cells: [ElevationCellKey: HeightSample], revision: String) {
        let entries = cells.filter { $0.key.source != .google }.map { StoredEntry(key: $0.key, sample: $0.value) }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private struct StoredEntry: Codable {
        let key: ElevationCellKey
        let sample: HeightSample
    }
}

enum ElevationCodecs {
    private struct GoogleResponse: Decodable {
        struct Result: Decodable {
            struct Location: Decodable { let lat: Double?; let lng: Double? }
            let elevation: Double?
            let location: Location?
        }
        let status: String?
        let results: [Result]?
    }

    private struct OpenMeteoResponse: Decodable {
        let elevation: [Double?]?
    }

    enum GoogleOutcome {
        case ok([Double])
        case overQueryLimit
        case denied
        case malformed
    }

    static func parseGoogle(_ data: Data, expectedCoordinates: [GeoCoordinate]) -> GoogleOutcome {
        guard let dec = try? JSONDecoder().decode(GoogleResponse.self, from: data),
              let status = dec.status else { return .malformed }
        switch status {
        case "OK":
            guard let results = dec.results, results.count == expectedCoordinates.count else { return .malformed }
            var heights: [Double] = []
            heights.reserveCapacity(results.count)
            for (i, item) in results.enumerated() {
                guard let h = item.elevation, h.isFinite,
                      let lat = item.location?.lat, let lng = item.location?.lng,
                      abs(lat - expectedCoordinates[i].latitude) <= 1e-6,
                      abs(lng - expectedCoordinates[i].longitude) <= 1e-6 else { return .malformed }
                heights.append(h)
            }
            return .ok(heights)
        case "OVER_QUERY_LIMIT", "OVER_DAILY_LIMIT":
            return .overQueryLimit
        case "REQUEST_DENIED":
            return .denied
        default:
            return .malformed
        }
    }

    static func parseOpenMeteo(_ data: Data, expectedCount: Int) throws -> [Double] {
        let dec = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
        guard let values = dec.elevation, values.count == expectedCount else {
            throw NavigationFailure.malformed
        }
        var out: [Double] = []
        out.reserveCapacity(expectedCount)
        for v in values {
            guard let v, v.isFinite else { throw NavigationFailure.malformed }
            out.append(v)
        }
        return out
    }
}
