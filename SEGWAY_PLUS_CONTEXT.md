# Segway Plus (`E3Cockpit`) — Complete Technical Context

> **Generated:** 2026-12-17 · **App Version:** `1.2.4` (`12`) · **Bundle ID:** `com.e3cockpit.app`

---

### 1. Project Overview & Build Configuration

- **Purpose & Target Hardware:** Native iOS companion & riding cockpit for the **US-spec Segway Ninebot E3 Pro** (`0x3E` App <-> `0x21` BLE <-> `0x20` Controller / `0x07` BMS). Provides Encryption2 BLE telemetry, stationary-locked vehicle controls, deck/tail lighting, Apple/Google Maps navigation with spoken turn-by-turn guidance, physics-based + learned energy/range prediction, SwiftData ride history, and a Gemini-powered Mobility Copilot.
- **Deployment Target & Toolchain:**
  - `iOS: "26.0"`, `SWIFT_VERSION: "6.0"`, `SWIFT_STRICT_CONCURRENCY: complete`, `TARGETED_DEVICE_FAMILY: "1"` (iPhone only).
  - Project generated via **XcodeGen** from `project.yml` (`E3Cockpit.xcodeproj` is generated in CI, not committed).
  - Frameworks: `SwiftUI`, `SwiftData`, `CoreBluetooth`, `MapKit`, `CoreLocation`, `AVFoundation`, `EventKit`, `Charts`, `BackgroundTasks`, `UserNotifications`, `Security` (`CommonCrypto`), `PhotosUI`, `Network`, `OSLog`, `Synchronization`.
- **Sideloading & Entitlement Constraints:**
  - **Single App Target (`E3Cockpit`)** + unit test target (`E3CockpitTests`). Zero Widget, Live Activity, or App Group extensions (fits 1 free Apple App ID for personal sideloading).
  - **`Info.plist` (generated from `project.yml`):**
    - `CFBundleDisplayName` / `CFBundleName`: `"Segway +"`
    - `CFBundleShortVersionString`: `"1.2.4"`, `CFBundleVersion`: `"12"`
    - `GoogleMapsAPIKey`: `$(GOOGLE_MAPS_API_KEY)` (runtime Keychain override supported; `MapsState` warns if sideloading alters `Bundle.main.bundleIdentifier` away from `com.e3cockpit.app`).
    - `UIBackgroundModes`: `bluetooth-central`, `location`, `audio`
    - `UISupportedInterfaceOrientations`: `Portrait`, `LandscapeLeft`, `LandscapeRight`
    - Privacy keys: `NSCameraUsageDescription`, `NSBluetoothAlwaysUsageDescription`, `NSLocationWhenInUseUsageDescription`, `NSCalendarsFullAccessUsageDescription`, `NSRemindersFullAccessUsageDescription`.
  - **Third-party APIs / Keychain instead of paid Apple entitlements:**
    - `KeychainCredentialStore` (`service: "com.e3cockpit.credentials"`, `kSecAttrAccessibleAfterFirstUnlock`) stores BLE credentials (`ble.name`, `ble.ident`, `ble.pwd`, `ble.peripheralUUID`), `api.googleMaps`, `api.geminiAIStudio`, and `auth.datebookToken`.
    - `ShortcutEndpoint` (`service: "E3Cockpit.Charging"`, `account: "shortcut"`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) stores an optional HTTPS Apple Shortcuts webhook URL for 80% Charge Guard.
    - Apple `EventKit` (`EKEventStore`) + optional `DatebookAPIClient` (`BGAppRefreshTask` ID `com.e3cockpit.datebook.refresh`).
    - `Open-Meteo` (keyless fallback for weather & elevation) and `Google` APIs (Maps SDK, Routes v2, Places v1, Elevation, Weather, Gemini `v1beta`).
- **External Dependencies (SPM):**
  - `GoogleMaps` (`https://github.com/googlemaps/ios-maps-sdk.git`, `exactVersion: "11.4.0"`).
- **CI/CD Pipeline (`.github/workflows/build-ipa.yml`):**
  1. `python3 scripts/preflight_check.py`
  2. `brew install xcodegen && xcodegen generate`
  3. **Test:** Selects latest available `iOS-26` / `iOS-27` iPhone simulator and runs:
     `xcodebuild test -project E3Cockpit.xcodeproj -scheme E3Cockpit -destination "id=$DEVICE" -resultBundlePath TestResults.xcresult CODE_SIGNING_ALLOWED=NO`
  4. Exports PNG attachments (`previews/*.png`) from `TestResults.xcresult` as artifact `phone-layouts`.
  5. **Build Unsigned IPA:**
     `xcodebuild build -project E3Cockpit.xcodeproj -scheme E3Cockpit -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""`
     Packages `Payload/E3Cockpit.app` -> `E3Cockpit-unsigned.ipa` (uploaded as `E3Cockpit-unsigned-ipa`).

---

### 2. Complete File Tree & Module Map

#### Config, Docs & Tooling
- `project.yml` — XcodeGen spec defining `E3Cockpit` (iOS 26, Swift 6, GoogleMaps 11.4.0) and `E3CockpitTests`.
- `.github/workflows/build-ipa.yml` — GitHub Actions CI: preflight, XcodeGen, simulator tests + layout PNG export, unsigned IPA build.
- `PROJECT_STATE.md` — Living release/feature status and hardware-verification checklist.
- `AGENTS.md`, `CLAUDE.md` — Engineering invariants (<=350 lines/file, `ProvenancedValue`, BLE safety, DesignSystem).
- `scripts/preflight_check.py`, `scripts/preflight_hook.py`, `scripts/build_audit_bundle.py` — Automated preflight & audit bundle scripts.
- `phase0_python/*` — Python reference scripts (`extract_segway_creds.py`, `register_diff.py`, `verify_auth_and_capture.py`) and `.upstream/` reference BLE client.

#### `E3Cockpit/App/` (4 files)
- `E3CockpitApp.swift` (66) — `@main` entry point initializing `GMSServices`, SwiftData `ModelContainer` (6 `@Model` types), dark mode, and `scenePhase` forwarding.
- `AppState.swift` (226) — `@MainActor @Observable` root state coordinating `CockpitRide`, `ScooterBLEActor`, `ScooterBLEConnectionManager`, navigation drawers, and stale telemetry mapping.
- `AppState+Commands.swift` (245) — `AppStateCommandBridge` (`ScooterCommandExecuting`) and `AppState.handle(_:)` dispatching stationary-guarded BLE commands and preset writes.
- `DesignSystem.swift` (235) — Obsidian color palette, spacing/metrics/HUD/typography tokens, `cockpitCard()`, `featheredEdges()`, `gloveTapTarget()`, `ProvenancePill`, and `TelemetryReadout`.

#### `E3Cockpit/Models/` (12 files)
- `DataProvenance.swift` (127) — `DataProvenance` enum and `ProvenancedValue<T>` wrapper with `Codable` `StoredProvenance` and `.expiring(after:now:)`.
- `ScooterTelemetry.swift` (120) — `RideMode`, `RGBUnderglow`, `AmbientEffect`, `TailLightMode`, `AmbientLighting`, and `ScooterTelemetry` with all provenanced fields.
- `UIContracts.swift` (132) — `ParkedCardItem`, `CopilotMessage`, `ProposedItineraryCard`, `AccuracySnapshot`, `CockpitScreenState`, and `CockpitPreviewState`.
- `BatteryLog.swift` (61) — Tracks voltage sag under load (`Sample` up to 120 points), peak SoC habits (30 sessions), and cell-group millivolt `deltas(_:)`.
- `DatebookModels.swift` (59) — `DatebookEvent`, `DatebookTask`, `VenueMatchField`, and SwiftData `@Model VenueBinding`.
- `IntelligenceProfile.swift` (176) — `EnergyBaselines`, `CapacityObservation`, `SeasonalEnergyBin`, `LearnedRoutine`, `TripTradeOffWeights`, `AdaptiveReserveParameters`, `ChargingWindow`, and `@Model IntelligenceProfile`.
- `ParkingSpot.swift` (75) — `GeoCoordinate` (Haversine `distance(to:)`), `ParkingSource`, `ParkingZoneRule`, `ParkingRestriction`, and `@Model ParkingSpot`.
- `ReachabilityEnvelope+Display.swift` (11) — `ReachabilityEnvelope.dashed` helper for low-confidence/stale contours.
- `RideComparison.swift` (61) — Compares `TripRecord` predicted vs. actual ETA, arrival SoC, and Wh/mi efficiency.
- `SegmentStat.swift` (59) — `TripWeekday`, `SegmentTimeOfDay`, `SegmentPreferenceFlags`, and `@Model SegmentStat` with `#Unique` index.
- `TripPlanModels.swift` (131) — `StopNode`, `MultiStopPlan`, `@Model TripTemplate`, `FeasibilityResult`, `RelaxationProposal`, `ReachabilityEnvelope`, `DetourCandidate`.
- `TripRecord.swift` (82) — `TripMetrics`, `RideWeather`, `TripContext`, and `@Model TripRecord`.

