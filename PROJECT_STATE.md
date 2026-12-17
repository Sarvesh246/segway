# E3Cockpit Project State

**Updated** 2026-12-16 · iPhone 1.1.0 (2) release candidate

## Release checks
- Single iOS 26 app and XCTest bundle. XcodeGen and build-ipa run on GitHub macOS runners.
- Run python scripts/preflight_check.py locally. Verify the exact main SHA, test counts,
  phone-layouts previews and E3Cockpit-unsigned-ipa artifact on GitHub before publishing.
- The IPA requires personal signing for sideloading. Keep credentials out of source and releases.

Validation run 49977698595 passed 148 tests with one missing hardware capture skipped.
The arm64 IPA passed package checks. No profile validation failures appeared in the run log.

## Maintenance pass
- Adaptive cockpit, parked action bar, hidden scroll indicators and clearer offline states.
- Maps setup stores the key in Keychain. Restart for the SDK and route clients to use the new key.
- Database startup retry preserves the store. Empty reserve and weight groups are optional.
- Scanner lifecycle is serialized. BLE reconnects wait for close and use the peripheral name.
- Missing live charge clears range bands. Duplicate stops no longer trap during rule construction.
- Hardware commands require confirmed zero speed. RGB attempts reserve a 30-second window.
- Simulator coverage includes preference resets, missing readings, duplicate stops and phone layouts.

## Existing features
- The shared planning engines provide trip scheduling, reachability and energy estimates.
- SwiftData stores parking, templates, history, segment statistics, rider profiles and venue bindings.
- The parking repository imports bundled campus racks and Overpass data.
- Previous portable tests cover navigation and BLE with synthetic inputs.

- Keychain pairing import, CoreBluetooth GATT bridge, ride tracking, charging guard, planning,
  intelligence, Datebook and Copilot modules are present. Consult docs/contracts for phase scope.

## Still needs device or provider evidence
- Verify upgrading the existing SwiftData store, QR scanning, GPS, idle timer, dynamic type,
  live map credentials, EventKit, Datebook sync, charge webhook and BLE disconnect/reconnect.
- Collect an iPhone crash report if instability recurs. Simulator checks cannot establish the phone crash cause.
- The register list is empty pending E3 Pro verification. Capture private schema 2 TX/RX
  vectors, replay the parity test, then bind verified telemetry and controls. Never commit secrets.
- Validate campus routing and quotas, weather and elevation providers, and replace approximate
  itinerary costs with the offline OSM graph. Verify ride history against real trips.
