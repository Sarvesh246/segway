# Phase 6 · Local Self-Improving Intelligence Contract

**Status:** Proposed Swift 6 interfaces, mathematical formulas, and acceptance criteria.  
**Scope:** Features 6–22 (17 local-only self-improving intelligence capabilities). Zero network calls, zero telemetry fabrication, single app target.  
**Path & Size Rule:** All paths below are relative to `E3Cockpit/`. Every production and test Swift file MUST have **at most 249 physical lines** (including comments and blank lines), with **zero circular dependencies**.

---

## 1. Architecture & Acyclic Dependency Graph

```
Models/ (SwiftData & Value Types: IntelligenceProfile, SegmentStat, TripRecord, RideComparison, BatteryLog, ParkingSpot, DataProvenance)
   ▲                                          ▲
   │                                          │
Navigation/ (Phase3Contracts: EnergyLearning, EnergyPredictor, MultiStopPlanner, ReachabilityEngine, ScooterRouter)
   ▲
   │  (Read-only conformance & immutable snapshot injection ONLY)
Intelligence/
   ├── IntelligenceSnapshotAdapter.swift   (Read-only adapter: conforms to EnergyLearning, builds LearningSnapshot)
   ├── IntelligenceCoordinator.swift       (Closed 5-step loop, 2.5σ gating, granular & full resets)
   ├── SegmentPerformanceStore.swift       (#6, #8, #17)
   ├── PersonalETAModel.swift              (#7)
   ├── PersonalEnergyModel.swift           (#10, #18)
   ├── ParkingIntelligenceModel.swift      (#9)
   ├── DeparturePrepModel.swift            (#12)
   ├── RoutineAndContextEngine.swift       (#11, #20)
   ├── DecisionAndReserveModel.swift       (#14, #15)
   ├── ChargingAndAgingModel.swift         (#16, #19)
   └── ModelAccuracyTracker.swift          (#21)
```

### Dependency Rules
1. `Navigation/` **never** imports or references concrete types in `Intelligence/`. It consumes only `EnergyLearning` (existing in `Navigation/Phase3Contracts.swift`) and immutable value inputs in `EnergyInputs`, `PlanningFrame`, and `LocalCosts`.
2. Leaf models inside `Intelligence/` depend **only** on `Models/` and `Foundation`/`SwiftData`. They never call each other directly.
3. `IntelligenceCoordinator` orchestrates the 9 leaf models and `IntelligenceProfile` persistence.
4. `IntelligenceSnapshotAdapter` is strictly **read-only**: it snapshots learned state once per `PlanningFrame.revision` or `ScooterRouter.choices` call and exposes immutable `Sendable` values.

---

## 2. Feature Coverage Matrix (Features 6–22)

| # | Capability | Owner File |
|---|---|---|
| 6 | Adaptive Route Learning | `Intelligence/SegmentPerformanceStore.swift` |
| 7 | Personalized ETA Learning | `Intelligence/PersonalETAModel.swift` |
| 8 | Route Preference Memory | `Intelligence/SegmentPerformanceStore.swift` |
| 9 | Parking Intelligence | `Intelligence/ParkingIntelligenceModel.swift` |
| 10 | Personal Energy Modeling | `Intelligence/PersonalEnergyModel.swift` |
| 11 | Routine Recognition | `Intelligence/RoutineAndContextEngine.swift` |
| 12 | Departure Time Learning | `Intelligence/DeparturePrepModel.swift` |
| 13 | Closed-Loop Post-Ride Feedback & Outlier Gating | `Intelligence/IntelligenceCoordinator.swift` |
| 14 | Personal Decision Learning | `Intelligence/DecisionAndReserveModel.swift` |
| 15 | Adaptive Battery Reserve | `Intelligence/DecisionAndReserveModel.swift` |
| 16 | Charging Habit Learning | `Intelligence/ChargingAndAgingModel.swift` |
| 17 | Time-Dependent Route Learning | `Intelligence/SegmentPerformanceStore.swift` |
| 18 | Seasonal Adaptation | `Intelligence/PersonalEnergyModel.swift` |
| 19 | Battery Aging Adaptation | `Intelligence/ChargingAndAgingModel.swift` |
| 20 | Contextual Learning | `Intelligence/RoutineAndContextEngine.swift` |
| 21 | Model Accuracy Tracking | `Intelligence/ModelAccuracyTracker.swift` |
| 22 | Granular/Full Reset & Read-Only Snapshot Injection | `Intelligence/IntelligenceCoordinator.swift` & `IntelligenceSnapshotAdapter.swift` |

