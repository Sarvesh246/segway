# E3Cockpit project state

**Updated 2026-12-21 · Segway + 1.5.3 (18)**

## Commuter, Safety & Telemetry Suite (1.5.3)
- **AppIntents & Action Button Combos**: `LockScooterIntent`, `WakeScooterIntent`, `CheckRangeIntent`, `WhereDidIParkIntent`, `NavigateNextClassIntent`, `WakeAndUnlockComboIntent`, and `LockAndParkComboIntent`.
- **BLE Find My Scooter Radar**: `ScooterRadarService` + `ScooterRadarSheet` hot/cold RSSI ring, accelerating Geiger haptics, and stationary-guarded rear light flash (30s cooldown).
- **Maintenance & Tire PSI Tracker**: `MaintenanceTracker` + `MaintenanceSheet` tracking 14d/100mi tire checks, 300mi brake/stem-bolt checks, and before/after Wh/mi efficiency deltas.
- **Weather, Rain Window & Night-Glare HUD**: `CommuteWeatherAdvisor` parses Open-Meteo/Google precipitation + civil twilight for Home rain-window nudges, Cockpit wet-pavement caution, dusk HUD contrast dimming, and stationary after-sunset headlight nudges.
- **Anti-Theft & Safety**: `AntiTheftWatchService` (locked motion watch + unexpected BLE tether alarm with lock-screen `UNUserNotificationCenter` alerts), `RideMotionMonitor` (CoreMotion road-roughness auto-mapper feeding `SegmentPerformanceStore` + Fall/Hard-Impact 15s stillness / 30s countdown / HTTPS SOS webhook), and `HapticNavigationEngine` (CoreHaptics pocket turn & arrival cues).
- **Telemetry, ROI, Geofences, Voice & Clock Sync**: `PowerWatchdog` (live voltage-sag & cold-pack/ESC thermal stress HUD), `CommuteROILedger`, `RideReplaySheet` + `TripReplayCodec` (interactive chart scrubber, GPX export, ImageRenderer Ride Card), `CampusGeofenceStore` + `GeofenceManagerSheet` (dismount/construction routing avoidance & approach alerts), `VoiceCopilotEngine` (`SFSpeechRecognizer` + `AVSpeechSynthesizer`), `ParkAndLockSheet` (one-tap lock + pin + photo + tonight charge reminder), and quiet BLE/BMS clock sync (`0x21:0x26` / `0x07:0x10`).
- **Obsidian UI/UX Polish Pass**: Unified all v1.5.3 sheets (`MaintenanceSheet`, `GeofenceManagerSheet`, `ParkAndLockSheet`, `ScooterRadarSheet`, `RideReplaySheet`) on `CardSheet`/`DrawerLayout` obsidian chrome with hairline surfaces, metric unit support, live radar cooldown countdown, chart scrubber rule cursor, and haptics; refined Home quick actions & battery low-charge tints, Cockpit prioritized 2-pill advisories, Map & Search hairlines, Copilot composer send state, `SettingsSafetyCard` inset fields, and high-contrast `ImpactCheckInBanner` CTAs.

## Release
- One iOS 26 app, com.e3cockpit.app, Swift 6, existing Keychain services and SwiftData schema.
- Use python scripts/preflight_check.py and the exact main build-ipa run. Check phone-layouts,
  the arm64 E3Cockpit-unsigned-ipa package, then publish Segway-Plus-unsigned.ipa for personal signing.
- Local preflight passed. Check the matching main run for MapBehaviorTests, map previews and IPA.
- Any nonzero live speed locks menus and controls. Missed polls retain the lock until stopped or
  disconnected. Above 2 mph Cockpit stays open through stops. Dashboard battery ages out after 15s.
- Settings preserves setup across app switches. Charge automation needs a confirmed plug signal,
  currently unavailable from live polling (keys now unified across `ChargingSettings` and `AppState`).
  Proximity Unlock is live and clears RSSI on background entry (`resetRSSI`). Datebook sync has no
  active UI switch (BGTask registration deferred until EventKit background refresh is needed).