#### `E3Cockpit/Services/` (6 files)
- `ChargingGuardService.swift` (194) — Computes 80%/100% charge ETAs (`usableCapacityWh = 340.0`), triggers 80–85% local notifications, and fires HTTPS Smart Plug webhooks.
- `KeychainCredentialStore.swift` (245) — `KeychainBackend` + `KeychainCredentialStore` for BLE/API credentials and QR/link payload parsing (`parseQRPayload`).
- `MapsConfiguration.swift` (184) — `MapProvider` (`.apple`/`.google`), `MapsConfiguration` key precedence, and `@Observable MapsState` (process-locked SDK key, tile status, Apple fallback).
- `ProximityManager.swift` (162) — Rolling RSSI path-loss filter, unlock range gating (10s cooldown), disconnect auto-parking (`<=25 m` rack match), and rack photo attachment.
- `VehicleAutomationService.swift` (199) — `UnderglowMode`, `Preset` (`.campus`/`.valet`), 30s RGB flash-wear cooldown, and readback-verified preset application.
- `VehicleStateCache.swift` (89) — Persists `CachedVehicleState` in `UserDefaults` keyed by FNV-1a 64-bit serial hash and restores `.stale` telemetry on launch.

#### `E3Cockpit/BLE/` (21 files)
- `ScooterBLEConstants.swift` (28) — Service/TX/RX UUIDs, node addresses (`0x3E`, `0x21`, `0x20`), sync bytes (`0x5A 0xA5`), and `Opcode` enum.
- `Encryption2Crypto.swift` (216) — `CommonCrypto` AES-128 ECB + SHA-1 key derivation, CTR encryption, CBC-MAC 4-byte auth tag, preComm XOR/checksum, and replay checks.
- `NinebotFrameCodec.swift` (222) — `Frame` model (`isAllowedControlWrite` whitelist), `DefaultNinebotFrameCodec` (build/parse/MTU fragments), and `FrameAssembler` stream buffer.
- `HandshakeManager.swift` (249) — State machine (`idle` -> `awaitingPreComm` -> `awaitingSetPwd` -> `awaitingAuth` -> `ready`), TX/RX counter reservation, and `SET_PWD` guards.
- `RegisterMap.swift` (186) — Loads & validates `e3pro_registers.json` against `E3Reference` and decodes `RegisterKey<T>` payloads into `ProvenancedValue<T>`.
- `RegisterSnapshot.swift` (9) — `RegisterSnapshot` and `RegisterDiffRow` models for ESC register A/B diffing.
- `E3Readings.swift` (128) — `word(_:)` little-endian helper, `E3Gear` (`walk=0, drive=1, sport=2, eco=3`), and all `RegisterKey` decoders (`speedMPH`, `voltage`, `socPercent`, etc.).
- `E3Reference.swift` (19) — Pins hardware-reference `before_hex` values for read-only E3 Pro registers.
- `BLEDiagnostics.swift` (139) — `BLEConnectionPhase` and thread-safe `BLEDiagnosticStore` (`Mutex`, max 80 events) with redacted text export.
- `ScooterBLETransport.swift` (70) — `BLEError`, `LinkEvent`, `GATTLink` protocol, `BLECommandGate`, `ReplyWait`, `BLEPendingRequest`, `BLEInFlightRequest`.
- `CoreBluetoothGATTLink.swift` (176) — `@MainActor` `CBCentralManager` (`CBCentralManagerOptionRestoreIdentifierKey`), scanning, RSSI 3s polling, and GATT writes.
- `CoreBluetoothPeripheralDelegate.swift` (104) — `CBPeripheralDelegate` service/characteristic discovery, notify resubscribe, MTU chunking, and RSSI callbacks.
- `ScooterBLEActor.swift` (226) — Serialized FIFO BLE actor: `authenticate`, `pumpQueue`, `advanceWrite`, `receive`, adaptive timeouts (1500ms/3000ms), and nonce-domain tracking.
- `ScooterBLEConnection.swift` (229) — `RepairApproval`, `BLERepairState`, `connect`, 2-step `forceRepair`, `releaseToSegwayApp` (5 min), and `invalidateSession`.
- `ScooterBLEConnectionManager.swift` (249) — `@Observable` connection orchestrator: scan matching, 3x retry, 180ms actor snapshot polling, and exponential auto-reconnect.
- `ScooterBLEPolling.swift` (244) — `snapshot()` (1.5s speed / 15s dashboard expiry), RSSI degradation, 350ms speed / 2.5s dashboard / 30s cell polling, and `reconcilePowerState`.
- `ScooterBLERead.swift` (127) — `read(_:)`, priority queue insertion (controls/speed ahead of background reads), retry/timeout degradation, and `drainRequests`.
- `ScooterBLEControls.swift` (224) — `ControlWriteOutcome`, `ensureFreshZeroSpeed`, `setRideMode`, `setAmbientEnabled`, `setTailLightMode`, `setScooterLocked`.
- `ScooterBLEAmbient.swift` (128) — `AmbientWriteOutcome`, `AmbientCooldownStore` (persistent 30s flash-wear lock), `hasFreshZeroSpeed`, and `setAmbientEffect`.
- `ScooterBLESettings.swift` (137) — `ScooterControllerSettings`, `wakeScooter` (`openAcc`), `powerOffScooter` (`0x20:0x79`), and `0x7F`/`0x76`/`0xF3` read/write.
- `ScooterDiscovery.swift` (79) — `DiscoveredScooter` matching (`segway`/`ninebot`/`e3`/`nb`/`s1d`) and `ScooterDiscovery` peripheral registry.