---

## 3. Shared Provenance & Mathematical Primitives

Reuse `P3<T>` (`ProvenancedValue<T>`) from `Models/DataProvenance.swift`.

### Confidence Mapping
For any learned estimate with supporting sample count $n \ge 0$ and saturation constant $k > 0$:
$$c(n, k) = \frac{n}{n + k} \in [0, 1)$$
Default $k = 5$ unless overridden by a specific model below. Priors have $n = 0, c = 0$.

### Exponential Moving Average (EMA) & Running Variance
For smoothing factor $\alpha \in (0, 1)$, prior mean $\mu_{n-1}$, prior variance $\sigma^2_{n-1}$, and new finite observation $x_n$:
$$\mu_n = (1 - \alpha)\,\mu_{n-1} + \alpha\,x_n$$
$$\sigma^2_n = (1 - \alpha)\,\sigma^2_{n-1} + \alpha\,(x_n - \mu_{n-1})(x_n - \mu_n)$$
When $n = 1$: $\mu_1 = x_1$, $\sigma^2_1 = 0$.

### 2.5-Sigma Outlier Gate
Given mean $\mu$, variance $\sigma^2$, sample count $n$, and minimum gating count $n_{\min} = 5$:
$$z(x) = \frac{|x - \mu|}{\sqrt{\max(\sigma^2,\, \epsilon^2)}}$$
- If $n < n_{\min}$, the gate **passes** (unless physical bounds fail).
- If $n \ge n_{\min}$ and $z(x) > 2.5$, the sample is **rejected** (`outlierRejected`) and does not mutate model parameters.

---

## 4. File Contracts & Exact Formulas

### 4.1 `Intelligence/IntelligenceCoordinator.swift`
Coordinates the closed 5-step loop: **Predict → Observe → Compare → Learn → Apply**.

```swift
enum LearningEligibility: Equatable, Sendable {
    case eligible
    case skipped(reason: String)
}

struct LearningCycleReport: Equatable, Sendable {
    let tripID: UUID
    let eligibility: LearningEligibility
    let acceptedUpdates: [String]
    let rejectedOutliers: [String]
}

enum IntelligenceResetScope: Sendable {
    case energyBaseline(RideMode?)
    case usableCapacity
    case overheads(prep: Bool, exit: Bool)
    case segments(segmentHash: String?)
    case parking(spotID: String?)
    case routines(id: UUID?)
    case tradeOffWeights
    case adaptiveReserve
    case chargingWindows(id: UUID?)
    case accuracyHistory
    case all
}

@MainActor
protocol IntelligenceCoordinating {
    func processCompletedRide(_ record: TripRecord, batteryLog: BatteryLog?) -> LearningCycleReport
    func reset(_ scope: IntelligenceResetScope)
    func snapshot(at date: Date) -> LearningSnapshot
}
```

- **Trigger Gate (Step 2 Observe → Step 3 Compare):**
  A `TripRecord` is eligible iff:
  1. `(distanceMiles.value ?? 0) > 0.3` **OR** `rideDurationSeconds > 120` (where `rideDurationSeconds = actual.arrival - rideStartedAt`), **AND**
  2. At least one `.measured` outcome exists among `actual.arrival`, `actual.energyWh`, or `actual.arrivalSoCPercent`.
- **Step 1 (Predict):** Captured on `TripRecord.predicted` prior to ride start via `IntelligenceSnapshotAdapter`.
- **Step 2 (Observe):** Measured outcomes recorded on `TripRecord.actual`, `distanceMiles`, `lockDuration`, `walkDuration`, `parkingSpotID`, `weather`, and `BatteryLog`.
- **Step 3 (Compare):** `RideComparison(record)` computes deltas; `ModelAccuracyTracker` records raw accuracy **before** outlier gating so accuracy metrics remain unbiased.
- **Step 4 (Learn):** Dispatches eligible observations through the 2.5σ gate to each leaf model.
- **Step 5 (Apply):** Persists updated `IntelligenceProfile` / `SegmentStat` / `ParkingSpot` in SwiftData; subsequent `snapshot(at:)` calls reflect the new state.
- **Reset API:** `reset(_:)` restores targeted fields to `IntelligenceProfile` factory priors (or deletes matching `SegmentStat` / resets `ParkingSpot.estimatedWalkDuration`) without touching unrelated models.

