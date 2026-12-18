# E3Cockpit project state

**Updated 2026-12-18 · Segway + 1.2.3 (11)**

## Release
- One iOS 26 app, com.e3cockpit.app, Swift 6, existing Keychain services and SwiftData schema.
- Use python scripts/preflight_check.py and the exact main build-ipa run. Check phone-layouts,
  the arm64 E3Cockpit-unsigned-ipa package, then publish Segway-Plus-unsigned.ipa for personal signing.
- Local preflight passed. Check the matching main run for MapBehaviorTests, map previews and IPA.
- Any nonzero live speed locks menus and controls. Missed polls retain the lock until stopped or
  disconnected. Above 2 mph Cockpit stays open through stops. Dashboard battery ages out after 15s.
- Settings preserves setup across app switches. Charge automation needs a confirmed plug signal,
  currently unavailable from live polling. Datebook sync and proximity unlock have no active UI switch.

## Home and controls
- Home has an unframed scooter, power state, battery, lock, mode and deck lights.
  Swipe inward from the left for Cockpit and the right for Maps. Settings controls each gesture.
- Import a private serial/password pairing link or QR. Standby checks BLE 0x214D before polling
  controller and BMS. Lock checks 0x211C. Wake uses openAcc. Power off uses 0x2079.
- Confirm zero speed before controller writes. Acknowledged fallback is limited to mode and power.
  Eco/Drive/Sport readback is 3/1/2 at 0x2075. Walk uses 0x2077.
- Deck master uses 0x208D. Per-mode 0x208A/B/C effects are change-only with a 30s cooldown.
  Tail light mode is 0x207A. No confirmed front lamp command. Use the handlebar power button.
- Reconnect after a drop no longer cancels itself. Dismissing settings drains in-flight reads.
- A five-minute release pause lets Segway Mobility connect. Force Re-Pair still requires two confirmations.

## Maps and history
- Apple Maps is the default phone map and cycling search provider. Google SDK planning, Places
  and Routes remain optional. Save keys in Settings. Restart after replacing an active SDK key.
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
  VoiceOver, gestures, charging webhook, Datebook and EventKit on an iPhone.
- Earlier hardware A/B checks established several register readings, not end-to-end iPhone writes.
  Keep credentials, identifiers, session material and private hardware fixtures out of releases.
