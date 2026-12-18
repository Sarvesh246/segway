import Foundation
import SwiftUI
#if canImport(CoreBluetooth)
import CoreBluetooth
import UIKit
#endif

extension ScooterBLEConnectionManager {
    func handleScenePhase(_ phase: ScenePhase, appState: AppState, keepAliveForRide: Bool) {
        lastAppState = appState
        #if canImport(CoreBluetooth)
        switch phase {
        case .background:
            isInBackground = true
            // Proximity Unlock must never act on a reading from before the app was hidden.
            appState.ride.proximity.resetRSSI(reason: "App in background")
            guard !keepAliveForRide else { return }
            cancelAutoReconnect()
            if appState.isBLEConnected {
                isPollingPaused = true
                monitorTask?.cancel()
                monitorTask = nil
                bgLink.pauseRSSIPoll()
                Task { await actor.pauseForBackground() }
            } else if !isConnecting,
                      let savedID = activeDeviceID ?? (try? KeychainCredentialStore.shared.peripheralUUID()),
                      shouldRecover(appState) {
                bgLink.queuePendingBackgroundConnect(device: savedID)
            }
        case .active:
            isInBackground = false
            if appState.isBLEConnected {
                if isPollingPaused {
                    isPollingPaused = false
                    bgLink.resumeRSSIPoll()
                    Task { await actor.resumeFromBackground() }
                }
                if monitorTask == nil { startSessionMonitor(appState: appState) }
            }
        case .inactive:
            break
        @unknown default:
            break
        }
        #endif
    }

    #if canImport(CoreBluetooth)
    func handleUnexpectedDisconnect(deviceID: UUID) {
        guard let appState = lastAppState else { return }
        let willRecover = shouldRecover(appState)
        if appState.isBLEConnected {
            isPollingPaused = false
            monitorTask?.cancel()
            monitorTask = nil
            connectionPhase = willRecover ? .reconnecting : .disconnected
            appState.handleBLEDisconnected(reason: disconnectReason(willRecover: willRecover))
        }
        guard willRecover else { return }
        if isInBackground {
            bgLink.queuePendingBackgroundConnect(device: deviceID)
        } else {
            scheduleAutoReconnect(appState: appState)
        }
    }

    func handleRestoredPeripheral(deviceID: UUID, state: CBPeripheralState) {
        activeDeviceID = deviceID
        guard state == .connected || state == .connecting else { return }
        reconnectRestored(deviceID)
    }

    func handleBackgroundConnect(deviceID: UUID) {
        activeDeviceID = deviceID
        reconnectRestored(deviceID)
    }

    /// Cold launches can deliver these before SwiftUI reports a scene phase.
    private func reconnectRestored(_ deviceID: UUID) {
        if UIApplication.shared.applicationState == .background { isInBackground = true }
        guard let appState = lastAppState, !isConnecting else {
            pendingRestoredDevice = deviceID
            return
        }
        guard !appState.isBLEConnected, shouldRecover(appState) else { return }
        Task {
            guard await actor.session == nil else { return }
            await connect(to: deviceID, appState: appState, silentIfUnpaired: true, retrying: true)
        }
    }
    #endif
}
