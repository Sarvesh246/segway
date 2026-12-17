# E3Cockpit Project State (keep to ~40 lines)

**Phase:** Phase 1 BLE code audited and Milestone Audit 1 remediated. Phase 0 hardware evidence and the iOS gate are pending.
**Updated:** 2026-12-16

## Done
- App scaffold, rules, skills, preflight, XcodeGen, CI workflow and offline protocol spec.
- Shared provenance, telemetry, parking, planning, ride log, learning, intelligence and Datebook models. All six SwiftData entities are registered.
- Main-actor screen state, disconnected and sample previews, and model, provenance and preview XCTest coverage.
- Parking repository imports the bundled OSM and Texas A&M rack fixture and Overpass data, deduplicates racks, saves edits and ranks nearby options.
- Parked dashboard previews, ground-only RGB using the unlit base, deck and fork finishes, Google Maps bridge and missing-key setup message.
- Cockpit HUD, motion locks, telemetry source labels, rack/walk guidance and previews. Dashboard opens the range map and trip sheet with campus planning previews.
- Parked controls, battery and intelligence drawers with local settings, opt-in Shortcuts webhook, SwiftData edits and chart previews.
- Both orbs use CopilotProvider, Google Places/Routes, parking history and EventKit. TripEngine solves deadlines and reserve, and accepted plans open in the planner. RouteGuidance handles GPS, rack walks, next and end.
- Portable Swift 6 checks passed for models, parking, HUD, preview routing, drawers and provider flows with simulated platform dependencies. Preflight enforces the 250-line cap.
- Fixed BLE lifecycle and FIFO waiters, authenticated reply matching, and one-shot repair authorization.
- Added BLE XCTest coverage and Phase 0 fixture schema 2 with TX and RX ciphertext and reference MACs.
- Swift 6.2 Linux BLE harness with an OpenSSL-backed CommonCrypto shim passed 14 tests and skipped the empty hardware fixture. Synthetic schema 2 replay passed separately.
- KeychainCredentialStore with kSecAttrAccessibleAfterFirstUnlock and segway-ninebot-ble QR parser, AppState router/BLE lifecycle, E3CockpitApp Keychain GMSServices init, CredentialImportSheet, RegisterLabView, and ParkedDashboardView quick-control/developer wiring.
- Milestone Audit 1 remediation complete: extracted `ScooterBLETransport.swift`, hardened BLE repair/handshake/queue invariants, removed fabricated telemetry/register readbacks in `AppState` and `RegisterLabView`, and aligned stale provenance styling in Parked views.

## Waiting on input
- [ ] `docs/IMPLEMENTATION_PLAN.md`: paste the master spec.
- [ ] Confirm register addresses and conversion rules on the E3 Pro before binding live decoders.
- [ ] Capture a private Gen2 schema 2 fixture and replay it locally with the derived session key.
- [ ] Configure GOOGLE_MAPS_API_KEY for Maps SDK for iOS, Places API (New) and Routes API.
- [ ] Push to GitHub and confirm the first `build-ipa` run is green.

## Open risks
- Classes use remaining timed Calendar events today. Errands use incomplete reminders
  due this week. Plans and declines last for the ride session. No live provider test yet.
- WeatherKit needs a paid Apple Developer membership; a free sideload cannot use it.
  Decide before weather work: pay, or use another weather source.
- Real BLE captures can reveal the pairing password. Sanitize vectors before committing.
- iOS compilation, fixture bundling, photo storage, and SwiftData round-trip tests
  await the first macOS CI run.

## Next
1. Run the macOS build and model tests when the repository is connected to CI.
2. Implement the CoreBluetooth GATT bridge and verify close ordering and fresh challenge behavior
   on the E3 Pro. Wire telemetry and parked actions after hardware verification.
3. Check previews, idle timer restoration, light compositing, Maps and dynamic type on iOS 26.
   Verify HUD touch targets and motion locks on device.
4. Verify Google API access, EventKit permissions, campus rack coverage and GPS handoffs
   on iOS. Validate calendar scope and weekly errand ordering with real schedules.
5. Validate drawer previews, schema migration, charge webhook and idle timer on iOS.
   Supply measured TripRecord.distanceMiles, consume preferred templates and connect
   local control preferences to verified BLE capabilities after Phase 0.
