# E3Cockpit Project State

**Updated** 2026-12-17 · Segway + for iPhone 1.1.3 (5)

## Pairing
- Import a serial and password link using the secure field. The serial is the fallback BLE name.
- Discovery checks connected peripherals and both Bluetooth names. Uncertain matches need selection.
- Confirmed serial match and stored-password authentication on the parked E3 Pro from Windows.
- Poll speed from rest, publish charge, voltage, odometer, cell groups, ambient lighting state and all four modes. Authenticated
  notifications advance the counter. Fully sent reads get one retry with a new counter.
- Scoped Drive ambient effect WRITE_NR (0x208B) validates fresh zero speed, master enabled, no duplicates, and a persisted 30-second cooldown, then verifies via 350ms readback.
- Hardware A/B verification on the parked E3 Pro confirmed Eco/Drive/Sport ride modes (0x2075: 3/1/2), Master ambient (0x208D: 0/1), Eco ambient (0x208A: Breathing=1, Flowing=2), Sport ambient (0x208C: Breathing=1, Rainbow=3), Tail Light Mode (0x207A: Flashing=0, Always On=1), Guard Mode (0x20B2 bit 0x0002), charge cycles (0x0759), controller temperature (0x203E), and dual BMS temperatures (0x0796).

## Branding
- Segway + uses the silver road emblem with a central plus in Assets.xcassets/AppIcon.
- Keep the E3Cockpit target, com.e3cockpit.app bundle ID and Keychain services stable across upgrades.

## Release checks
- Single iOS 26 app and XCTest bundle. XcodeGen and build-ipa run on GitHub macOS runners.
- Run python scripts/preflight_check.py locally. Verify the exact main SHA, test counts,
  phone-layouts previews and E3Cockpit-unsigned-ipa artifact on GitHub before publishing.
- The IPA requires personal signing for sideloading. Keep credentials out of source and releases.

Previous release validation run 49979466666 passed 148 tests with one missing hardware capture skipped.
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
- Verify nonzero speed scale on a real trip, replay private schema 2 TX/RX vectors and verify
  lock, lamp, ride mode and Eco/Sport/master ambient commands before sending them. The light mode field
  stayed zero with the lamp both on and off. Keep credentials and session material private.
- Validate campus routing and quotas, weather and elevation providers, and replace approximate
  itinerary costs with the offline OSM graph. Verify ride history against real trips.
