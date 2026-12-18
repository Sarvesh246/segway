import Foundation

enum DataProvenance: Codable, Equatable, Sendable {
    case measured(Date)
    /// Confidence is on a 0...1 scale. Zero samples is valid for a prior.
    case estimated(confidence: Double, sampleCount: Int)
    case stale(lastMeasured: Date)
    case unavailable(reason: String)
}

struct ProvenancedValue<T: Sendable>: Sendable {
    let value: T?
    private let storedProvenance: StoredProvenance

    var provenance: DataProvenance {
        storedProvenance.decoded ?? .unavailable(reason: "Invalid provenance metadata")
    }

    private init(value: T?, provenance: DataProvenance) {
        self.value = value
        self.storedProvenance = StoredProvenance(provenance)
    }

    static func measured(_ value: T, at date: Date) -> Self {
        Self(value: value, provenance: .measured(date))
    }

    static func estimated(_ value: T, confidence: Double, sampleCount: Int) -> Self {
        Self(value: value, provenance: .estimated(confidence: confidence, sampleCount: sampleCount))
    }

    func expiring(after seconds: TimeInterval, now: Date) -> Self {
        // A few seconds of clock adjustment mustn't turn a fresh reading stale.
        guard case .measured(let stamp) = provenance, let value,
              !(-5...max(0, seconds)).contains(now.timeIntervalSince(stamp)) else { return self }
        return .stale(value, lastMeasured: stamp)
    }

    static func stale(_ value: T, lastMeasured: Date) -> Self {
        Self(value: value, provenance: .stale(lastMeasured: lastMeasured))
    }

    static func unavailable(reason: String) -> Self {
        Self(value: nil, provenance: .unavailable(reason: reason))
    }

    func map<U: Sendable>(_ transform: (T) throws -> U) rethrows -> ProvenancedValue<U> {
        ProvenancedValue<U>(value: try value.map(transform), provenance: provenance)
    }

    /// iOS 26 SwiftData can infer a schema from these fields.
    private struct StoredProvenance: Codable, Equatable, Sendable {
        var kind: String
        var date: Date?
        var confidence: Double?
        var sampleCount: Int?
        var reason: String?

        init(_ provenance: DataProvenance) {
            switch provenance {
            case .measured(let date):
                self.kind = "measured"
                self.date = date
            case .estimated(let confidence, let sampleCount):
                self.kind = "estimated"
                self.confidence = confidence
                self.sampleCount = sampleCount
            case .stale(let date):
                self.kind = "stale"
                self.date = date
            case .unavailable(let reason):
                self.kind = "unavailable"
                self.reason = reason
            }
        }

        var decoded: DataProvenance? {
            switch kind {
            case "measured":
                return date.map { .measured($0) }
            case "estimated":
                guard let confidence, let sampleCount else { return nil }
                return .estimated(confidence: confidence, sampleCount: sampleCount)
            case "stale":
                return date.map { .stale(lastMeasured: $0) }
            case "unavailable":
                return reason.map { .unavailable(reason: $0) }
            default:
                return nil
            }
        }
    }
}

extension ProvenancedValue: Equatable where T: Equatable {}

extension ProvenancedValue: Codable where T: Codable {
    private enum CodingKeys: String, CodingKey {
        case value, storedProvenance
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let storage = try container.decode(StoredProvenance.self, forKey: .storedProvenance)
        guard let provenance = storage.decoded else {
            throw DecodingError.dataCorruptedError(
                forKey: .storedProvenance, in: container, debugDescription: "Invalid provenance metadata."
            )
        }
        if case .unavailable = provenance {
            if container.contains(.value), try !container.decodeNil(forKey: .value) {
                throw DecodingError.dataCorruptedError(
                    forKey: .value, in: container,
                    debugDescription: "An unavailable observation cannot carry a value."
                )
            }
            self.init(value: nil, provenance: provenance)
        } else {
            self.init(value: try container.decode(T.self, forKey: .value), provenance: provenance)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(storedProvenance, forKey: .storedProvenance)
        try container.encodeIfPresent(value, forKey: .value)
    }
}