#### `E3Cockpit/Navigation/` (47 files)
- `Phase3Contracts.swift` (166) — `P3<T>` alias, `WeatherSample`, `HeightSample`, `Station`, `EnergyInputs`, `RideTrace`, `RouteQuery`, `RouteChoice`, `NavigationFailure`.
- `SegmentCostKernel.swift` (19) — Physics energy kernel (aerodynamic drag, rolling/baseline Wh/mi, stop penalty, gravity climb `/0.78`, regen, seasonal factor).
- `EnergyPredictor.swift` (235) — `EnergyPredictor` (`priorCapacityWh = 340.0`, mode speeds, `rangeBands`, `steepGrades` >12%, Sport reserve coaching).
- `EnergySegment.swift` (114) — Splits `RideTrace` into directional `EnergySegment`s, computes `headwindMPH`, and clips route polylines.
- `LiveTripTracker.swift` (248) — GPS tracking (`<=25 m` accuracy), 200m BMS Wh recalibration, `<=18 m` rack arrival detection, and `SegmentObservations`.
- `RouteGuidance.swift` (231) — Multi-stage turn-by-turn state machine, walking handoff, segment projection, off-route (>40m x2) replanning, and speech triggers.
- `RouteProgress.swift` (43) — Local east/north planar projection (`TripEngine.Path.progress(at:)`) returning `deviationMeters` and `remainingFraction`.
- `TripEngine.swift` (147) — `TripEngine.Path`, `Stage`, `Battery`, `solve(...)` (backward deadline pass + forward SoC pass), and `ordered(...)`.
- `ScooterRouter.swift` (166) — Google Routes v2 (`BICYCLE` + `WALK`) + Elevation + Weather + `EnergyPredictor` route ranking (`.fastest`, `.shortest`, `.mostEnergyEfficient`).
- `ScooterRouterCodecs.swift` (161) — Google Routes v2 request builder and protobuf duration / encoded polyline / stop-offset parser.
- `NavigationQuotaGate.swift` (183) — Per-service daily/monthly caps, Open-Meteo rate limits, in-flight request deduplication, 429/quota circuit breaker.
- `QuotaPersistence.swift` (87) — `QuotaService`, `GoogleServiceBudget`, `QuotaPersistedState`, and `EphemeralNavigationTransport` (no cookies/cache/redirects).
- `ElevationClient.swift` (185) — 25m spatial grid elevation lookup: Campus DEM -> cached Open-Meteo (365d TTL) -> Google Elevation -> Open-Meteo batch fill.
- `ElevationGridStore.swift` (109) — JSON persistence of `ElevationCellKey` -> `HeightSample` in Application Support.
- `WeatherContextClient.swift` (226) — 2 km grid weather cache (15m fresh / 60m stale), Google Weather primary -> Open-Meteo fallback.
- `WeatherCodecs.swift` (139) — Decoders for Google Weather current/hourly imperial responses and Open-Meteo Unix-time responses.
- `NavigationCodecs.swift` (152) — `SpatialGrid` (UTM/local meters), `PolylineCodec` (Google precision-5 + great-circle interpolation), `POSIXFormatting`.
- `UTM14Grid.swift` (57) — WGS84 -> UTM Zone 14N (`EPSG:32614`) projection for Texas A&M / College Station local grid.
- `GoogleTripClient.swift` (129) — Direct Google Places `searchText` and Routes v2 `computeRoutes` client for `DestinationSearch` and `CopilotProvider`.
- `GoogleDetourPlacesClient.swift` (144) — `DetourCategory`, `DetourQuery`, `DetourPlace`, and `GoogleDetourPlacesClient` (`searchText` / `searchNearby`).
- `DetourEngine.swift` (158) — Computes time/energy slack and evaluates best insertion index for `DetourCandidate`s.
- `MultiStopPlanner.swift` (220) — `PlanEvaluation`, `ProgressAnchor`, `MultiStopPlanner` (`evaluate`, `optimize` up to 40,320 permutations, `resume`).
- `PlanPasses.swift` (145) — Backward deadline/latest-departure pass and forward arrival/energy/reserve pass for `MultiStopPlanner`.
- `FeasibilitySolver.swift` (117) — `PlanFix`, `SolveOutcome`, and `FeasibilitySolver` (branch-and-bound relaxation search up to 100k trials).
- `RelaxationSequence.swift` (171) — Enumerates ranked relaxation edits (leave earlier, mode change, reorder, dwell, venue, precharge, drop).
- `RelaxationTrials.swift` (165) — Memoized trial evaluator and verifier for `FeasibilitySolver`.
- `FlexibleOrders.swift` (128) — Enumerates valid stop permutations preserving `fixedDeadline` order.
- `ChargeWindowCalculator.swift` (48) — Computes pre-departure charge window `start`, `end`, `addedWh`, and `targetPercent`.
- `PlanningEvidence.swift` (90) — `PlanningEvidence` provenance combiner and `PlanningBattery` validator.
- `PlanningInputs.swift` (49) — `VisitRule`, `ChargeSupply`, `TripIntent`, `PlanningFrame`, `PlanningSearchError`.
- `LocalCosts.swift` (25) — `PathArc`, `AccessCost`, and `LocalCosts` protocol.
- `ItineraryLocalCosts.swift` (107) — Generates radial/ring `PathArc`s (400/900/1600/2400m, 8 sectors) and straight-line `AccessCost`s.
- `MemoizedLocalCosts.swift` (62) — Thread-safe (`OSAllocatedUnfairLock`) memoizing wrapper around `LocalCosts`.
- `ReachabilityEngine.swift` (184) — Expands conservative (`+1.5σ`), realistic (`0σ`), and optimistic (`-1σ`) `EnergyContour` polygons (`ReachBands`).
- `LocalPathSearch.swift` (82) — Dijkstra shortest-energy label search over `ReachEdge`s (outward and transposed for round-trip).
- `ContourClipper.swift` (88) — Clips partially reachable `PathArc`s to exact energy budget fractions.
- `GridPolygonizer.swift` (175) — Rasterizes reached segments onto a 40m grid and traces outer/hole `PathPolygon` contours.
- `ExploreBubbleBuilder.swift` (110) — Convex hull + 2x Chaikin smoothing on `ReachBands`, or 36-vertex circle perimeter fallback.
- `ParkingRepository.swift` (247) — SwiftData CRUD for `ParkingSpot`, GeoJSON/Overpass import, 800m rack recommendation ranking, and photo storage.
- `ParkingImportRecord.swift` (172) — Parsers for `tamu_bike_racks.geojson` and Overpass JSON into `ParkingSpot` metadata.
- `ParkingRackRecommendation.swift` (9) — `ParkingRackRecommendation` value type.
- `ParkingValidation.swift` (17) — Building key normalization and 10 MB photo validation.
- `MapLiveSession.swift` (133) — `@Observable` overview map session: GPS/compass tracking, nearby rack pins (40–90m spacing, max 6), and reachability sync.
- `NavigationCameraController.swift` (121) — Adaptive 3D chase camera (`CameraPose`: speed/turn-based pitch, distance/zoom, look-ahead offset, smoothed heading).
- `NavigationSpeechService.swift` (130) — `AVSpeechSynthesizer` wrapper with `.playback`/`.voicePrompt` audio ducking and interruption handling.
- `NavigationAnnouncementCoordinator.swift` (106) — Coordinates `ManeuverAnnouncementPolicy` and `NavigationSpeaking` for turn/off-route/GPS-loss/arrival prompts.
- `ManeuverAnnouncementPolicy.swift` (145) — Speed-aware advance/prepare/immediate distance thresholds and imperial/metric distance phrasing.
- `NavigationAudioPreferences.swift` (106) — `VoiceGuidanceMode`, `NavigationAudioSettings` (`UserDefaults`), and `NavigationVoiceCatalog` (Siri/Enhanced ranking).
- `Stage6PlanningHost.swift` (248) — `@Observable` host connecting `ReachabilityEngine`, `MultiStopPlanner`, `FeasibilitySolver`, and `DetourEngine` to `TripPlanning`.
- `TripLocation.swift` (136) — `CLLocationManager` wrapper (`TripPositioning`) with 30s fix expiry, 25m tracking filter, background updates, and heading.
- `TripPlanning.swift` (61) — `ReachMode`, `TripMapSnapshot`, `PlannerResult`, and `@Observable TripPlanning` session state.
- `TripSources.swift` (83) — `EventKit` calendar/reminders importer + `GoogleTripClient` bridge (`TripSourcing`).
- `CopilotProvider.swift` (211) — Rule-based intent router (`range`, `food`, `classes`, `parking`, `errands`) bridging `TripSources`, `TripEngine`, and `RouteGuidance`.
- `CopilotDestinations.swift` (94) — Resolves `CopilotProvider` destination candidates from EventKit/Places + nearest `ParkingRepository` rack.

#### `E3Cockpit/Intelligence/` (11 files)
- `IntelligenceCoordinator.swift` (250) — Processes completed rides (`>0.3 mi` or `>120s`, >=1 measured outcome) with 2.5σ-gated EMA updates and model resets.
- `DecisionAndReserveModel.swift` (107) — Updates `TripTradeOffWeights` from accepted/rejected plans and computes `adaptiveReservePercent` (`10% + k*σ + Δ_unfamiliar + Δ_cold`).
- `PersonalEnergyModel.swift` (189) — 2.5σ-gated EMA for `EnergyBaselines`, segment multipliers (`0.5–2.0`), and seasonal/temperature Wh/mi bins.
- `PersonalETAModel.swift` (190) — Learns per-mode speeds (`3–22 mph`), acceleration/braking stop penalties, intersection wait, and systematic ETA bias.
- `ChargingAndAgingModel.swift` (152) — Clusters charging windows (circular EMA) and estimates battery fade (`170–357 Wh` rolling median over >=30 clean-temp rides).
- `DeparturePrepModel.swift` (134) — Learns prep/exit overheads (max 900s) and computes `DepartureAlert` (`startGettingReadyAt`, `latestWheelRollAt`).
- `ModelAccuracyTracker.swift` (89) — Computes MAE, RMSE, and bias over the last 30 `TripRecord`s for ETA, arrival SoC, and Wh/mi.
- `ParkingIntelligenceModel.swift` (189) — Learns rack walk/lock overheads, ranks racks with favorite bonus (45s), and generates `FasterRackAlert` (>=30s savings).
- `RoutineAndContextEngine.swift` (202) — Clusters departure routines (30m circular tolerance, >=3 samples) and classifies `TripContext.Purpose`.
- `SegmentPerformanceStore.swift` (237) — Tracks directional `SegmentStat`s by weekday/time-of-day/regime, dismount flags, and 3-deviation avoid/prefer promotion.
- `IntelligenceSnapshotAdapter.swift` (161) — Bridges `LearningSnapshot` to `EnergyLearning` and `SegmentObservations` (75–150m SHA-256 hashed segments).

#### `E3Cockpit/Copilot/` (10 files)
- `MobilityCopilotService.swift` (152) — Gemini `generateContent` tool-calling loop (`gemini-2.5-flash`, max 6 iterations) with strict provenance system instruction.
- `CopilotSession.swift` (95) — `@Observable` chat transcript, offline fallback replies, and `.accept`/`.decline`/`.start` itinerary card actions.
- `CopilotToolRegistry.swift` (130) — Declares 14 Gemini function schemas (`CopilotToolName`) and dispatches JSON tool calls to `CopilotToolHandlers`.
- `CopilotToolHandlers.swift` (142) — Implements status, personalized range, destination search, cached details, and parking lookup tools.
- `CopilotPlanningHandlers.swift` (173) — Implements routing, trip metrics, multi-stop feasibility, Datebook schedule, location memory, errands, and `propose_itinerary`.
- `CopilotToolSchemas.swift` (199) — Codable DTOs (`ProvenancedDTO`, `GeminiFunctionDeclaration`, tool args/results) for Gemini tool I/O.
- `CrossDayErrandOptimizer.swift` (204) — Evaluates marginal Wh/time of inserting pending `DatebookTask`s onto upcoming daily class schedules.
- `DestinationDiscoveryService.swift` (184) — 3-stage Places discovery: Pro `searchText` -> exclude visited + rack/energy filter -> Enterprise details (cap 1,000/mo, cached).
- `ExplanationBuilder.swift` (64) — Stores `RecommendationTrace`s and formats deterministic factor explanations for `explain_recommendation`.
- `LocationMemoryEngine.swift` (95) — Searches live SwiftData `TripRecord`s and `ParkingSpot`s by keyword and relative time window.