## Home and controls
- Home has an unframed scooter, power state, battery, lock, mode and deck lights.
  Swipe inward from the left for Cockpit and the right for Maps. Settings controls each gesture.
- Import a private serial/password pairing link or QR. Standby checks BLE 0x214D and reconciles
  with a controller probe (0x20:0xB4/0xB5) before confirming standby; `isScooterAwake` expires after 15s.
- Adaptive BLE timeouts (2.0s healthy, 3.2s weak signal) and single-request failure handling prevent
  transient distant-room read timeouts or GATT write errors from tearing down valid CoreBluetooth sessions.
- Power off (0x20:0x79) handles legitimate hardware BLE disconnects cleanly as `.sent`.
- Walk mode uses 0x20:0x77. Eco/Drive/Sport attempts 0x20:0x75 with readback and reports if firmware
  requires the handlebar button. Deck effects (0x20:0x8A/B/C/D) preserve change-only 30s cooldown and
  drive the scooter hero visualization.
- Vehicle-scoped `VehicleStateCache` preserves last-known telemetry with `.stale` provenance across drops.
- Reconnect after a drop no longer cancels itself. Dismissing settings drains in-flight reads.
- A five-minute release pause lets Segway Mobility connect (persisted across relaunch). Force Re-Pair
  stages `ble.pwdPending` in Keychain and requires two confirmations with session monitor stopped.
- CoreBluetooth `closing` state clears on both `.closed` and `.failed` (preventing Bluetooth toggle wedges),
  and cold-launch `willRestoreState` defers restored devices via `pendingRestoredDevice` until SwiftUI attaches.
- JSON backup (`E3BackupArchive` v2) exports/imports `TripTemplate` and `VenueBinding` alongside learning
  variance data, validates photos before modifying SwiftData, and applies `.replace` atomically in a private context.
- Weather/elevation/routing clients share `NavigationQuotaGate` (refunding 401/403 and transport failures) with
  Open-Meteo fallback, and `IntelligenceCoordinator` persists outlier-gating variances and learns from BMS-derived
  `.estimated` Wh drops (`>= 6 Wh`) when paired with a measured arrival SoC.

## Agentic Copilot and feel (1.3.0)
- Plain requests (lock, power, lights, navigate, open a screen, full report, rides) are parsed on the phone
  by `CopilotCommandParser` and run without Gemini. Everything else goes to Gemini (`gemini-3.5-flash`,
  falling back to `gemini-3.5-flash-lite`) with `control_scooter`, `navigate_to`, `open_screen` and report tools.
- `AppState+Agent` is the only executor. A model-proposed scooter change that the rider's own words did not
  ask for shows a Confirm button. Not exposed to Copilot: Force Re-Pair, Register Lab, backup import.
- Replies carry `CopilotCard`s (report, places, rides, action status). Edge swipes track the finger,
  unpaired Home shows a pairing card, Cockpit covers the map until GPS arrives.

- 1.4.0: with a Gemini key every message goes to the model; the on-phone parser only covers no key or
  no connection. Scooter changes need the model's `certainty: asked` (plus matching words once calendar or
  place text is in the chat), otherwise a Confirm button. Suggestions come from `CopilotSuggestionEngine`
  and `CopilotHabitStore` (UserDefaults, on device: questions, places learned from nights and class hours).

- 1.4.1: Copilot is back on `gemini-3.5-flash-lite` only (the slower `gemini-3.5-flash` left chats stuck on
  Thinking). 20 s per request, no retry after a timeout, 35 s per reply, 5 s location lookup. Settings has
  Test connection.

