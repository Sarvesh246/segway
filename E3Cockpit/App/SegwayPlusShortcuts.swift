import AppIntents
import Foundation

enum SegwayPlusRoute: Equatable, Sendable {
    case wake
    case campusPreset
    case openCockpit

    init?(url: URL) {
        guard url.scheme?.lowercased() == "segwayplus" else { return nil }
        let host = url.host?.lowercased() ?? ""
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        switch host {
        case "wake":
            self = .wake
        case "cockpit":
            self = .openCockpit
        case "preset" where path == "campus":
            self = .campusPreset
        default:
            return nil
        }
    }
}

@MainActor
final class SegwayPlusDeepLinkCoordinator {
    static let shared = SegwayPlusDeepLinkCoordinator()
    weak var appState: AppState?
    private(set) var pendingRoute: SegwayPlusRoute?

    private init() {}

    func attach(_ appState: AppState) {
        self.appState = appState
        if let pending = pendingRoute {
            pendingRoute = nil
            receive(pending, on: appState)
        }
    }

    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard let route = SegwayPlusRoute(url: url) else { return false }
        guard let appState else {
            pendingRoute = route
            return true
        }
        receive(route, on: appState)
        return true
    }

    /// Any web page, QR code or message can open a URL, so anything that changes the scooter asks first.
    private func receive(_ route: SegwayPlusRoute, on appState: AppState) {
        if route == .openCockpit {
            appState.presentCockpit()
        } else if !appState.ride.data.moving {
            appState.pendingLinkRoute = route
        }
    }

    func dispatch(_ route: SegwayPlusRoute, on appState: AppState) async {
        switch route {
        case .openCockpit:
            appState.presentCockpit()
        case .wake:
            guard !appState.ride.data.moving else { return }
            guard await connectIfNeeded(appState), !appState.ride.data.moving else { return }
            _ = await appState.exclusive(busy: .skippedDuplicate) { await appState.wakeScooter() }
        case .campusPreset:
            guard !appState.ride.data.moving else { return }
            guard await connectIfNeeded(appState) else { return }
            // Right after connecting, the first speed reading may not have arrived yet.
            for _ in 0..<20 where !appState.ride.data.stopped && !appState.ride.data.moving {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard appState.isBLEConnected, appState.ride.data.stopped, !appState.controlBusy else {
                appState.emitCommandMessage("Stop completely, then apply Campus again.", isError: true, feedback: .error)
                return
            }
            let outcome = await appState.ride.automation.applyPreset(.campus, ride: appState.ride)
            if case .verified = outcome {
                appState.emitCommandMessage("Campus preset applied", isError: false, feedback: .success)
            } else {
                appState.emitCommandMessage("Campus preset wasn’t confirmed.", isError: true, feedback: .error)
            }
        }
    }

    /// Joins an auto-connect already running instead of silently dropping the request.
    private func connectIfNeeded(_ appState: AppState) async -> Bool {
        await appState.bleManager.waitForConnectAttempt()
        if !appState.isBLEConnected { await appState.connectBLE() }
        return appState.isBLEConnected
    }
}

struct WakeScooterIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake Scooter"
    static var description: IntentDescription? {
        IntentDescription("Connects and wakes your parked Segway E3 Pro.")
    }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if let appState = SegwayPlusDeepLinkCoordinator.shared.appState {
            await SegwayPlusDeepLinkCoordinator.shared.dispatch(.wake, on: appState)
        } else {
            _ = SegwayPlusDeepLinkCoordinator.shared.handle(URL(string: "segwayplus://wake")!)
        }
        return .result()
    }
}

struct ApplyCampusPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Campus Preset"
    static var description: IntentDescription? {
        IntentDescription("Applies the Campus riding preset when parked.")
    }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if let appState = SegwayPlusDeepLinkCoordinator.shared.appState {
            await SegwayPlusDeepLinkCoordinator.shared.dispatch(.campusPreset, on: appState)
        } else {
            _ = SegwayPlusDeepLinkCoordinator.shared.handle(URL(string: "segwayplus://preset/campus")!)
        }
        return .result()
    }
}

struct OpenCockpitIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Cockpit"
    static var description: IntentDescription? {
        IntentDescription("Opens the live riding Cockpit HUD.")
    }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if let appState = SegwayPlusDeepLinkCoordinator.shared.appState {
            await SegwayPlusDeepLinkCoordinator.shared.dispatch(.openCockpit, on: appState)
        } else {
            _ = SegwayPlusDeepLinkCoordinator.shared.handle(URL(string: "segwayplus://cockpit")!)
        }
        return .result()
    }
}

struct SegwayPlusShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WakeScooterIntent(),
            phrases: ["Wake my scooter in \(.applicationName)"],
            shortTitle: "Wake Scooter",
            systemImageName: "power"
        )
        AppShortcut(
            intent: ApplyCampusPresetIntent(),
            phrases: ["Apply Campus preset in \(.applicationName)"],
            shortTitle: "Campus Preset",
            systemImageName: "graduationcap"
        )
        AppShortcut(
            intent: OpenCockpitIntent(),
            phrases: ["Open Cockpit in \(.applicationName)"],
            shortTitle: "Open Cockpit",
            systemImageName: "speedometer"
        )
    }
}