#### `E3Cockpit/Integrations/` (3 files)
- `DatebookSyncService.swift` (232) — Delta syncs Datebook events/tasks, reconciles `VenueBinding`s, emits `VenueBindingPrompt`s, and manages `BGAppRefreshTask`.
- `DatebookAPIClient.swift` (190) — `actor` Bearer-authenticated HTTP client for `v1/datebook/*` sync and opt-in `writeLeaveByReminder`.
- `DatebookItineraryBuilder.swift` (228) — Builds `DailyItineraryResult`, schedules local `UNUserNotificationCenter` "Start getting ready" alerts, and generates tonight-charging prompts.

#### `E3Cockpit/Views/` (45 files)
- `RootView.swift` (143) — Switches between `ParkedDashboardView` and `CockpitHUDView`, manages `isIdleTimerDisabled`, sheets, and motion-lock dismissal.
- `ParkedDashboardView.swift` (217) — Home screen: status header, `ParkedScooterHero`, 4-tile control grid, `Where to?`, range disclosure, drawers, and edge-swipe gestures.
- `ParkedScooterHero.swift` (76) — Renders `e3pro_base`/`e3pro_headlight` + `e3pro_underglow` difference/plusLighter tinting, feathered edges, SoC overlay, and ambient badge.
- `ParkedStatus.swift` (77) — Header with BLE status dot, Connect/Pair button, Settings gear, and `PhotosPicker` for parked rack photos.
- `ParkedRangeDisclosure.swift` (75) — Expandable range card showing Conservative/Typical/Optimistic miles/km and reserve floor.
- `ParkedContextualCard.swift` (250) — Defines `ParkedSnapshot`, `ParkedAction`, and contextual cards (`.departure`, `.charging`, `.parking`, `.errand`; max 2 shown).
- `CockpitRide.swift` (221) — `@Observable` central ride state (`ParkedSnapshot`, `BatteryLog`, `RouteGuidance`, `LiveTripTracker`, `finishRecording`, `refreshLiveRange`).
- `CockpitHUDView.swift` (96) — Full-screen riding HUD: `RideMap` + `CockpitTopBanner` + `CockpitTelemetryCluster` + `CockpitActionCluster`.
- `CockpitHUDOverlays.swift` (234) — Turn/distance top banner, speed/SoC/power telemetry cluster, and voice/recenter/next/end action buttons.
- `CockpitStandby.swift` (43) — Standby/offline card for Cockpit when telemetry is unavailable.
- `PowerRegenBar.swift` (156) — Bidirectional power/regen bar (`±1000 W` scale), `CockpitInstruments`, and `SpeedInstrument` (`25 mph` arc).
- `RideMap.swift` (138) — Provider-switching map wrapper (`GoogleMapBridgeView` vs `AppleMapBridgeView`) with `NWPathMonitor` offline pill and Google tile-timeout fallback.
- `AppleMapBridgeView.swift` (212) — `MKMapView` `UIViewRepresentable` (muted dark config, rider/rack annotations, reachability polygons, grade polylines).
- `GoogleMapBridgeView.swift` (231) — `GMSMapView` `UIViewRepresentable` (obsidian JSON style, 6s tile-render timeout, custom markers/polylines/polygons).
- `GoogleMapBridgeHelpers.swift` (77) — Validates `google_maps_obsidian.json`, draws `GMSPolygon` reachability contours, and maps `gradeColor` (>12% caution).
- `MapMarkerArtwork.swift` (41) — CoreGraphics-rendered rider, rack, and destination pin `UIImage`s.
- `MapSources.swift` (105) — Location/grade provenance pill and `RangeReachabilityBanner`.
- `ScooterMapView.swift` (246) — Full-screen interactive map with Explore Bubble, rack pins, Google detour category bar, and sheet launchers.
- `ScooterMapOverlays.swift` (122) — `ExploreBubblePill` (mode switcher) and `ScooterMapActionsOverlay` (Search, Planner, Copilot, Recenter).
- `ScooterMapOptionCard.swift` (59) — Bottom detail card for selected detour/rack option with energy/time delta and Add/Start actions.
- `DetourCategoryBar.swift` (45) — Horizontal filter chips for `DetourCategory` (Coffee, Food, Grocery, Bike Shop, Pharmacy).
- `DestinationSearch.swift` (235) — Place search + route preview (`RoutePreviewMap`) with round-trip toggle, arrival SoC, and Start Ride button.
- `DestinationSearchHelper.swift` (86) — `DestinationSearchProvider` (Google Places/Routes when active, else `MKLocalSearch`/`MKDirections`) and `RoutePreviewMap`.
- `MultiStopPlannerSheet.swift` (204) — Template picker, drag-reorderable flexible stops, feasibility constraints, and `RelaxationProposal` apply buttons.
- `ControlsPresetsSheet.swift` (249) — Ride mode selector, `AmbientEffectsSection`, Ride Tuning (kick-start, TCS, recovery), and Campus/Valet presets.
- `AmbientEffectsSection.swift` (231) — Deck ambient master toggle, tail light picker, per-mode effect swatches, and 30s cooldown countdown.
- `BatteryHealthView.swift` (182) — Pack SoC/voltage/cycles/temps, live voltage-sag `Chart`, 10-group cell balance `Chart`, learned capacity, and `ChargingSettings`.
- `ChargingSettings.swift` (98) — Always-on charging toggle, HTTPS webhook Keychain config, 80% Smart Charge Guard toggle, and `ChargingMonitor` modifier.
- `IntelligenceDashboardView.swift` (232) — Ride history, accuracy charts, learned baselines/routines/segments/charging windows, favorites, and model resets.
- `IntelligenceSections.swift` (188) — Subsections for `IntelligenceDashboardView` (accuracy summary, segments/seasonal bins, charging windows/capacity).
- `AccuracyChartsSection.swift` (106) — Swift Charts ETA/SoC/Wh-per-mile error plots and `RideHistoryRow`.
- `SettingsSheet.swift` (181) — Settings drawer: quick-jump strip, BLE connection, integrations, Google Maps setup, voice, cockpit/gestures, map layers, diagnostics.
- `SettingsCards.swift` (185) — `QuickJumpStrip`, `SettingsConnectionCard`, and `SettingsIntegrationsCard` (Gemini key + provider).
- `MapsSetupCard.swift` (136) — Google Maps API key Keychain entry, sideloaded bundle ID warning, and live Places/Routes diagnostic tester.
- `NavigationAudioSettingsCard.swift` (64) — Voice guidance mode, audio ducking, voice picker, speech rate slider, and preview button.
- `AdvancedDiagnosticsCard.swift` (84) — Expandable BLE/Map/GPS/Speech diagnostics card with redacted text `ShareLink` export.
- `CopilotSheetView.swift` (168) — Stationary-locked Copilot chat UI with prompt chips, live scooter status badge, parked rack mini-map, and itinerary cards.
- `CopilotItineraryCard.swift` (211) — Expandable itinerary proposal card with ride/walk/dwell breakdown, battery reserve, and Start/Accept/Decline actions.
- `CredentialImportSheet.swift` (219) — `AVCaptureSession` QR scanner + manual pairing link input saving to `KeychainCredentialStore`.
- `RegisterLabView.swift` (246) — Developer lab: TX/RX/RTT metrics, MapsSetupCard, stubbed Snapshot A/B & Zero-Start probe, and 2-step `SET_PWD` Force Re-Pair.
- `ScooterPicker.swift` (82) — `ScooterPicker` modifier and `NearbyScooters` selection sheet.
- `DrawerLayout.swift` (69) — Shared dark `List` wrapper (`drawerRows()`, `drawerNote()`, `drawerPlot()`).
- `CampusPlanningPreview.swift` (147), `CockpitHUDPreviews.swift` (58), `DrawerPreviews.swift` (88), `ParkedDashboardPreviews.swift` (56) — `#Preview` fixtures.

#### `E3Cockpit/Resources/`
- `e3pro_registers.json` — Verified/partially-verified E3 Pro BLE register manifest (15 registers).
- `google_maps_obsidian.json` — Custom dark JSON style for `GMSMapView` (`#090A0D` canvas, `#161922`/`#232836` roads).
- `tamu_bike_racks.geojson` — Bundled Texas A&M campus bike rack seed dataset.
- `Assets.xcassets/` — `AppIcon`, `e3pro_base.jpeg`, `e3pro_headlight.jpeg`, `e3pro_underglow.jpeg`.

#### `E3CockpitTests/` (77 Swift test files + `Fixtures/phase0_test_vectors.json`)
- See Section 8 for complete test coverage and status.

---

### 3. Architecture & Data Flow