- Unreleased after 1.4.1: Copilot carries an E3 Pro guide (`ScooterKnowledge`, sourced from Segway's manual,
  spec page, the E2 Pro self-test codes and a parts seller's E3 list) and tutor-style rules for faults and
  how-it-works questions. Pushed with [skip ci], so not compile-checked.

- 1.5.0: Settings, Developer and Register Lab rebuilt on `SettingsKit` (grouped rows, pinned jump pills).
  Proximity unlock sits under Connection; Google Maps setup was removed from Register Lab.

- Releases renumbered 2026-12-19 (patch by default): 1.2.1=1.3.0, 1.2.3=1.3.1, 1.2.4=1.4.0, 1.2.5-1.2.7=1.4.1-1.4.3,
  1.3.0=1.5.0, 1.4.0=1.5.1, 1.5.0=1.5.2 (old=new). Binaries and older notes here use the old numbers.
  The next release is 1.5.3.

## Maps and history
- Spoken turn-by-turn navigation (`NavigationAnnouncementCoordinator`, `ManeuverAnnouncementPolicy`,
  `AVNavigationSpeechService`, `NavigationSpeechFormatter`, `OverpassRoadControlClient`) integrates into `RouteGuidance`
  with speed-aware thresholds, audio ducking, Personal Voice authorization & selection, Siri/Enhanced/Premium voice
  guidance, street-abbreviation expansion (`Dr`, `Ave`, `St`/`Saint`, directionals, routes), non-blocking OpenStreetMap
  traffic-light/stop-sign/crosswalk cues (graceful offline fallback), and background `location` + `audio` support.
- Mobility Copilot (`MobilityCopilotService`) defaults to `gemini-3.5-flash-lite` (replacing deprecated
  `gemini-2.5-flash`) and surfaces Gemini HTTP/API error messages in `CopilotProvider` fallbacks.
- Copilot resolves location from the phone when no map is open and sends a current-state summary with
  each question. Waking the scooter from chat needs a tap (`CopilotAction.wakeScooter`), then the original
  question is answered. Closing the sheet starts a new chat; the accepted plan stays startable.
- Google Maps diagnostics surface installed sideloaded Bundle IDs, tile status, and user-initiated
  Places/Routes tests, with non-destructive temporary Apple Maps fallback on tile timeout.
- The former phase 3 provider restriction is superseded for RideMap and DestinationSearch only.
  TripEngine and RouteGuidance serve direct routes, itinerary previews and Copilot.
- Shared `EnergyPredictor.rangeBands`, `resolvedCapacityWh`, and `resolvedReservePercent` drive
  home range disclosure (`ParkedRangeDisclosure`), `DestinationSearch` previews, `CopilotProvider`,
  `CopilotToolHandlers`, `Stage6PlanningHost`, and `IntelligenceCoordinator` consistently.
- `LiveTripTracker` and `RouteGuidance` share a single validated GPS fix owner, enforce 30s freshness,
  advance steps monotonically with accuracy tolerance, support deviation replanning with cooldown,
  preserve 200 m recalibration, compute full-session energy, and distinguish early End from completion.
- Overview and Cockpit share the validated rider fix but use separate follow states. The camera
  looks ahead only in Cockpit. Cycling search never substitutes walking. Route progress uses
  segment projection and warns after two off-route fixes. No automatic paid rerouting.
- Location expires after 30 seconds. Map settings persist. Nearby rack recommendations come
  from ParkingRepository. Walk Back opens Apple Maps walking directions. A disconnect while moving
  or without a fresh fix no longer creates a parking card. Attaching a photo saves the local rack.
- Exiting a free ride or ending navigation saves qualifying GPS rides of at least 50 m locally.
  Disconnected and unavailable measurements cannot supply live battery estimates.

## Still needs device or provider evidence
- Test upgrade and signing, QR acquisition, standby wake/off, physical lock, lights, gear changes,
  nonzero speed scale, reconnection and command readback on a parked paired E3 Pro.
- Verify precise GPS, cycling coverage, route progress, ride history, Google credentials and quotas,
  VoiceOver, charging webhook, Datebook and EventKit on an iPhone.

## Confirmed on the owner's phone (2026-12-19)
- Live Gemini replies, the redesigned Settings screens, scooter commands from Copilot chat and the edge
  swipe gestures work. This supersedes "not checked on a device" in earlier release notes for these four only.
- Earlier hardware A/B checks established several register readings, not end-to-end iPhone writes.
  Keep credentials, identifiers, session material and private hardware fixtures out of releases.
