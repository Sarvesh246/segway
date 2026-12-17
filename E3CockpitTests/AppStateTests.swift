import Foundation
import XCTest
@testable import E3Cockpit

final class AppStateTests: XCTestCase {
    @MainActor
    func testDisconnectTransitionsMeasuredTelemetryToStale() {
        let appState = AppState()
        let measuredAt = Date(timeIntervalSince1970: 1_700_000_000)
        var telemetry = ScooterTelemetry.unavailable(reason: "Init")
        telemetry.stateOfChargePercent = .measured(82, at: measuredAt)
        telemetry.speedMPH = .measured(0, at: measuredAt)
        telemetry.isLocked = .measured(false, at: measuredAt)

        appState.applyLiveTelemetry(telemetry, tx: 4, rx: 3, rttMs: 18.5)
        XCTAssertTrue(appState.isBLEConnected)
        XCTAssertEqual(appState.txCounter.value, 4)
        XCTAssertEqual(appState.rxCounter.value, 3)

        appState.handleBLEDisconnected(at: measuredAt.addingTimeInterval(10), reason: "Link lost")
        XCTAssertFalse(appState.isBLEConnected)
        XCTAssertEqual(appState.ride.data.telemetry.stateOfChargePercent, .stale(82, lastMeasured: measuredAt))
        XCTAssertEqual(appState.ride.data.telemetry.isLocked, .stale(false, lastMeasured: measuredAt))
    }

    @MainActor
    func testAutoSwitchOverTwoMPHAndRGBCooldown() {
        let appState = AppState()
        XCTAssertEqual(appState.routeMode, .parked)

        var telemetry = ScooterTelemetry.unavailable(reason: "Init")
        telemetry.speedMPH = .measured(3.5, at: .now)
        appState.applyLiveTelemetry(telemetry)
        XCTAssertEqual(appState.routeMode, .cockpit)
        XCTAssertTrue(appState.isWriteLocked)

        let rgb = RGBUnderglow(red: 96, green: 165, blue: 250)
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(appState.canWriteRGB(rgb, now: t0))
        XCTAssertFalse(ParkedAction.Drawer.homeCases.contains(.developer))
        XCTAssertTrue(ParkedAction.Drawer.homeCases.contains(.settings))
    }
}