- **State Management & DI:**
  - `@MainActor @Observable` (`Observation` framework) for `AppState`, `CockpitRide`, `ScooterBLEConnectionManager`, `MapsState`, `ProximityManager`, `ChargingGuardService`, `VehicleAutomationService`, `CopilotSession`, `Stage6PlanningHost`, `MapLiveSession`, `LiveTripTracker`, `NavigationCameraController`, `NavigationAnnouncementCoordinator`, and `TripPlanning`.
  - Swift `actor` isolation for I/O and concurrency-sensitive subsystems: `ScooterBLEActor`, `NavigationQuotaGate`, `ElevationClient`, `WeatherContextClient`, `ScooterRouter`, `DatebookAPIClient`.
  - SwiftData (`ModelContainer` in `E3CockpitApp`, `ModelContext` passed via `.modelContainer(...)` and `ParkingRepository(container:)` / `CockpitRide.finishRecording(in:)`).
  - Dependency injection via protocol abstractions (`GATTLink`, `Encryption2Crypto`, `NinebotFrameCodec`, `KeychainBackend`, `TripPositioning`, `TripSourcing`, `WeatherProviding`, `ElevationProviding`, `EnergyPredicting`, `EnergyLearning`, `ScooterRouting`, `MultiStopPlanning`, `FeasibilitySolving`, `DetourComputing`, `DetourPlacesProviding`, `NavigationSpeaking`, `GeminiHTTPTransport`, `DatebookHTTPTransport`, `ChargeNotificationScheduling`, `ChargeWebhookSending`).

- **End-to-End BLE Data Flow:**
  1. `CoreBluetoothGATTLink` receives `CBPeripheral` notifications (`6E400004-...` or Nordic `6E400003-...`) and yields `(UUID, .received(Data))` on `AsyncStream<(UUID, LinkEvent)>`.
  2. `ScooterBLEActor.receive(_:session:)` feeds bytes into `FrameAssembler.append(_:)`, validates wire framing (`NinebotFrameCodec.validateWire`), decrypts & verifies 4-byte CBC-MAC + replay counter (`Encryption2Crypto.open(_:using:lastRX:)`), parses `Frame`, commits `handshake.commitReadRX(opened.counter)`, and resumes the `inFlight` continuation.
  3. `ScooterBLEPolling` (`read(_:)` / `sampleSpeed` / `sampleDashboard` / `sampleCells`) decodes payloads via `RegisterMap.decode(_:row:payload:at:)` into `ProvenancedValue<T>.measured(value, at: Date())` on `ScooterBLEActor.latest: ScooterTelemetry`.
  4. `ScooterBLEConnectionManager.startSessionMonitor` polls `await actor.snapshot()` every `180 ms` (applying `1.5s` expiry to `speedMPH` and `15s` expiry to `stateOfChargePercent`, `isLocked`, `rideMode`, `walkMode`, `ambient.enabled`, `isScooterAwake`, `batteryVoltage`), saves to `VehicleStateCache`, and calls `appState.applyLiveTelemetry(_:tx:rx:rttMs:)`.
  5. `AppState.applyLiveTelemetry` updates `ride.data.telemetry` (`didSet` triggers `batteryLog.record(...)` and `refreshLiveRange()`), dismisses drawers/sheets if `ride.data.moving`, and auto-presents `CockpitHUDView` if `ride.autoActivate` (`speedMPH > 2`).
  6. SwiftUI views (`ParkedDashboardView`, `CockpitHUDView`, etc.) observe `AppState`/`CockpitRide` and render values via `TelemetryReadout` / `ProvenancePill` without fabricating live values.

- **Background Execution, Reconnection & Ride Logging:**
  - **Background Modes:** `bluetooth-central` (`CBCentralManagerOptionRestoreIdentifierKey: "com.e3cockpit.ble.central"`), `location` (`CLLocationManager.allowsBackgroundLocationUpdates = true` during active `TripLocation.track`), and `audio` (`AVAudioSession` `.playback`/`.voicePrompt` for spoken navigation).
  - **Reconnection Lifecycle:** On unexpected disconnect (`session == nil` in monitor), `AppState.handleBLEDisconnected` marks telemetry `.stale`, triggers `ProximityManager.recordDisconnectAutoPark` (only if `wasConnected && parked && ride.showPosition`), and `ScooterBLEConnectionManager.scheduleAutoReconnect` retries with backoff `[2, 4, 8, 15, 25, 30, 45x12]s` + `0...0.8s` jitter (halted during `releasePauseUntil` 5-min Segway pause, backgrounding, or `ride.data.moving`).
  - **Ride Logging:** `CockpitRide.finishRecording(in:completed:)` stops `LiveTripTracker`, checks `totalDistanceMeters >= 50` and non-stationary movement (`speedMPH > 0` or `>= 50 m` displacement from start), persists `TripRecord` to SwiftData, and (if `completed && tracker.observations.mode != nil`) runs `IntelligenceCoordinator.processCompletedRide(_:batteryLog:)` to update baselines, speeds, and `SegmentStat`s.

---

### 4. Core Data Models, Protocols & State Signatures (Verbatim)

#### Provenance & Telemetry (`E3Cockpit/Models/DataProvenance.swift`, `ScooterTelemetry.swift`)
```swift
enum DataProvenance: Codable, Equatable, Sendable {
    case measured(Date)
    case estimated(confidence: Double, sampleCount: Int)
    case stale(lastMeasured: Date)
    case unavailable(reason: String)
}

struct ProvenancedValue<T: Sendable>: Sendable {
    let value: T?
    var provenance: DataProvenance { get }
    static func measured(_ value: T, at date: Date) -> Self
    static func estimated(_ value: T, confidence: Double, sampleCount: Int) -> Self
    func expiring(after seconds: TimeInterval, now: Date) -> Self
    static func stale(_ value: T, lastMeasured: Date) -> Self
    static func unavailable(reason: String) -> Self
    func map<U: Sendable>(_ transform: (T) throws -> U) rethrows -> ProvenancedValue<U>
}

enum RideMode: String, Codable, CaseIterable, Sendable { case eco, drive, sport }
struct RGBUnderglow: Codable, Equatable, Sendable { var red: UInt8; var green: UInt8; var blue: UInt8 }
enum AmbientEffect: UInt16, Codable, CaseIterable, Sendable { case breathing = 1, flowing = 2, rainbow = 3 }
enum TailLightMode: UInt16, Codable, CaseIterable, Sendable { case flashing = 0, alwaysOn = 1 }

struct AmbientLighting: Codable, Equatable, Sendable {
    var enabled: ProvenancedValue<Bool>
    var eco: ProvenancedValue<AmbientEffect>
    var drive: ProvenancedValue<AmbientEffect>
    var sport: ProvenancedValue<AmbientEffect>
}

struct ScooterTelemetry: Codable, Equatable, Sendable {
    var speedMPH: ProvenancedValue<Double>
    var batteryVoltage: ProvenancedValue<Double>
    var batteryCurrentAmps: ProvenancedValue<Double>
    var powerWatts: ProvenancedValue<Double>
    var stateOfChargePercent: ProvenancedValue<Double>
    var controllerTemperatureCelsius: ProvenancedValue<Double>
    var batteryTemperatureCelsius: ProvenancedValue<Double>
    var rideMode: ProvenancedValue<RideMode>
    var walkMode: ProvenancedValue<Bool>? = nil
    var modeLabel: ProvenancedValue<String> { get }
    var isLocked: ProvenancedValue<Bool>
    var isScooterAwake: ProvenancedValue<Bool>
    var guardModeEnabled: ProvenancedValue<Bool>
    var isHeadlightOn: ProvenancedValue<Bool>
    var tailLightMode: ProvenancedValue<TailLightMode>
    var underglow: ProvenancedValue<RGBUnderglow>
    var ambient: AmbientLighting
    var odometerMiles: ProvenancedValue<Double>
    var chargeCycles: ProvenancedValue<Int>
    var cellGroupVoltages: ProvenancedValue<[Double]>
}
```

