import Foundation

/// Structured results shown under a reply, so numbers are read at a glance instead of in prose.
struct CopilotReading: Identifiable, Sendable {
    var id: String { label }
    let label: String
    let icon: String
    let value: ProvenancedValue<String>
}

struct CopilotReportSection: Identifiable, Sendable {
    var id: String { title }
    let title: String
    let icon: String
    let rows: [CopilotReading]
}

struct CopilotScooterReport: Sendable {
    let battery: ProvenancedValue<Double>
    /// Typical range, already in the rider's units.
    let range: ProvenancedValue<Double>
    let rangeUnit: String
    let chips: [String]
    let sections: [CopilotReportSection]
    let cellVolts: [Double]
}

struct CopilotPlace: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let coordinate: GeoCoordinate
    let distance: String?
    var reachable: Bool? = nil
}

struct CopilotRideRow: Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let distance: String
    let minutes: Int?
}

enum CopilotCard: Sendable {
    case report(CopilotScooterReport)
    case places([CopilotPlace])
    case rides([CopilotRideRow])
    case status(CopilotCommand, CopilotCommandResult)
    /// Offered when the model proposes a change the rider didn't clearly ask for.
    case confirm(CopilotCommand)
}

struct CopilotAttachment: Identifiable, Sendable {
    var id = UUID()
    var card: CopilotCard
}
