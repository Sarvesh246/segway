# E3Cockpit Engineering Invariants

Target: iOS 26+, Swift 6 strict concurrency, SwiftUI, SwiftData, CoreBluetooth, Google Maps SDK, Swift Charts.
Architecture: Single App Target (1 Apple App ID for free sideloading; zero Widget/Live Activity extensions in v1).

## Non-Negotiable Rules
1. **Strict Modularity**: Keep every Swift file under ~350 lines. Extract helpers cleanly rather than creating monolithic files.
2. **Shared Core Engines**: Never duplicate routing, energy, parking, scheduling, or learning math across screens or Copilot tools.
3. **Explicit Data Provenance**: Every telemetry, range, ETA, and schedule output MUST use `ProvenancedValue<T>` (`measured`, `estimated`, `stale`, `unavailable`). Never fabricate live scooter values.
4. **BLE Safety**:
   - Implement Encryption2 with `CommonCrypto` AES-128 ECB (never `CryptoKit`).
   - Serialize all BLE I/O through `ScooterBLEActor` FIFO queue.
   - NEVER emit `SET_PWD` outside the explicit two-step Force Re-Pair confirmation flow.
   - Rate-limit RGB underglow writes (min 30s cooldown, change-only) to prevent flash wear.
5. **Visual Discipline**: All views MUST use tokens from `App/DesignSystem.swift`. Zero hardcoded `Color(hex:)`, zero neon gradients, zero heavy shadows, `.monospacedDigit()` on all numeric telemetry, and stationary-only locks above 0 mph.
6. **Sync State**: Read `PROJECT_STATE.md` before coding and list updates needed after finishing a task.