#### App & Ride State (`E3Cockpit/App/AppState.swift`, `Views/CockpitRide.swift`, `Views/ParkedContextualCard.swift`, `Models/UIContracts.swift`)
```swift
@MainActor @Observable final class AppState {
    enum RouteMode: Equatable, Sendable { case parked, cockpit }
    let ride: CockpitRide
    private(set) var bleActor: ScooterBLEActor?
    let bleManager = ScooterBLEConnectionManager()
    var isCockpitManuallyPresented: Bool
    var isPlannerPresented: Bool
    var isCopilotPresented: Bool
    var isCredentialImportPresented: Bool
    var activeDrawer: ParkedAction.Drawer?
    private(set) var isBLEConnected: Bool
    private(set) var releasePauseUntil: Date?
    private(set) var txCounter: ProvenancedValue<UInt16>
    private(set) var rxCounter: ProvenancedValue<UInt16>
    private(set) var lastRTTMilliseconds: ProvenancedValue<Double>
    private(set) var lastBLEError: String?
    var controlBusy: Bool
    var controlMessage: String?
    var controlMessageIsError: Bool
    var routeMode: RouteMode { get }
    var isWriteLocked: Bool { get }
}

struct ParkedSnapshot {
    struct Band: Equatable, Sendable { let optimistic, realistic, conservative: Double }
    struct Charging {
        var pluggedIn: ProvenancedValue<Bool>
        var watts: ProvenancedValue<Double>
        var eighty, full: ProvenancedValue<Date>
        var guardEnabled: Bool
        var tonight: ProvenancedValue<String>?
    }
    var telemetry: ScooterTelemetry
    var connected: Bool
    var range: ProvenancedValue<Band>
    var reserve: ProvenancedValue<Double>
    var departure: ProposedItineraryCard?
    var departureAlert: DepartureAlert?
    var charging: Charging?
    var parking: ParkedCardItem?
    var photo: UIImage?
    var errand: ProvenancedValue<String>?
    var errandPairing: CrossDayErrandPairing?
    var awaitingStop: Bool
    var stopped: Bool { connected && telemetry.speedMPH.live == 0 }
    var moving: Bool { connected && (telemetry.speedMPH.live.map { $0 != 0 } ?? awaitingStop) }
    var activeCharge: Charging? { get }
    enum Card: Hashable { case departure, charging, parking, errand }
    var cards: [Card] { get }
}

struct ParkedCardItem: Equatable, Identifiable, Sendable {
    var id: String; var title: String; var coordinate: GeoCoordinate; var source: ParkingSource
    var parkedAt: ProvenancedValue<Date>; var isLocked: ProvenancedValue<Bool>
    var walkDuration: ProvenancedValue<TimeInterval>; var localPhotoFilename: String? = nil; var zoneRule: ParkingZoneRule = .unknown
}

@MainActor @Observable final class CockpitRide {
    enum Thermal: String, Sendable { case normal, warm, hot }
    enum RouteAction { case end, next }
    var batteryLog: BatteryLog
    var webhookStatus: String?
    var energyBaselines: EnergyBaselines
    var learnedCapacityWh: P3<Double>
    var data: ParkedSnapshot
    let planning: TripPlanning
    let copilot: CopilotSession
    let proximity: ProximityManager
    let chargingGuard: ChargingGuardService
    let automation: VehicleAutomationService
    var historyError: String?
    var predictedTrip: TripMetrics
    var routeEnergyProfile: RouteEnergyProfile?
    var onValidatedFix: ((GeoCoordinate, Date, Double) -> Void)?
    var liveTracker: LiveTripTracker?
    let speechCoordinator: NavigationAnnouncementCoordinator
    let cameraController: NavigationCameraController
    var camera: ProvenancedValue<GoogleMapBridgeView.Camera>
    var stop: CockpitStop?
    var nativeRoute: Bool
    var guidanceID: UUID?
    var hasNext: Bool
    var thermal: ProvenancedValue<Thermal>
    var positiveMeansDraw: Bool?
    var send: ((ParkedAction) -> Void)?
    var navigate: ((RouteAction) -> Void)?
    var autoActivate: Bool { get }
    var watts: ProvenancedValue<Double> { get }
    var showPosition: Bool { get }
    var riderPosition: GeoCoordinate? { get }
}
```

#### SwiftData Models & Planning Structs (`Models/ParkingSpot.swift`, `TripPlanModels.swift`, `TripRecord.swift`, `IntelligenceProfile.swift`, `SegmentStat.swift`, `DatebookModels.swift`)
```swift
@Model final class ParkingSpot {
    @Attribute(.unique) var id: String
    var source: ParkingSource
    var name: String?
    var coordinate: GeoCoordinate
    var capacity: Int?; var rackType: String?; var isCovered: Bool?
    var localPhotoFilename: String?
    @Attribute(.externalStorage) var localPhotoData: Data?
    var nearbyBuildingKey: String?; var buildingFavoriteKey: String?; var walkDestinationKey: String?
    var estimatedWalkDuration: ProvenancedValue<TimeInterval>
    var zoneRule: ParkingZoneRule
    var parkingRestriction: ParkingRestriction?
    var importAliases: [String]?; var coordinateBeforeCorrection: GeoCoordinate?; var isHidden: Bool?
}

@Model final class TripTemplate {
    @Attribute(.unique) var id: UUID
    var name: String; var origin: GeoCoordinate?; var stops: [StopNode]; var preferredRideMode: RideMode?; var isPreferred: Bool
}

@Model final class TripRecord {
    @Attribute(.unique) var id: UUID
    var rideStartedAt: Date; var predicted: TripMetrics; var actual: TripMetrics
    var distanceMiles: ProvenancedValue<Double>?; var hashedSegmentIDs: [String]
    var weather: RideWeather?; var rideMode: ProvenancedValue<RideMode>
    var parkingSpotID: String?; var lockDuration: ProvenancedValue<TimeInterval>; var walkDuration: ProvenancedValue<TimeInterval>
    var visitedPlaceIDs: [String]; var context: TripContext { get set }
}

@Model final class SegmentStat {
    #Unique<SegmentStat>([\.segmentHash, \.weekdayCode, \.timeOfDayCode])
    private(set) var segmentHash: String; private(set) var weekdayCode: Int; private(set) var timeOfDayCode: String
    var emaSpeedMPH: ProvenancedValue<Double>; var emaWhPerMile: ProvenancedValue<Double>
    var sampleCount: Int; var speedVariance: ProvenancedValue<Double>; var whPerMileVariance: ProvenancedValue<Double>
    var preferenceFlags: SegmentPreferenceFlags
}

@Model final class IntelligenceProfile {
    @Attribute(.unique) var id: UUID
    var energyBaselines: EnergyBaselines; var usableCapacityWh: ProvenancedValue<Double>
    var capacityHistory: [CapacityObservation]; var seasonalEnergyBins: [SeasonalEnergyBin]
    var prepOverhead: ProvenancedValue<TimeInterval>; var exitOverhead: ProvenancedValue<TimeInterval>
    var routines: [LearnedRoutine]; var tradeOffWeights: TripTradeOffWeights?; var adaptiveReserve: AdaptiveReserveParameters?
    var chargingWindows: [ChargingWindow]
}

@Model final class VenueBinding {
    @Attribute(.unique) var id: UUID
    var matchField: VenueMatchField; var matchText: String; var coordinate: GeoCoordinate; var preferredRackID: String?
}
```

#### Key Engine Protocols
- `GATTLink` (`ScooterBLETransport.swift`), `Encryption2Crypto` (`Encryption2Crypto.swift`), `NinebotFrameCodec` (`NinebotFrameCodec.swift`), `KeychainBackend` (`KeychainCredentialStore.swift`)
- `WeatherProviding`, `ElevationProviding`, `EnergyLearning`, `EnergyPredicting`, `ScooterRouting` (`Phase3Contracts.swift`)
- `TripPositioning` (`TripLocation.swift`), `TripSourcing` (`TripSources.swift`), `NavigationSpeaking` (`NavigationSpeechService.swift`)
- `MultiStopPlanning` (`MultiStopPlanner.swift`), `FeasibilitySolving` (`FeasibilitySolver.swift`), `DetourComputing` (`DetourEngine.swift`), `ReachabilityComputing` (`ReachabilityEngine.swift`), `LocalCosts` (`LocalCosts.swift`)
- `IntelligenceCoordinating` (`IntelligenceCoordinator.swift`), `SegmentPerformanceProviding` (`SegmentPerformanceStore.swift`), `ScooterCommandExecuting` (`VehicleAutomationService.swift`)

---

### 5. BLE Protocol, Handshake & Hardware Safety

- **GATT Service & Characteristics (`ScooterBLEConstants.swift`, `CoreBluetoothGATTLink.swift`, `ScooterDiscovery.swift`):**
  - Primary (Ninebot Hospitality): Service `6E400001-0000-0000-006E-696E65626F74`, TX (write) `6E400002-0000-0000-006E-696E65626F74`, RX (notify) `6E400004-0000-0000-006E-696E65626F74`.
  - Fallback (Nordic UART): Service `6E400001-B5A3-F393-E0A9-E50E24DCCA9E`, TX `6E400002-B5A3-F393-E0A9-E50E24DCCA9E`, RX `6E400003-B5A3-F393-E0A9-E50E24DCCA9E`.
  - Node IDs: `app = 0x3E`, `ble = 0x21`, `controller = 0x20` (and BMS `0x07`).
- **Packet Framing (`NinebotFrameCodec.swift`):**
  - Plaintext: `[0x5A, 0xA5, payloadLen (<=251), source, destination, opcode, index] + payload`.
  - Wire (`sn` mode): `header (3B: 5A A5 len) + CTR_encrypt(body) + authTag (4B) + counterBE (2B)` (`total = payloadLen + 13`).
  - Opcodes: `read=0x01`, `write=0x02`, `writeNR=0x03`, `readACK=0x04`, `writeACK=0x05`, `notification=0x21`, `preComm=0x5B`, `setPwd=0x5C`, `auth=0x5D`, `openAcc=0x6A`.