---

### 4.2 `Intelligence/SegmentPerformanceStore.swift` (Features #6, #8, #17)

```swift
enum TimeRegime: String, Codable, Sendable {
    case weekdayRush      // Mon–Fri, 07:30–18:00 within [:45, :05] class-change window or 07:45–09:15 / 16:30–18:00
    case weekdayOffPeak   // Mon–Fri outside weekdayRush
    case weekend          // Sat–Sun
}

struct SegmentEstimate: Sendable {
    let speedMPH: P3<Double>
    let whPerMile: P3<Double>
    let preferenceMultiplier: Double
    let requiresDismount: Bool
}

protocol SegmentPerformanceProviding: Sendable {
    func estimate(segmentHash: String, at date: Date, timeZone: TimeZone,
                  fallbackSpeedMPH: Double, fallbackWhPerMile: Double) -> SegmentEstimate
}
```

- **Time-Dependent Bucketing (#17):**
  - `SegmentTimeOfDay` from local hour $h \in [0, 23]$: `overnight` $[0,6)$, `morning` $[6,12)$, `afternoon` $[12,18)$, `evening` $[18,24)$.
  - `TripWeekday` converted from `Calendar.current` (`1 = Sunday` → `7`, `2 = Monday` → `1`, ..., `7 = Saturday` → `6`).
  - Lookup fallback order:
    1. Exact `(segmentHash, weekday, timeOfDay)` if `sampleCount >= 3`.
    2. Same `(segmentHash, TimeRegime)` pooled mean weighted by `sampleCount`.
    3. Segment-wide pooled mean across all buckets for `segmentHash`.
    4. Mode baseline prior (`fallbackSpeedMPH`, `fallbackWhPerMile`) with `confidence = 0, sampleCount = 0`.
- **EMA Update (#6):** $\alpha = 0.20$, 2.5σ gated on both `speedMPH` and `whPerMile`.
- **Preference Memory (#8) & Legal/Dismount Rule:**
  - `preferenceMultiplier`: `.prefer` $\to 0.85$, `.neutral` $\to 1.00$, `.avoid` $\to 1.35$.
  - **Hard Invariant:** `requiresDismount == true` (or `ParkingZoneRule.dismount` / `.noRide`) **never** gets overridden by learned speed, preference, or time-of-day. Effective speed is clamped to walking pace $v_{\text{walk}} = 3.0\text{ mph}$ ($1.341\text{ m/s}$), and `preferenceMultiplier` only biases route selection among legal paths.

---

### 4.3 `Intelligence/PersonalETAModel.swift` (Feature #7)

```swift
struct PersonalETAModel: Sendable {
    func effectiveSpeedMPH(mode: RideMode, modeBaselineMPH: P3<Double>,
                           segmentSpeedMPH: P3<Double>) -> P3<Double>
    func updateModeSpeed(observedMPH: Double, mode: RideMode,
                         current: inout P3<Double>, variance: inout Double) -> Bool
}
```

- **Shrinkage Blend Formula:**
  Let $n_s$ be `segmentSpeedMPH`'s `sampleCount`, $v_s$ its value, and $v_m$ the rider's learned mode speed (prior: `EnergyPredictor.speedMPH(for: mode)` $\in \{10, 15, 18\}\text{ mph}$).
  $$w_s = \frac{n_s}{n_s + 5}, \qquad v_{\text{eff}} = w_s\, v_s + (1 - w_s)\, v_m$$
  Provenance confidence is $\min(c_{\text{seg}}, c_{\text{mode}})$ when both are estimated, or the available estimate's provenance.
- **Mode Speed EMA:** $\alpha = 0.20$, 2.5σ gated, clamped to $[3.0, 22.0]\text{ mph}$.

---

### 4.4 `Intelligence/PersonalEnergyModel.swift` (Features #10, #18)

```swift
struct PersonalEnergyModel: Sendable {
    func updateBaseline(observedWhPerMile: Double, seasonalFactor: Double,
                        gradeFactor: Double, mode: RideMode,
                        baselines: inout EnergyBaselines, variance: inout Double) -> Bool
    func seasonalFactor(at date: Date, fahrenheit: Double, mode: RideMode,
                        bins: [SeasonalEnergyBin], baselineWhPerMile: Double) -> P3<Double>
    func updateSeasonalBin(observedWhPerMile: Double, date: Date, fahrenheit: Double,
                           windMPH: Double, mode: RideMode, bins: inout [SeasonalEnergyBin])
}
```

- **Baseline Normalization (#10):**
  $$e_{\text{norm}} = \frac{E_{\text{actual,Wh}}}{d_{\text{mi}} \cdot f_{\text{season}} \cdot f_{\text{grade}}}$$
  Updated via EMA ($\alpha = 0.20$, 2.5σ gated), clamped to $[5.0, 45.0]\text{ Wh/mi}$.
- **Seasonal Adaptation (#18):**
  - `Season` derived from calendar month (Northern Hemisphere default: Dec–Feb `winter`, Mar–May `spring`, Jun–Aug `summer`, Sep–Nov `autumn`).
  - Temperature bins ($^\circ\text{C}$): `(<10)`, `[10, 20)`, `[20, 30)`, `(>=30)`.
  - If matching `SeasonalEnergyBin` has $n \ge 3$:
    $$f_{\text{season}} = \text{clamp}\left(\frac{\text{bin.whPerMile}}{\text{baseline[mode]}},\, 0.75,\, 1.60\right)$$
  - Otherwise falls back to `EnergyPredictor` cold-weather prior:
    $$f_{\text{prior}} = 1 + 0.01 \cdot \max(0,\, 55 - T_{^\circ\text{F}})$$
    with `confidence = 0, sampleCount = 0`.

---

### 4.5 `Intelligence/ParkingIntelligenceModel.swift` (Feature #9)

```swift
struct RackOverheadEstimate: Sendable {
    let spotID: String
    let lockDuration: P3<TimeInterval>
    let walkDuration: P3<TimeInterval>
    let selectionCount: Int
}

struct ParkingIntelligenceModel: Sendable {
    func observeParking(spot: ParkingSpot, lockSeconds: Double?, walkSeconds: Double?) -> Bool
    func rankScore(for spot: ParkingSpot, walkSeconds: Double, lockSeconds: Double,
                   weights: TripTradeOffWeights) -> Double
}
```

- **Lock & Walk EMA:** $\alpha = 0.25$, 2.5σ gated, bounded to $[0, 600]\text{ s}$. Updates `ParkingSpot.estimatedWalkDuration` when `walkSeconds` is `.measured`.
- **Composite Rack Score (lower is better):**
  $$S_{\text{rack}} = w_{\text{walk}} \cdot t_{\text{walk}} + w_{\text{travel}} \cdot t_{\text{lock}} - \text{favoriteBonus}$$
  Excludes spots where `parkingRestriction == .prohibited` or `isHidden == true`.

---

### 4.6 `Intelligence/DeparturePrepModel.swift` (Feature #12)

```swift
struct DeparturePrepModel: Sendable {
    func updatePrepOverhead(observedSeconds: Double, profile: IntelligenceProfile,
                            variance: inout Double) -> Bool
    func updateExitOverhead(observedSeconds: Double, profile: IntelligenceProfile,
                            variance: inout Double) -> Bool
    func recommendedWheelRoll(latestDeparture: Date, prepOverhead: P3<TimeInterval>) -> P3<Date>
}
```

- **EMA Update:** $\alpha = 0.20$, 2.5σ gated, clamped to $[0, 900]\text{ s}$.
- **Wheel-Roll Formula:** `latestWheelRoll = latestDeparture.addingTimeInterval(-prepSeconds)`, preserving `.estimated` provenance and minimum confidence.

---

### 4.7 `Intelligence/RoutineAndContextEngine.swift` (Features #11, #20)

```swift
struct ContextualSuggestion: Identifiable, Equatable, Sendable {
    let id: UUID
    let routine: LearnedRoutine
    let score: Double
    let confidence: Double
}

struct RoutineAndContextEngine: Sendable {
    func recordDeparture(at date: Date, timeZone: TimeZone, templateID: UUID?,
                         name: String, routines: inout [LearnedRoutine])
    func suggestions(at date: Date, timeZone: TimeZone, context: TripContext,
                     routines: [LearnedRoutine]) -> [ContextualSuggestion]
}
```

- **Circular Minute-of-Day Distance (#11):**
  $$\Delta_{\min}(m_1, m_2) = \min\big(|m_1 - m_2|,\, 1440 - |m_1 - m_2|\big)$$
  Matches an existing `LearnedRoutine` if $\Delta_{\min} \le 30\text{ min}$ and weekday overlaps (or `templateID` matches). Updates `typicalDepartureMinuteOfDay` via circular EMA ($\alpha = 0.25$). Promoted for UI/Copilot surfacing when `sampleCount >= 3`.
- **Contextual Ranking (#20):**
  $$S_{\text{ctx}} = w_{\text{time}} \cdot \exp\left(-\frac{\Delta_{\min}^2}{2 \cdot 30^2}\right) + w_{\text{day}} \cdot \mathbb{I}_{\text{weekday}} + w_{\text{purpose}} \cdot \mathbb{I}_{\text{template/purpose}}$$
  with $w_{\text{time}} = 0.5, w_{\text{day}} = 0.3, w_{\text{purpose}} = 0.2$.

---

### 4.8 `Intelligence/DecisionAndReserveModel.swift` (Features #14, #15)

```swift
struct DecisionAndReserveModel: Sendable {
    func updateTradeOffWeights(chosen: TripTradeOffWeights, alternatives: [TripTradeOffWeights],
                               current: inout TripTradeOffWeights)
    func adaptiveReservePercent(params: AdaptiveReserveParameters,
                                socRMSEPercentPoints: P3<Double>,
                                defaultFloorPercent: Double) -> P3<Double>
}
```

- **Personal Decision Learning (#14):**
  When the rider selects a non-fastest option, nudges `TripTradeOffWeights` (`travelTime`, `energy`, `walking`, `preferredSegments`) toward the chosen option's dominant normalized feature with step $\eta = 0.05$, then clamps each weight to $[0.05, 0.70]$ and renormalizes so $\sum w_i = 1.0$.
- **Adaptive Battery Reserve (#15):**
  Given `minimumSoCPercent` ($R_{\min}$, default `10.0`), `maximumSoCPercent` ($R_{\max}$, default `30.0`), `uncertaintyWeight` ($k_\sigma$, default `1.5`), and rolling SoC RMSE $\sigma_{\text{SoC}}$ (in percentage points):
  $$R_{\text{adaptive}} = \text{clamp}\big(R_{\min} + k_\sigma \cdot \sigma_{\text{SoC}},\, R_{\min},\, R_{\max}\big)$$
  If `isEnabled == false` or `socRMSEPercentPoints` is `.unavailable`, returns `defaultFloorPercent` with `.estimated(confidence: 0, sampleCount: 0)` (or `R_min` if configured).

---

### 4.9 `Intelligence/ChargingAndAgingModel.swift` (Features #16, #19)

```swift
struct ChargingAndAgingModel: Sendable {
    func observeChargingSession(plugIn: Date, unplug: Date, peakSoCPercent: Double,
                                timeZone: TimeZone, windows: inout [ChargingWindow])
    func observeCapacity(measuredDeltaWh: Double, deltaSoCPercent: Double,
                         chargeCycles: ProvenancedValue<Int>, at date: Date,
                         profile: IntelligenceProfile, variance: inout Double) -> Bool
}
```

- **Charging Habit Learning (#16):**
  Clusters plug-in/unplug sessions ($\Delta t \ge 15\text{ min}$) into `ChargingWindow` entries (`startMinuteOfDay`, `endMinuteOfDay`, `targetSoCPercent`), supporting overnight wrap (`endMinuteOfDay < startMinuteOfDay` = next local day).
- **Battery Aging Adaptation (#19):**
  Eligible when `deltaSoCPercent >= 25.0` and `measuredDeltaWh > 0`:
  $$C_{\text{obs}} = \frac{E_{\text{measured,Wh}}}{\Delta\text{SoC} / 100}$$
  Clamped to $[0.50 \cdot 340.0,\, 1.05 \cdot 340.0] = [170.0,\, 357.0]\text{ Wh}$, 2.5σ gated, and smoothed via slow EMA ($\alpha = 0.10$) into `IntelligenceProfile.usableCapacityWh`, appending a `CapacityObservation` to `capacityHistory`.

---

### 4.10 `Intelligence/ModelAccuracyTracker.swift` (Feature #21)

```swift
struct MetricAccuracy: Equatable, Sendable {
    let mae: Double
    let rmse: Double
    let bias: Double
    let sampleCount: Int
}

struct AccuracySummary: Equatable, Sendable {
    let etaMinutes: P3<MetricAccuracy>
    let arrivalSoCPP: P3<MetricAccuracy>
    let energyWhPerMile: P3<MetricAccuracy>
}

struct ModelAccuracyTracker: Sendable {
    static let windowSize = 30
    func summarize(_ records: [TripRecord]) -> AccuracySummary
}
```

- Evaluates the most recent `windowSize = 30` `TripRecord`s via `RideComparison(record).delta(metric)`.
- For $n \ge 1$ valid finite deltas $\{e_1, \dots, e_n\}$:
  $$\text{MAE} = \frac{1}{n}\sum_{i=1}^n |e_i|, \qquad \text{RMSE} = \sqrt{\frac{1}{n}\sum_{i=1}^n e_i^2}, \qquad \text{Bias} = \frac{1}{n}\sum_{i=1}^n e_i$$
  Confidence: $c = \min(1.0, \text{Double}(n) / 15.0)$. Returns `.unavailable` when $n = 0$.

---

## 5. Read-Only Adapter (`Intelligence/IntelligenceSnapshotAdapter.swift`)

All four Phase 3/5 engines receive **immutable, revision-pinned snapshots** — never live SwiftData `@Model` references.

```swift
struct LearningSnapshot: Sendable {
    let capturedAt: Date
    let baselines: EnergyBaselines
    let usableCapacityWh: P3<Double>
    let adaptiveReservePercent: P3<Double>
    let prepOverhead: P3<TimeInterval>
    let exitOverhead: P3<TimeInterval>
    let tradeOffWeights: TripTradeOffWeights
    let seasonalBins: [SeasonalEnergyBin]
    let segmentIndex: [String: SegmentEstimate]
    let rackOverheads: [String: RackOverheadEstimate]
}

struct IntelligenceSnapshotAdapter: EnergyLearning, Sendable {
    let snapshot: LearningSnapshot

    func multiplier(from: GeoCoordinate, to: GeoCoordinate, mode: RideMode) -> P3<Double>
    func seasonalFactor(at date: Date, fahrenheit: Double, mode: RideMode) -> P3<Double>
    func usableCapacityWh(at date: Date) -> P3<Double>
    func energyInputs(mode: P3<RideMode>, recovery: P3<RecoveryLevel>,
                      massKg: P3<Double>, chargePercent: P3<Double>,
                      fallbackReservePercent: P3<Double>) -> EnergyInputs
    func visitPrepOverhead() -> P3<TimeInterval>
    func rackOverhead(spotID: String) -> RackOverheadEstimate?
}
```

### Engine Injection Points
1. **`EnergyPredictor` & `ScooterRouter`:** Receive `IntelligenceSnapshotAdapter` as `any EnergyLearning`. Calls `multiplier(from:to:mode:)`, `seasonalFactor(at:fahrenheit:mode:)`, and `usableCapacityWh(at:)`.
2. **`MultiStopPlanner`:** Receives learned `EnergyBaselines`, `usableWh`, and `reservePercent` via `TripIntent.energy` (`EnergyInputs`), `prepOverhead` via `VisitRule.prep`, and learned rack lock/walk durations via `LocalCosts.access(from:to:mode:)`.
3. **`ReachabilityEngine`:** Receives learned `usableWh` and `adaptiveReservePercent` via `TripIntent.energy` (`EnergyInputs`), and learned segment `meanWh` / `sigmaWh` on `LocalCosts.arcs(mode:)`.

---

## 6. Acceptance Criteria

1. Every Swift file in `E3Cockpit/Intelligence/` and its unit test files is **$\le 249$ physical lines**.
2. `swift test` / Linux Swift 6 strict-concurrency harness passes with zero data-race warnings; `LearningSnapshot` and `IntelligenceSnapshotAdapter` are `Sendable`.
3. Rides $\le 0.3\text{ mi}$ and $\le 120\text{ s}$ are rejected by `IntelligenceCoordinator` without mutating models.
4. Outliers $> 2.5\sigma$ (when $n \ge 5$) are rejected from model updates while still counted in `ModelAccuracyTracker`.
5. `requiresDismount` segments never exceed walking pace regardless of learned `emaSpeedMPH` or `SegmentPreferenceFlags.Preference`.
6. Every granular reset and `reset(.all)` restores priors cleanly without affecting unrelated models.
