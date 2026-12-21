import Foundation

/// A single scrubbed telemetry sample for a completed ride's interactive chart + map replay.
struct RideReplaySample: Identifiable, Codable, Equatable, Sendable {
    var id: Int { index }
    let index: Int
    let timestamp: Date
    let elapsedSeconds: Double
    let latitude: Double
    let longitude: Double
    let speedMPH: Double
    let powerWatts: Double
    let voltageVolts: Double
    let gradePercent: Double
    let batteryPercent: Double?

    var coordinate: GeoCoordinate { GeoCoordinate(latitude: latitude, longitude: longitude) }
}

/// Persists compact per-trip replay traces and exports standards-compliant GPX 1.1 files.
enum TripReplayCodec {
    private static func traceURL(for tripID: UUID) -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let folder = dir.appendingPathComponent("TripTraces", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(tripID.uuidString).json")
    }

    static func saveSamples(_ samples: [RideReplaySample], for tripID: UUID) {
        guard !samples.isEmpty, let url = traceURL(for: tripID) else { return }
        if let data = try? JSONEncoder().encode(samples) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadSamples(for tripID: UUID) -> [RideReplaySample] {
        guard let url = traceURL(for: tripID),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([RideReplaySample].self, from: data) else {
            return []
        }
        return decoded
    }

    static func exportGPX(tripName: String, samples: [RideReplaySample]) -> String {
        let iso = ISO8601DateFormatter()
        let safeName = xmlEscape(tripName)
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<gpx version=\"1.1\" creator=\"Segway +\" xmlns=\"http://www.topografix.com/GPX/1/1\">",
            "  <trk>",
            "    <name>\(safeName)</name>",
            "    <trkseg>"
        ]
        for s in samples where s.coordinate.isValid {
            lines.append("      <trkpt lat=\"\(String(format: "%.6f", s.latitude))\" lon=\"\(String(format: "%.6f", s.longitude))\">")
            lines.append("        <time>\(iso.string(from: s.timestamp))</time>")
            lines.append("        <extensions><speed_mph>\(String(format: "%.1f", s.speedMPH))</speed_mph><watts>\(String(format: "%.0f", s.powerWatts))</watts><volts>\(String(format: "%.2f", s.voltageVolts))</volts></extensions>")
            lines.append("      </trkpt>")
        }
        lines.append("    </trkseg>")
        lines.append("  </trk>")
        lines.append("</gpx>")
        return lines.joined(separator: "\n")
    }

    static func writeTempGPX(tripID: UUID, tripName: String, samples: [RideReplaySample]) -> URL? {
        let gpx = exportGPX(tripName: tripName, samples: samples)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SegwayPlus-\(tripID.uuidString.prefix(8)).gpx")
        do {
            try gpx.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private static func xmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