- **Encryption2 & Handshake (`Encryption2Crypto.swift`, `HandshakeManager.swift`):**
  - Uses `CommonCrypto` (`CCCrypt` with `kCCAlgorithmAES128` + `kCCOptionECBMode`, `CC_SHA1`, `CC_SHA256`).
  - **Pre-Comm (`0x5B`, counter `0`):** XORs body with repeating 16-byte pad `AES_ECB(gen2F, SHA1(pad16(name) + pad16(gen2F))[0..<16])`, appends 16-bit `~sum` checksum (`gen2F = 97CFB802844143DE56002B3B34780A5D`). Scooter replies with `16B challenge + 14B serial`; `HandshakeManager` verifies case-insensitive 14-byte serial match (`identityMismatch` on mismatch).
  - **Session (`sn` mode):** `key = SHA1(pad16(pwd) + pad16(challenge))[0..<16]`; `nonce(counter, challenge) = [0x00, 0x00, counterHi, counterLo] + challenge[0..<8] + [0x00]`. Encrypts via AES-CTR (`blockIndex = 1...`) and authenticates header+body via 4-byte CBC-MAC XORed with `s0` (`blockIndex = 0`).
  - **AUTH (`0x5D`):** App sends `serial` encrypted with `sn(pwd, challenge)`, expects `index == 0x01`.
  - **Replay & Counter Handling:** `HandshakeManager` strictly enforces `counter > lastRX`, advances `lastTX = max(lastTX, lastRX) + 1` in `.ready` state, aborts on `UInt16.max` (`CryptoError.exhausted`), and `ScooterBLEActor` tracks `nonceDomains` (`SHA256(key + challenge[0..<8])`) to block nonce reuse.
- **Implemented Registers (`e3pro_registers.json`, `E3Readings.swift`, `RegisterMap.swift`, `ScooterBLEControls.swift`, `ScooterBLESettings.swift`):**
  - **Read-Only Verified:**
    - `0x20B4` (`soc`, 2B, `%`), `0x20B5` (`speed`, 2B, `tenths km/h / 16.09344` -> mph), `0x20B7` (`odometer`, 4B, `meters / 1609.344` -> mi), `0x203E` (`controller_temp`, 2B, `Int16 / 10.0` °C), `0x20B2` (`guard_mode`, 2B, bit `0x0002`), `0x078C` (`voltage`, 2B, `word / 100` V, 15–50V), `0x07A0` (`cell_group_voltages`, 26B, 10x `mV / 1000`), `0x0759` (`charge_cycles`, 2B, `Int`), `0x0796` (`battery_temp`, 4B, avg of two `Int16` °C).
  - **Read/Write (`Frame.isAllowedControlWrite` whitelist):**
    - `0x21:0x4D` (read-only, ACC/awake state), `0x21:0x01` (`openAcc` wake, `writeNR`/`openAcc`), `0x21:0x1C` (lock state 0/1, `writeNR`).
    - `0x20:0x75` (`ride_mode`, `0=walk, 1=drive, 2=sport, 3=eco`, read/write), `0x20:0x77` (`walk` mode 0/1, `writeNR`), `0x20:0x70`/`0x71` (MCU lock/unlock, payload `0x01`), `0x20:0x79` (`powerOff` = 1), `0x20:0x7A` (`tail_light_mode`, `0=flashing, 1=alwaysOn`), `0x20:0x8D` (`ambient_enabled`, 0/1), `0x20:0x8A`/`0x8B`/`0x8C` (`ambient_eco`/`drive`/`sport`, `1=breathing, 2=flowing, 3=rainbow`), `0x20:0x7F` (`kickStart` 1–10 km/h), `0x20:0x76` (`recovery` `0=Low, 1=Med, 2=High`), `0x20:0xF3` (`tractionControl` 0/1).
- **Safety Guards:**
  - `SET_PWD` (`0x5C`) is blocked unless `forceRepairConfirmation == true`, `isRiding == false`, and the 2-step `acknowledgeRepairWarning` -> `confirmRepair` -> `forceRepair` flow in `ScooterBLEConnection.swift` / `RegisterLabView.swift` is completed.
  - All control writes (`write`, `writeNR`, `openAcc`) require `handshake.state == .ready` and `hasFreshZeroSpeed` (`speedMPH == 0` measured within `1.5s`), except `openAcc` / `0x21:0x1C` lock while confirmed in standby.
  - `AmbientCooldownStore` + `VehicleAutomationService` enforce a persistent **30-second cooldown** (`UserDefaults` key `e3.ambient.lastWriteAt`) and change-only gating on `0x8A`–`0x8C` writes to prevent flash wear.

---

### 6. Navigation, Mapping & Energy Prediction Engine

- **Map Provider & APIs (`MapsConfiguration.swift`, `RideMap.swift`, `NavigationQuotaGate.swift`):**
  - Default provider: **Apple Maps** (`MKMapView`, muted dark config, no POI). Optional **Google Maps** (`GMSMapView` with `google_maps_obsidian.json`) when user supplies an API key and enables it; 6-second tile-render timeout offers one-tap `temporaryAppleFallback = true`.
  - **Quota & Privacy Guards:** `NavigationQuotaGate` enforces per-service daily/monthly `GoogleServiceBudget`s (default `.disabled` unless configured), Open-Meteo limits (`500/min`, `4000/hr`, `9000/day`), in-flight deduplication (`FlightKey`), and 15-min+ circuit breakers on `429` / `OVER_QUERY_LIMIT` / `RESOURCE_EXHAUSTED`. `EphemeralNavigationTransport` disables URL cache, cookies, and HTTP redirects.
  - **Elevation (`ElevationClient.swift`):** 25m `SpatialGrid` lookup order: `.campusDEM` -> cached `.openMeteo` (365-day TTL) -> Google Elevation API (<=150 pts) -> Open-Meteo `/v1/elevation` (100-cell batches).
  - **Weather (`WeatherContextClient.swift`):** 2 km `SpatialGrid` cache (15m fresh, 60m stale): Google Weather (`currentConditions` + 48h `forecast/hours`) -> Open-Meteo `/v1/forecast` fallback.
  - **Routing & Search:** `ScooterRouter` (Google Routes v2 `BICYCLE` + `WALK`), `DestinationSearchProvider` (Google Places/Routes or `MKLocalSearch`/`MKDirections(transportType: .cycling)`), `DestinationDiscoveryService` (Pro `searchText` -> Enterprise Details capped at 1,000/mo).
- **Exact Energy & Tracking Math (`EnergyPredictor.swift`, `SegmentCostKernel.swift`, `LiveTripTracker.swift`, `IntelligenceProfile.swift`):**
  - **Priors & Constants:** `metersPerMile = 1609.344`, `priorCapacityWh = 340.0`. Mode speeds: `eco = 10 mph`, `drive = 15 mph`, `sport = 18 mph`. Baseline priors: `eco = 11 Wh/mi`, `drive = 15 Wh/mi`, `sport = 21 Wh/mi`.
  - **Segment Cost Kernel (`SegmentCostKernel.wattHours`):**
    - `airspeed = max(0, (speedMPH + headwindMPH) / speedMPH)`
    - `wind = clamp(1 + 0.0125 * speedMPH * (airspeed^2 - 1), 0.70, 1.60)`
    - `flat = miles * baselineWhPerMile * learnedMultiplier * wind * (1 + 0.05 * stops)`
    - `gravityWh = massKg * 9.80665 / 3600`
    - `climb = gravityWh * max(0, riseMeters) / 0.78`
    - `regen = recoveryFraction * gravityWh * max(0, -riseMeters)` where `recoveryFraction` = `0.15` (low), `0.175` (medium), `0.20` (high) if `.measured`, else `0`.
    - `seasonalFactor` = learned seasonal bin or static cold factor `1 + 0.01 * max(0, 55 - fahrenheit)`.
    - `wattHours = max(0, (flat + climb) * seasonalFactor - regen)`.
  - **Range Bands (`EnergyPredictor.rangeBands`):**
    - `realistic = (max(0, charge% - reserve%) / 100 * usableWh) / rateWhPerMile`
    - `optimistic = realistic / 0.8`, `conservative = realistic / 1.2` (`±20%` consumption bands).
  - **Steep Grades & Coaching:** Flags `|grade| > 12%`. Recommends `.drive`/`.eco` if `.sport` arrival SoC `< reserve%`.
  - **200m Live Recalibration (`LiveTripTracker.swift`):**
    - Filters GPS fixes to `accuracy <= 25 m`. Every `200 m`: computes `consumedWh = ((startSoC - liveSoC) / 100) * usableCapacityWh`, derives `scale = clamp(observedWh / predictedSoFar, 0.5, 2.0)` (when `predictedSoFar > 0.5 && observedWh > 0`), and updates `recalibratedArrivalSoC` and `recalibratedFinalSoC` (round-trip subtracts `returnWh * scale`) with confidence `min(0.90, 0.50 + 0.07 * completedSegments)`.

---

### 7. UI, Design System & Screen-by-Screen Breakdown

