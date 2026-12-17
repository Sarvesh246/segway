# E3Cockpit Project State (keep to ~40 lines)

**Phase:** Phase 1 BLE code audited and Milestone Audit 1 remediated. Phase 0 hardware evidence and the iOS gate are pending.
**Updated:** 2026-12-16

## Done
- Added the three offline Phase 5 planning engines over injected local costs. Swift 6.2.4 strict-concurrency Linux harness passed 18 engine tests and 5 energy regressions.
- Phase 3 navigation clients audited. Fixed structured quota failover, failed-flight cleanup, same-cell weather refresh sharing, page-token escaping, redirect handling and malformed route geometry.
- Implemented `EnergyPredictor` in `ScooterRouter`'s energy contract with round-trip estimates, range bands, reserve coaching, steep grades and Stage 7 inputs. Swift 6.2 strict-concurrency navigation harness passed 13 tests.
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
- Implemented `LiveTripTracker`, `ProximityManager`, `ChargingGuardService`, and `VehicleAutomationService` with matching XCTests, and wired them into `CockpitHUDView`, `ControlsPresetsSheet`, `BatteryHealthView`, `ParkedDashboardView`, `ChargingSettings`, `RootView`, and `AppState`.
- Implemented `DetourEngine` + `GoogleDetourPlacesClient` (Essentials/Pro `X-Goog-FieldMask` only) and `Stage6PlanningHost` + `ItineraryLocalCosts`, wiring `ReachabilityEngine`, `DetourEngine`, `MultiStopPlanner`, `FeasibilitySolver`, and SwiftData `TripTemplate` dynamic launch recalculation into `ScooterMapView` and `MultiStopPlannerSheet` with `DetourEngineTests` and `Stage6PlanningHostTests`.
- Implemented the first 3 Phase 6 statistical intelligence modules under `E3Cockpit/Intelligence/` (`IntelligenceCoordinator`, `SegmentPerformanceStore`, `PersonalETAModel`) with matching XCTests (`IntelligenceCoordinatorTests`, `SegmentPerformanceStoreTests`, `PersonalETAModelTests`).
- Implemented `PersonalEnergyModel`, `DecisionAndReserveModel`, `ChargingAndAgingModel`, and read-only `IntelligenceSnapshotAdapter` wired into `EnergyPredictor` and `MultiStopPlanner`, with matching XCTests.
- Implemented the remaining 4 Phase 6 Intelligence modules (`ParkingIntelligenceModel`, `DeparturePrepModel`, `RoutineAndContextEngine`, `ModelAccuracyTracker`) with matching XCTests, and wired all 10 modules into `IntelligenceDashboardView` and `IntelligenceSections` with SwiftData persistence and granular per-model resets.
- Implemented Feature 29 Datebook integration under `E3Cockpit/Integrations/` (`DatebookAPIClient`, `DatebookSyncService`) with Keychain token auth, gated `isWriteBackEnabled` reminder write-back, foreground + `BGAppRefreshTask` delta sync, and one-time `VenueBinding` prompts with matching XCTests.
- Implemented `DatebookItineraryBuilder` and `CrossDayErrandOptimizer` with matching XCTests, and wired both into `ParkedSnapshot`, `ParkedContextualCard`, and `AppState` for `Next departure`, `Plugged in` tonight charging prompts, and `Plan across days` errand cards.
- Implemented Phase 8 AI Mobility Copilot (`CopilotToolSchemas`, `CopilotToolHandlers`, `CopilotPlanningHandlers`, `CopilotToolRegistry`, `DestinationDiscoveryService`, `LocationMemoryEngine`, `ExplanationBuilder`, `MobilityCopilotService`) wired into `CopilotSheetView` with matching XCTests.

## Waiting on input
- [ ] `docs/IMPLEMENTATION_PLAN.md`: paste the master spec.
- [ ] Confirm register addresses and conversion rules on the E3 Pro before binding live decoders.
- [ ] Capture a private Gen2 schema 2 fixture and replay it locally with the derived session key.
- [ ] Configure GOOGLE_MAPS_API_KEY for Maps SDK for iOS, Places API (New) and Routes API.
- [x] Resolved the `CredentialImportSheet.swift:165` Swift 6 concurrency error; pushing to `main` to validate on iOS CI (`build-ipa`).

## Open risks
- Classes use remaining timed Calendar events today. Errands use incomplete reminders
  due this week. Plans and declines last for the ride session. No live provider test yet.
- Phase 3 needs Google Weather and Elevation API configuration, quota limits and a licensed campus DEM.
  Verify live failover, billed SKU, Open-Meteo eligibility, attribution and cache expiry before release.
- Real BLE captures can reveal the pairing password. Sanitize vectors before committing.
- iOS compilation, fixture bundling, photo storage, and SwiftData round-trip tests
  await the first macOS CI run.

## Next
- Phase 5 engine follow-up: wire the offline OSM cost-pack producer and planning actor, migrate map and legacy planner callers, and run the iOS 26 CI gate.
1. Run the macOS build and model tests. Adopt Phase 3 route reports in `TripEngine` and the reachability UI.
2. Implement the CoreBluetooth GATT bridge and verify close ordering and fresh challenge behavior
   on the E3 Pro. Wire telemetry and parked actions after hardware verification.
3. Check previews, idle timer restoration, light compositing, Maps and dynamic type on iOS 26.
   Verify HUD touch targets and motion locks on device.
4. Verify Google API access, EventKit permissions, campus rack coverage and GPS handoffs
   on iOS. Validate calendar scope and weekly errand ordering with real schedules.
5. Validate drawer previews, schema migration, charge webhook and idle timer on iOS.
   Supply measured TripRecord.distanceMiles, consume preferred templates and connect
   local control preferences to verified BLE capabilities after Phase 0.
