import AppIntents
import Foundation

enum SegwayPlusRoute: Equatable, Sendable {
    case wake
    case lock
    case wakeAndUnlock
    case lockAndPark
    case navigateNextClass
    case campusPreset
    case openCockpit

    init?(url: URL) {
        guard url.scheme?.lowercased() == "segwayplus" else { return nil }
        let host = url.host?.lowercased() ?? ""
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        switch host {
        case "wake": self = .wake
        case "lock": self = .lock
        case "wake-unlock": self = .wakeAndUnlock
        case "lock-park": self = .lockAndPark
        case "next-class": self = .navigateNextClass
        case "cockpit": self = .openCockpit
        case "preset" where path == "campus": self = .campusPreset
        default: return nil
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
        } else if route == .navigateNextClass {
            Task { await dispatch(.navigateNextClass, on: appState) }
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
        case .lock:
            guard !appState.ride.data.moving else { return }
            guard await connectIfNeeded(appState), !appState.ride.data.moving else { return }
            _ = await appState.exclusive(busy: .skippedDuplicate) { await appState.setScooterLocked(true) }
        case .wakeAndUnlock:
            guard !appState.ride.data.moving else { return }
            guard await connectIfNeeded(appState), !appState.ride.data.moving else { return }
            _ = await appState.exclusive(busy: .skippedDuplicate) { await appState.wakeScooter() }
            try? await Task.sleep(for: .milliseconds(500))
            _ = await appState.exclusive(busy: .skippedDuplicate) { await appState.setScooterLocked(false) }
        case .lockAndPark:
            guard !appState.ride.data.moving else { return }
            if await connectIfNeeded(appState), !appState.ride.data.moving {
                _ = await appState.exclusive(busy: .skippedDuplicate) { await appState.setScooterLocked(true) }
            }
            appState.saveCurrentParkingSpot()
        case .navigateNextClass:
            appState.isPlannerPresented = true
            appState.emitCommandMessage("Opening route to next class", isError: false, feedback: .success)
        case .campusPreset:
            guard !appState.ride.data.moving else { return }
            guard await connectIfNeeded(appState) else { return }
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

    private func connectIfNeeded(_ appState: AppState) async -> Bool {
        await appState.bleManager.waitForConnectAttempt()
        if !appState.isBLEConnected { await appState.connectBLE() }
        return appState.isBLEConnected
    }
}

struct WakeScooterIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake E3"
    static var description: IntentDescription? { IntentDescription("Connects and wakes your parked Segway E3 Pro.") }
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

struct LockScooterIntent: AppIntent {
    static let title: LocalizedStringResource = "Lock My Scooter"
    static var description: IntentDescription? { IntentDescription("Locks your parked Segway E3 Pro over Bluetooth.") }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let appState = SegwayPlusDeepLinkCoordinator.shared.appState {
            await SegwayPlusDeepLinkCoordinator.shared.dispatch(.lock, on: appState)
            return .result(dialog: "Lock command sent to your E3 Pro.")
        }
        _ = SegwayPlusDeepLinkCoordinator.shared.handle(URL(string: "segwayplus://lock")!)
        return .result(dialog: "Opening Segway + to lock your scooter.")
    }
}

struct WakeAndUnlockComboIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake + Unlock E3"
    static var description: IntentDescription? { IntentDescription("Action Button combo: wakes and unlocks your parked scooter.") }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let appState = SegwayPlusDeepLinkCoordinator.shared.appState {
            await SegwayPlusDeepLinkCoordinator.shared.dispatch(.wakeAndUnlock, on: appState)
            return .result(dialog: "Your E3 Pro is awake and unlocked.")
        }
        _ = SegwayPlusDeepLinkCoordinator.shared.handle(URL(string: "segwayplus://wake-unlock")!)
        return .result(dialog: "Opening Segway + to wake and unlock.")
    }
}

struct LockAndParkComboIntent: AppIntent {
    static let title: LocalizedStringResource = "Lock + Save Parking Spot"
    static var description: IntentDescription? { IntentDescription("Action Button combo: locks your E3 Pro and pins its parking spot.") }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let appState = SegwayPlusDeepLinkCoordinator.shared.appState {
            await SegwayPlusDeepLinkCoordinator.shared.dispatch(.lockAndPark, on: appState)
            return .result(dialog: "Scooter locked and parking spot saved.")
        }
        _ = SegwayPlusDeepLinkCoordinator.shared.handle(URL(string: "segwayplus://lock-park")!)
        return .result(dialog: "Opening Segway + to lock and save your parking spot.")
    }
}