- **`DesignSystem.swift` Tokens:**
  - **Palette:** `canvas = #090A0D`, `surface1 = #12141A`, `surface2 = #2D2D31`, `hairline = #707075 @ 40%`, `textPrimary = #F4F6FA`, `textSecondary = #9AA1B2`, `textTertiary = #636A7B`, `powerDraw = #E8F1FF`, `powerDrawAccent = #60A5FA`, `regen = #34D399`, `caution = #F59E0B`, `critical = #EF4444`, `stale = #7C8496`, `staleText = #949599`.
  - **Metrics & Spacing:** `xs=4`, `sm=8`, `md=12`, `lg=16`, `xl=24`, `xxl=32`; `hairlineWidth=1`, `minimumTouchTarget=56` (`.gloveTapTarget()`), `controlRadius=12`, `cardRadius=20`, `capsule = Capsule()`.
  - **Typography:** `.monospacedDigit()` everywhere; `HUD.compactSpeed = 72pt bold`, `HUD.speed = 112pt bold`, `instrument = .largeTitle semibold`, `reading = .title2 medium`, `detail = .subheadline medium`, `pill = .caption medium`.
  - **Card & Blending Helpers:** `.cockpitCard()` (`surface1` + 1pt `hairline` stroke), `.featheredEdges()` (top/bottom + leading/trailing 0%->100% alpha masks at 14%/86%).
- **Screens & Overlays:**
  - **Home / Parked (`ParkedDashboardView`):** `ParkedStatus` (connection dot, Connect/Pair, Settings gear, parked rack `PhotosPicker`) -> `ParkedScooterHero` (`e3pro_base` or `e3pro_headlight` + `e3pro_underglow` `.difference` + `.colorMultiply` + `.plusLighter` blend, 0.72 opacity in standby, SoC overlay) -> 4-tile `controls` grid (Lock, Power, Mode menu, Deck lights) -> `Where to?` card -> `ParkedRangeDisclosure` -> `Controls & lights` + `Battery & charging` + `Ride history` -> up to 2 `ParkedContextualCard`s (`.departure`, `.charging`, `.parking`, `.errand`) -> bottom `Cockpit` capsule + Copilot orb. Edge swipes: left edge -> Cockpit, right edge -> Maps.
  - **Cockpit HUD (`CockpitHUDView`):** Full-screen `RideMap` (3D chase camera, `useGoogle: ride.nativeRoute ? false : nil`, hit-testing disabled while moving) + `CockpitTopBanner` (maneuver/distance or Free Ride status, exit chevron when stopped) + `CockpitTelemetryCluster` (speed, SoC, `CompactPowerBar`, arrival/return SoC & buffer pills) + `CockpitActionCluster` (voice mode cycle, repeat instruction, recenter, next stop, end route).
  - **Navigation / Map (`ScooterMapView`):** Full-screen `RideMap` with `ExploreBubblePill` (Round trip / One way / Keep reserve), `DetourCategoryBar` (when Google + corridor enabled), `MapSources` provenance pill, `ScooterMapActionsOverlay` (Recenter, Search, Planner, Copilot), and `ScooterMapOptionCard`. Launches `DestinationSearch`, `MultiStopPlannerSheet`, `CopilotSheetView`, and `MapPreferences`.
  - **Controls & Lighting (`ControlsPresetsSheet`, `AmbientEffectsSection`):** Quick-jump strip, Eco/Drive/Sport/Walk mode buttons, `AmbientEffectsSection` (master toggle, Tail light `Flashing`/`Always On`, per-mode Breathing/Flowing/Rainbow swatches with 30s cooldown timer), Ride Tuning (kick-start 1–5 mph, TCS, recovery), and Campus/Valet presets.
  - **Battery & Charging (`BatteryHealthView`, `ChargingSettings`):** Pack telemetry, Swift Charts voltage-sag & 10-cell-group imbalance plots, learned capacity history, 80%/100% ETAs, Always-On toggle, and 80% Smart Charge Guard HTTPS webhook.
  - **Ride History & Insights (`IntelligenceDashboardView`, `AccuracyChartsSection`):** Accuracy MAE/RMSE summary & charts, learned baselines/prep/exit/reserve/weights, editable routines, segment preferences, seasonal bins, charging windows, favorite racks, model reset dialogs, and `TripRecord` list.
  - **Settings (`SettingsSheet`, `SettingsCards`, `MapsSetupCard`, `RegisterLabView`):** BLE auto-connect & 5-min Segway release, QR/link import, Gemini & Google Maps Keychain setup + bundle ID/API diagnostics, spoken navigation voice/rate/ducking, cockpit/gesture toggles, map layer defaults, `AdvancedDiagnosticsCard` export, and `RegisterLabView` (TX/RX/RTT + 2-step `SET_PWD` Force Re-Pair).

---

### 8. Tests, Known Issues & Active TODOs

- **Test Suite (`E3CockpitTests/` — 77 Swift files):**
  - **BLE & Crypto:** `BLEPhase1Tests`, `BLEPhase1ActorTests`, `BLEPhase1RegisterTests`, `BLEReliabilityRegressionTests`, `E3LiveTests`, `E3VerifiedRegisterTests`, `ScooterDiscoveryTests`, `ScooterTelemetryTests`, `BLETestLink`, `BLEAuditFixture`. *(Note: `BLEPhase1Tests.testHardwareTXAndRXParity` throws `XCTSkip("Phase 0 has no hardware captures")` when `Fixtures/phase0_test_vectors.json` has `status == "awaiting-real-hardware-captures"`.)*
  - **Navigation, Routing & Energy:** `EnergyPredictorTests`, `LiveTripTrackerTests`, `MapBehaviorTests`, `MapsLiveSessionTests`, `RouteGuidanceTests`, `ScooterRouterTests`, `ReachabilityEngineTests`, `MultiStopPlannerTests`, `MultiStopSolverTests`, `FeasibilitySolverTests`, `DetourEngineTests`, `ElevationClientTests`, `WeatherContextClientTests`, `SpokenNavigationTests`, `GoogleMapsDiagnosticTests`, `GoogleTripClientTests`, `TripEngineTests`, `TripLocationTests`, `TripPlanningTests`, `TripRecordTests`, `TripSourcesTests`, `TripTemplateTests`, `RideMapTests`, `Stage6PlanningHostTests`.
  - **Intelligence, Copilot & Datebook:** `IntelligenceCoordinatorTests`, `IntelligenceProfileTests`, `IntelligenceSnapshotAdapterTests`, `PersonalEnergyModelTests`, `PersonalETAModelTests`, `ChargingAndAgingModelTests`, `DecisionAndReserveModelTests`, `DeparturePrepModelTests`, `ModelAccuracyTrackerTests`, `ParkingIntelligenceModelTests`, `RoutineAndContextEngineTests`, `SegmentPerformanceStoreTests`, `SegmentStatTests`, `CopilotProviderTests`, `CopilotToolRegistryTests`, `CopilotDestinationsTests`, `CopilotDiscoveryAndMemoryTests`, `CrossDayErrandOptimizerTests`, `MobilityCopilotServiceTests`, `DatebookAPIClientTests`, `DatebookIntegrationTests`, `DatebookItineraryBuilderTests`, `DatebookSyncServiceTests`, `VenueBindingTests`.
  - **Services, Models & UI:** `AppStateTests`, `Audit9CategoryTests`, `ReleaseRegressionTests` (renders PNG layout snapshots for `phone-layouts` CI artifact), `AmbientEffectsTests`, `ChargingGuardServiceTests`, `KeychainCredentialStoreTests`, `ProximityManagerTests`, `VehicleAutomationServiceTests`, `ParkingImportRecordTests`, `ParkingRepositoryTests`, `ParkingSpotTests`, `DataProvenanceTests`, `CockpitPreviewStateTests`, `CockpitRideTests`, `DestinationSearchTests`, `DrawerModelTests`, `ScaffoldTests`, `UsageDayTests`, `Phase5Fixture`.
- **Stubs, Architectural Debt & Unverified Hardware Items:**
  - **Stubbed UI in `RegisterLabView.swift`:** `captureSnapshot(slot:)` (line 201) and `runZeroStartProbe()` (line 205) return `.unavailable(reason: "... pending Phase 0 ...")` placeholders.
  - **Unused / Unwired Bridges:** `AppStateCommandBridge.writeUnderglow(_:)` (`AppState+Commands.swift:11`) returns `nil` (RGB underglow writes are unmapped on E3 Pro; `0x8A`–`0x8D` ambient effects are used instead). `PROJECT_STATE.md` notes Datebook sync, proximity unlock, and confirmed plug-in charge automation lack active UI switches / confirmed live plug-in register polling.
  - **File-Length Compliance:** All 167 app Swift files are `<= 250` lines (13 files sit between 245 and 250 lines: `IntelligenceCoordinator.swift` (250), `ParkedContextualCard.swift` (250), `HandshakeManager.swift` (249), `ScooterBLEConnectionManager.swift` (249), `ControlsPresetsSheet.swift` (249), `LiveTripTracker.swift` (248), `Stage6PlanningHost.swift` (248), `ParkingRepository.swift` (247), `RegisterLabView.swift` (246), `ScooterMapView.swift` (246), `AppState+Commands.swift` (245), `KeychainCredentialStore.swift` (245)).
  - **Pending On-Device Verification (`PROJECT_STATE.md`):** End-to-end iPhone hardware verification for upgrade/signing, QR pairing, standby wake/off, physical lock, gear writes, nonzero speed scaling, reconnection, readback, precise GPS, cycling coverage, Google quotas, and EventKit.
