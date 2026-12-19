import Foundation

/// Somewhere in the app Copilot can take the rider.
enum CopilotScreen: String, CaseIterable, Sendable {
    case home, cockpit, maps, search, planner, controls, battery, history, settings, pairing

    var title: String {
        switch self {
        case .home: "Home"
        case .cockpit: "Cockpit"
        case .maps: "Maps"
        case .search: "Search"
        case .planner: "Trip planner"
        case .controls: "Controls & lights"
        case .battery: "Battery & charging"
        case .history: "Ride history"
        case .settings: "Settings"
        case .pairing: "Pairing"
        }
    }
}

/// Everything Copilot can do on the rider's behalf. Scooter writes still pass through the same
/// zero-speed, readback and cooldown checks as the buttons.
enum CopilotCommand: Equatable, Sendable {
    case lock, unlock, powerOn, powerOff
    case deckLights(Bool)
    case lightEffect(AmbientEffect, RideMode?)
    case tailLight(TailLightMode)
    case kickStart(Double)
    case traction(Bool)
    case recovery(String)
    case preset(VehicleAutomationService.Preset)
    case connect, releaseToSegway
    case open(CopilotScreen)
    case navigate(String)
    case units(metric: Bool)
    case voice(VoiceGuidanceMode)
    case keepScreenOn(Bool)
    case endRoute, nextStop
    case savePlace(String)

    var title: String {
        switch self {
        case .lock: "Lock scooter"
        case .unlock: "Unlock scooter"
        case .powerOn: "Turn on scooter"
        case .powerOff: "Turn off scooter"
        case .deckLights(let on): on ? "Deck lights on" : "Deck lights off"
        case .lightEffect(let effect, _): "\(effect.label) lights"
        case .tailLight(let mode): "Tail light: \(mode.label)"
        case .kickStart(let mph): "Kick-start at \(mph.formatted()) mph"
        case .traction(let on): on ? "Traction control on" : "Traction control off"
        case .recovery(let level): "\(level) energy recovery"
        case .preset(let preset): "\(preset.rawValue) preset"
        case .connect: "Connect scooter"
        case .releaseToSegway: "Hand off to Segway app"
        case .open(let screen): "Open \(screen.title)"
        case .navigate(let query): "Find “\(query)”"
        case .units(let metric): metric ? "Use kilometers" : "Use miles"
        case .voice(let mode): "Voice guidance: \(mode.label)"
        case .keepScreenOn(let on): on ? "Keep screen on" : "Let screen sleep"
        case .endRoute: "End route"
        case .nextStop: "Next stop"
        case .savePlace(let name): "Save \(name)"
        }
    }

    var icon: String {
        switch self {
        case .lock: "lock.fill"
        case .unlock: "lock.open.fill"
        case .powerOn, .powerOff: "power"
        case .deckLights, .lightEffect: "sparkles"
        case .tailLight: "light.beacon.max"
        case .kickStart: "speedometer"
        case .traction: "road.lanes"
        case .recovery: "arrow.triangle.2.circlepath"
        case .preset: "bolt.badge.checkmark"
        case .connect, .releaseToSegway: "antenna.radiowaves.left.and.right"
        case .open: "arrow.up.forward.app"
        case .navigate: "map.fill"
        case .units: "ruler"
        case .voice: "speaker.wave.2.fill"
        case .keepScreenOn: "sun.max.fill"
        case .endRoute: "xmark.octagon.fill"
        case .nextStop: "forward.end.fill"
        case .savePlace: "mappin.and.ellipse"
        }
    }
}

struct CopilotCommandResult: Equatable, Sendable {
    var success: Bool
    var message: String
    static func done(_ message: String) -> Self { .init(success: true, message: message) }
    static func failed(_ message: String) -> Self { .init(success: false, message: message) }
}

/// A request for the map to open a search or a chosen place.
struct MapRequest: Identifiable, Equatable, Sendable {
    var id = UUID()
    var query: String?
    var destination: StopNode?
}

/// The app side of Copilot: the only thing that can change the scooter or move between screens.
@MainActor
protocol CopilotAgentHost: AnyObject {
    func run(_ command: CopilotCommand) async -> CopilotCommandResult
    func show(place: StopNode)
    func controllerSettings() async -> ScooterControllerSettings?
}