struct CheckRangeIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Scooter Range"
    static var description: IntentDescription? { IntentDescription("Reports your E3 Pro battery level and estimated remaining range.") }
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let appState = SegwayPlusDeepLinkCoordinator.shared.appState else {
            return .result(dialog: "Open Segway + once to connect and check live range.")
        }
        let soc = appState.ride.data.telemetry.stateOfChargePercent.value
        let range = appState.ride.data.range.value?.realistic ?? appState.ride.data.lastRange.value?.realistic
        switch (soc, range) {
        case let (s?, r?):
            return .result(dialog: "Your E3 Pro is at \(Int(s.rounded()))% battery with about \(String(format: "%.1f", r)) miles of range.")
        case let (s?, nil):
            return .result(dialog: "Your E3 Pro is at \(Int(s.rounded()))% battery.")
        default:
            return .result(dialog: "Live battery range isn’t available yet. Connect to your scooter first.")
        }
    }
}

struct WhereDidIParkIntent: AppIntent {
    static let title: LocalizedStringResource = "Where Did I Park?"
    static var description: IntentDescription? { IntentDescription("Tells you where your Segway E3 Pro was last parked.") }
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let parking = SegwayPlusDeepLinkCoordinator.shared.appState?.ride.data.parking else {
            return .result(dialog: "No saved parking spot yet.")
        }
        let time = parking.parkedAt.value?.formatted(date: .omitted, time: .shortened) ?? "recently"
        return .result(dialog: "You parked at \(parking.title) at \(time).")
    }
}

struct NavigateNextClassIntent: AppIntent {
    static let title: LocalizedStringResource = "Navigate to Next Class"
    static var description: IntentDescription? { IntentDescription("Opens Segway + and starts routing to your next scheduled class.") }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let appState = SegwayPlusDeepLinkCoordinator.shared.appState {
            await SegwayPlusDeepLinkCoordinator.shared.dispatch(.navigateNextClass, on: appState)
        } else {
            _ = SegwayPlusDeepLinkCoordinator.shared.handle(URL(string: "segwayplus://next-class")!)
        }
        return .result(dialog: "Opening route to your next class.")
    }
}

struct ApplyCampusPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Campus Preset"
    static var description: IntentDescription? { IntentDescription("Applies the Campus riding preset when parked.") }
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
    static var description: IntentDescription? { IntentDescription("Opens the live riding Cockpit HUD.") }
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
        AppShortcut(intent: LockScooterIntent(), phrases: ["Lock my scooter in \(.applicationName)"], shortTitle: "Lock Scooter", systemImageName: "lock.fill")
        AppShortcut(intent: WakeScooterIntent(), phrases: ["Wake E3 in \(.applicationName)", "Wake my scooter in \(.applicationName)"], shortTitle: "Wake E3", systemImageName: "power")
        AppShortcut(intent: CheckRangeIntent(), phrases: ["How much range do I have in \(.applicationName)"], shortTitle: "Check Range", systemImageName: "battery.75percent")
        AppShortcut(intent: WhereDidIParkIntent(), phrases: ["Where did I park in \(.applicationName)"], shortTitle: "Where I Parked", systemImageName: "mappin.and.ellipse")
        AppShortcut(intent: NavigateNextClassIntent(), phrases: ["Navigate to my next class in \(.applicationName)"], shortTitle: "Next Class", systemImageName: "graduationcap.fill")
        AppShortcut(intent: WakeAndUnlockComboIntent(), phrases: ["Wake and unlock in \(.applicationName)"], shortTitle: "Wake + Unlock", systemImageName: "lock.open.fill")
        AppShortcut(intent: LockAndParkComboIntent(), phrases: ["Lock and save parking spot in \(.applicationName)"], shortTitle: "Lock + Park", systemImageName: "parkingsign.circle.fill")
        AppShortcut(intent: ApplyCampusPresetIntent(), phrases: ["Apply Campus preset in \(.applicationName)"], shortTitle: "Campus Preset", systemImageName: "slider.horizontal.3")
        AppShortcut(intent: OpenCockpitIntent(), phrases: ["Open Cockpit in \(.applicationName)"], shortTitle: "Open Cockpit", systemImageName: "speedometer")
    }
}
