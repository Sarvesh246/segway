# Phase 5 · Local trip planning contract

**Status** Proposed Swift 6 interfaces and acceptance criteria. No new target, extension or live service entitlement.
Paths below are relative to `E3Cockpit/`. Each production and test Swift file must have **at most 249 physical lines**, including comments and blanks.

## One calculation per revision

`TripPlanning`, both Copilot entry points, Datebook, templates and the map submit intent to one planning actor.
Replace the old `TripEngine.solve/ordered` math with adapters. Keep `TripEngine.Stage` for guidance.
Only `MultiStopPlanner.evaluate` computes schedules and battery balances. Detours, optimization, fixes and
template replay call it on immutable inputs. Only the explicit discovery action can access Places.
All other Phase 5 operations make **zero network calls**, including Routes, Matrix, Optimization, Elevation,
Weather, Overpass, geocoding and Details. Starting guidance is a separate action outside this budget.
Never invoke Phase 3's network-backed `ScooterRouter.choices` from the evaluator.

### Swift surface

The following blocks are additive declarations in the app module. Import Foundation in each file.
Reuse `P3<T>` from Phase 3, exactly `ProvenancedValue<T>`. Add `Sendable` to the existing `ReachMode`
declaration. Keep the existing models unless a migration is explicitly specified below.

`Navigation/PlanningInputs.swift` and `Navigation/LocalCosts.swift`

```swift
struct VisitRule: Sendable {
    let deadline, occupiedUntil: P3<Date>?
    let prep, lock, minimumDwell: P3<TimeInterval>
    let optionalPriority: Int?
    let substitutes: [StopNode]
}

struct ChargeSupply: Sendable {
    let availableFrom, availableUntil: P3<Date>
    let netWatts, ceilingPercent: P3<Double>
}

struct TripIntent: Sendable {
    let id: UUID
    let origin: P3<GeoCoordinate>
    let earliestStart, requestedStart: P3<Date>
    let stops: [StopNode]
    let rules: [UUID: VisitRule]
    let energy: EnergyInputs
    let supply: ChargeSupply?
}

struct PathArc: Sendable {
    let id, tail, head: Int
    let reverseID: Int?
    let points: [GeoCoordinate]
    let meters, seconds, meanWh, sigmaWh: P3<Double>
    let samples: Int
}

struct AccessCost: Sendable {
    let rack: RackTarget
    let rideMeters, rideSeconds, walkIn, walkBack, wh: P3<Double>
    let arcIDs: [Int]
}

protocol LocalCosts: Sendable {
    var revision: UUID { get }
    var originNode: Int { get }
    var completeCoverage: Bool { get }
    func arcs(mode: RideMode) throws -> [PathArc]
    func access(from previous: RackTarget?, to stop: StopNode,
                mode: RideMode) throws -> AccessCost
}

struct PlanningFrame: Sendable {
    let revision: UUID
    let now: Date
    let intent: TripIntent
    let costs: any LocalCosts
}

protocol TripPlanningEngine: Actor {
    func install(_ frame: PlanningFrame) async throws -> PlanEvaluation
    func reach(_ revision: UUID, mode: ReachMode,
               minimumReserve: P3<Double>?) async throws -> ReachBands
    func detours(_ request: DetourRequest) async throws -> DetourReport
    func optimize(_ revision: UUID) async throws -> PlanEvaluation
    func resume(_ anchor: ProgressAnchor) async throws -> PlanEvaluation
    func solve(_ revision: UUID) async throws -> SolveOutcome
    func load(_ draft: TemplateDraft, events: [DatebookEvent],
              revision: UUID) async throws -> PlanEvaluation
    func apply(_ fix: PlanFix) async throws -> PlanEvaluation
}
```

- One `Navigation/PlanningEngine.swift` actor conforms to `TripPlanningEngine`.
  Inject one `MultiStopPlanner: MultiStopPlanning` into both `DetourEngine: DetourComputing`
  and `FeasibilitySolver: FeasibilitySolving`. Inject `ReachabilityEngine: ReachabilityComputing`
  and a local template resolver into the actor. Only DetourEngine receives a PlaceDiscovering
  dependency. Compare revisions before work and after each suspension. Reject obsolete work
  with CancellationError. Install and resume replace the frame. Optimize and solve return
  previews. Load resolves a new frame before installing it. Apply reconstructs changes from
  the current frame, never trusting a caller's verified output. A changed template origin
  requires a fresh local graph snap and cost revision. An origin-only frame permits reach
  and template selection with an empty, undetermined plan.
- A frame pins a validated origin, graph and rack versions, permissions, DEM, weather, calibration, learning,
  battery and schedule snapshots. Frame revision changes on any edit, clock rebase or source change.
  Cost revision identifies just the immutable cost inputs. Memoize arc tables per cost revision and mode,
  paths per directed endpoint pair, access policy and mode. Never reverse a cached path. Evict old revisions.
  Resolve capacity once with Phase 3's capacity selector and put that result in `energy.usableWh`.
- Rules are a bijection on unique stop IDs. A nil deadline means flexible, otherwise mirror its value
  in `StopNode.timing`. Missing required evidence is not flexibility. Fixed stops cannot be optional,
  substituted or shortened. Lower integers mean lower priority. Dwell is user input in seconds.
  A nil previous rack means the current snapped origin. Choose the preferred legal rack if specified,
  otherwise the first reachable rack in the shared parking repository's stable ranking, ties by ID.
  Use shortest legal pedestrian paths in each required direction with the shared walking pace.
  A terminal stop needs no walk back. A return to origin must be an explicit final leg.
- Require finite inputs, positive capacity, valid coordinates and dates, percentages in 0...100,
  nonnegative durations and minimum dwell no larger than dwell. No rounding before comparisons.
  Use seconds, meters, Wh and absolute instants. Translate local times at the boundary.
- Preserve measured timestamps only for observations. Predictions are estimated with the weakest
  contributing confidence and minimum supporting sample count, including zero for priors.
  Stale propagates the oldest stale date. Missing required data yields unavailable with reason.
  Stale or missing required evidence means undetermined, never an accepted fix or detour.
  Optional absence differs from a present but unavailable value. Throw `NavigationFailure.invalidInput`
  for malformed requests, `.noRoute` only for proven disconnection. Incomplete data is unknown.
  Propagate cancellation immediately. Check cancellation per heap pop, permutation and solver state.

## Navigation/ReachabilityEngine.swift

```swift
struct PathPolygon: Sendable {
    let shell: [GeoCoordinate]
    let holes: [[GeoCoordinate]]
}

struct ReachedSpan: Sendable {
    let arcID: Int
    let fraction: ClosedRange<Double>
    let samples: Int
}

struct EnergyContour: Sendable {
    let polygons: P3<[PathPolygon]>
    let spans: P3<[ReachedSpan]>
    let maximumDistanceMiles, budgetWh, reservePercent: P3<Double>
    let clipped: Bool
}

struct ReachBands: Sendable {
    let conservative, realistic, optimistic: EnergyContour
}

protocol ReachabilityComputing: Sendable {
    func bands(_ frame: PlanningFrame, mode: ReachMode,
               minimumReserve: P3<Double>?) async throws -> ReachBands
}
```

### Offline cost graph

1. Bundle a versioned College Station / Texas A&M OSM extract with attribution, license, bounds,
   checksum, directed adjacency arrays, reverse index and spatial index. Atomically replace only
   validated local packs. Split at legal junctions, grade stations and access changes. Preserve
   grade separation, barriers, turn restrictions (expanded turn states), one-way and campus scooter
   rules. Exclude prohibited, unknown-access and ride-dismount arcs from riding. Maintain separate
   walk connectivity. Match the nearest legal accessible path within 30 m, tie by ID, split at
   projection in both permitted directions. Require verified access to that projection. Never
   connect across a barrier or add an implied reverse. Outside coverage or no snap means unavailable.
2. Freeze costs at requested start for the whole comparison, including return and earlier-start trials.
   Use the same departure weather and local America/Chicago ISO weekday and six-hour bucket for
   every edge. This is a static forecast estimate. Invalidate and re-evaluate before applying a
   changed start or when context changes. No time-dependent weights inside Dijkstra.
3. Extract the per-segment routine from `EnergyPredictor.consumption` into one shared kernel.
   Feed directed rise from licensed local DEM, bearing-relative headwind via `EnergySegment.headwindMPH`,
   mass, mode rate, stops, seasonal and recovery inputs through that routine exactly once.
   Reverse traversal swaps heights and bearing and looks up its own statistics. Never build a DEM
   from Google Elevation. Missing required weather or height makes affected costs unknown.
4. Snapshot `SegmentStat` on the model actor by directed segment hash, weekday and bucket.
   Only use compatible, calibrated mode-normalized samples. Raw observations already containing
   wind and grade must be normalized by the learning layer first. Otherwise use the prior.
   For valid positive EMA rate r and n samples, baseline b Wh/mi, set w=n/(n+5).
   Supply multiplier 1+w*(r/b-1) via `EnergyLearning` once. With no match use n=w=0 and multiplier 1.
   Mean μ is the kernel's nonnegative Wh. For length L miles use
   σ = L * sqrt(wv * variance + (1-wv) * (0.20*b)^2), with wv=w only for n>=2 and finite
   nonnegative rate variance, otherwise wv=0 and omit the variance term. The five-sample
   shrinkage and 20% spread are design priors, not measured accuracy. For ride time use
   length / min(mode speed cap, valid learned speed or cap) in consistent units.
   Reject nonfinite weights. The planner uses the fastest legal path, breaking ties by μ then arc IDs.
   Its Wh is the sum of μ on that same path.

### Expansion and polygonization

Let C be usable Wh, q charge percent and r configured reserve. One-Way and Round-Trip use r.
Minimum-Reserve is one-way with max(r, supplied minimum), which requires a valid minimum.
Use B=C*max(0,q-rEffective)/100. At or below reserve return empty bands and zero distance.
A missing budget never means zero.

- Run separately with edge costs **max(0, μ+1.5σ)**, **μ**, **max(0, μ−1.0σ)**.
  These are additive risk scenarios, not quantiles of a path distribution. Use a min-heap
  ordered by (Wh, node ID), strict improvements only, stable adjacency order, skip stale entries.
  Seed origin at zero. Stop when minimum exceeds B. Keep labels at equality including zero-cost
  continuations. Record predecessor, traveled meters and minimum path sample count.
- F(v) is outward cost. For Round-Trip also run from origin on transposed adjacency using
  each **original directed cost** to obtain R(v), cost home. Require F(v)+R(v)<=B.
  Missing labels are infinity. A different legal return path is allowed. Never double F.
- For each directed arc u→v of cost a, outward cost at fraction x is F(u)+x*a.
  One-way clips to [0,min(1,(B-F(u))/a)] for reached u, using the full arc if a=0.
  For return add the cheaper legal continuation of (1-x)*a+R(v) and x*b+R(u)
  where b is the paired reverse cost **only if turning there is legal**. Omit illegal terms.
  Solve each affine inequality separately on [0,1], union the intervals. A constant term
  either admits the whole interval or none. Respect turn-state compatibility at both ends.
  Process the opposite direction independently. Split nonuniform edges before interpolation.
  Maximum distance is the largest outward predecessor length plus reachable partial length,
  divided by 1609.344. It is a network distance, never a radius.
- Clip actual polylines by arclength. On a fixed UTM 14N grid mark every 2 m cell intersecting
  a positive-length reached span. Trace exposed cell edges with filled cells on the left,
  separate diagonal contacts, close rings, retain holes and disconnected components, remove
  only collinear vertices and convert back to WGS84. Never use circles, convex hulls or fill
  gaps between branches. The grid is display geometry only. Membership uses graph costs.
  The same grid and ordered nonnegative weights guarantee conservative ⊆ realistic ⊆ optimistic.
  Assert inclusion before rendering. Never coerce multiple shells into one legacy boundary.
- Tag each span with the minimum n along its outward and required return witness including
  the partial edge. Split at witness switches. Style 0 as dotted, 1–4 dashed, >=5 solid.
  Mark truncated coverage as clipped and unknown beyond it. Replace the single-ring
  `TripMapSnapshot.Bands` payload with `ReachBands`. Render outer first.
  Per band use O((V+E) log V) search and O(V+E) graph storage plus touched grid cells.

## Navigation/MultiStopPlanner.swift

```swift
struct PlanEvaluation: Sendable {
    let revision: UUID
    let plan: MultiStopPlan
    let feasibility: FeasibilityResult
    let latestDeparture: P3<Date>?
    let latestStartByStop: [UUID: P3<Date>]
    let accessByStop: [UUID: AccessCost]
    let remainingWh: [UUID: P3<Double>]
    let finish: P3<Date>
}

struct ProgressAnchor: Sendable {
    let revision: UUID
    let completed: [MultiStopPlan.Visit]
    let remaining: PlanningFrame
}

protocol MultiStopPlanning: Sendable {
    func evaluate(_ frame: PlanningFrame) async throws -> PlanEvaluation
    func optimize(_ frame: PlanningFrame) async throws -> PlanEvaluation
    func resume(_ anchor: ProgressAnchor) async throws -> PlanEvaluation
}
```

Index stops 1...N. Start means beginning preparation, including for `plan.departure`.
For each visit define Aᵢ = prepᵢ + rideᵢ + lockᵢ + walkInᵢ, dᵢ = dwell,
Hᵢ = occupiedUntil or −∞, Dᵢ = entrance deadline or +∞, Wᵢ = walkBack or zero at terminal.
Use optional bounds internally, never persist sentinel dates.

1. **Backward.** Set Lₙ₊₁=+∞. In reverse, Uᵢ=Lᵢ₊₁−Wᵢ.
   If Hᵢ>Uᵢ record a hard downstream conflict that earlier departure cannot cure.
   Lᵢ=min(Dᵢ,Uᵢ−dᵢ)−Aᵢ. Store finite Lᵢ by stop. LatestDeparture=L₁.
   No deadline means nil. Conflicting or unknown bounds yield unavailable with reason.
   The last feasible wheel-roll time is L₁+prep₁. A deadline applies at the entrance.
2. **Forward.** s₁=requestedStart >= max(now, earliestStart). Arrival tᵢ=sᵢ+Aᵢ.
   Check tᵢ<=Dᵢ. Visit departure at the entrance is max(tᵢ+dᵢ,Hᵢ).
   Add Wᵢ to get sᵢ₊₁. Finish is the final entrance departure. Early class arrival
   cannot release the rider before class ends. Never infer an event duration twice.
3. **Energy.** E₀=C*q/100 after any validated pre-charge. Eᵢ=Eᵢ₋₁−whᵢ.
   Test Eᵢ>=C*r/100 at origin and every rack. Store 100*Eᵢ/C and the prefix minimum,
   sum actual leg costs for total Wh. Keep negative deficits for solving. Never display
   negative projected charge as a measured reading. No unmodeled dwell charging.
4. Collect every violated deadline ID, route failure and reserve breach. A proven violation
   is infeasible. Otherwise unknown required evidence is undetermined. Only fully checked plans
   are feasible. Unreachable suffix visits have unavailable outputs. Empty itineraries cannot start.
5. **Delay.** On revised GPS, actual arrival/departure, dwell, rack, event, mode or charge,
   preserve completed visits and use current time, position and fresh battery for the suffix.
   For a partial stage consume only its outstanding prep, path, lock, walk or dwell, once.
   Rebuild affected accesses, recompute backward bounds for all pending stops and forward from
   the anchor. Merge by ID. Cancel superseded work and publish only the newest revision atomically.
   Never apply a fix, change vehicle mode or spend quota during recalculation.
6. **Order.** Partition at fixed stops. Enumerate the Cartesian product of within-block
   permutations in stable UUID order, including identity. No crossing, editing or moving anchors.
   Recompute both adjacent legs and the whole schedule for each unique order. For a feasible
   baseline accept only feasible Pareto improvements in (finish−start,total Wh), at least one
   strict improvement and neither worse. For an infeasible baseline require feasibility first.
   Rank by elapsed seconds, Wh, then ordered UUID strings. Stream results, memoize costs, cap at
   40,320 orders. Report incomplete on truncation, never claim global optimality. Manual reorder
   must enforce the same block membership check in addition to existing ID validation.

## Navigation/DetourEngine.swift

```swift
enum PlaceQuery: Sendable {
    case nearby(types: [String])
    case text(String)
}

struct DiscoveryAction: Sendable {
    let id: UUID
    let query: PlaceQuery
    let center: GeoCoordinate
    let radiusMeters: Int
    let languageCode: String
}

struct DetourRequest: Sendable {
    let frame: PlanningFrame
    let beforeStopID: UUID
    let dwell, prep, lock: P3<TimeInterval>
    let localOptions: [StopNode]
    let discovery: DiscoveryAction?
}

struct DetourReport: Sendable {
    let revision: UUID
    let timeSlack: P3<TimeInterval>
    let energySlackWh: P3<Double>
    let matches: [DetourCandidate]
    let discoveryFailure: NavigationFailure?
}

protocol PlaceDiscovering: Sendable {
    func search(_ action: DiscoveryAction) async throws -> [StopNode]
}

protocol DetourComputing: Sendable {
    func options(_ request: DetourRequest) async throws -> DetourReport
}
```

### Insertion test

Use the pending active route with its next binding deadline or explicit user latest arrival.
Otherwise select the earliest future timed, non-all-day `DatebookEvent` by (start,id), resolve its
entrance and rack locally, use start as D and end as H. Never skip an unresolved earlier commitment.
For a route leading to a later commitment include the connection in the suffix. Require a finite
bound before paid discovery. Missing location, time bound, dwell, access or energy means no dispatch.

At the gap immediately before j use the baseline evaluated at its actual pending start sⱼ.

- T_slack = Lⱼ − sⱼ. E_slack = min(Eₖ − C*r/100) for k=j−1...N.
  With nonnegative costs and no en-route charge this is the terminal surplus.
  Preserve signs. If baseline is infeasible, invoke local solving first.
- For POI p replace the previous rack→j access with previous rack→p→j.
  Δt=Aₚ+Wₚ+A′ⱼ−Aⱼ, ΔE=whₚ+wh′ⱼ−whⱼ. Keep original j rack,
  prep, lock and all later choices fixed. p is flexible with no occupied-until.
  Dwell is excluded from Δt. Reject unless **Δt+dwell<=T_slack** and
  **ΔE<=E_slack**, then require a fully feasible forward/backward replay.
  Never use straight-line detour costs, a polygon containment test or a Routes call.
- Store addedDuration=Δt+dwell and addedEnergyWh=ΔE. Deduplicate by place ID or local
  stop ID. Sort by addedDuration, addedEnergyWh, stable source ID. Bind taps to revision.
  Reuse current results for dwell changes during the same presentation. Preserve local
  matches on discovery failure and distinguish failure from a successful empty page.

### Places API (New) admission and billing

Google lists separate monthly free usage thresholds of 5,000 for
[Nearby Search Pro and Text Search Pro](https://developers.google.com/maps/billing-and-pricing/pricing).
The application imposes **one stricter combined 5,000 dispatch ceiling per billing month**.
These fields trigger Pro. The free allowance does not automatically stop billing.

| Explicit action | POST under `https://places.googleapis.com/v1/` | JSON fields |
| --- | --- | --- |
| Category | [places:searchNearby](https://developers.google.com/maps/documentation/places/web-service/nearby-search) | includedTypes, locationRestriction.circle, maxResultCount=20, languageCode |
| Free text | [places:searchText](https://developers.google.com/maps/documentation/places/web-service/text-search) | textQuery, locationBias.circle, pageSize=20, languageCode |

Both send JSON, restricted credentials and exactly this header with no spaces in its value.

```http
X-Goog-FieldMask: places.id,places.displayName,places.location,places.types
```

1. Default to local options. Require a fresh explicit search submission, valid credential,
   connectivity, current frame, feasible baseline and slack. Skip if dwell alone exceeds
   slack and even the maximum possible access saving Aⱼ cannot cover the difference.
   Validate circle center and integer radius 1...50000 m, 1...50 distinct supported Nearby
   types or nonempty trimmed text. Send only the query, circle and language parameters above.
   No private titles, telemetry or route history. Text bias is not a geographic guarantee.
2. One action ID, at most one attempt. Never trigger on typing, panning, launch, redraw, auto-refresh,
   solver trials or template load. No pagination, endpoint fallback, wildcard, Details, retries,
   redirect following or speculative requests. Ignore malformed entries. Keep only the active
   presentation in memory. A new explicit refresh gets a new ID and spends a new permit.
3. Route **all** Places callers including `GoogleTripClient.search` and Copilot through
   `NavigationQuotaGate`. Add Nearby and Text service cases and a combined ledger.
   Before charging, coalesce simultaneous equal requests keyed by credential scope, endpoint,
   canonical sorted JSON (sorted unique types, trimmed text, exact circle and locale) and mask.
   Joiners pay zero. Remove flight on every exit. Cancel before dispatch if all subscribers leave.
4. At the only transport boundary atomically deduplicate action IDs and durably reserve one
   combined and one endpoint unit in the same transaction. Enforce configured daily, endpoint
   and combined limits before sending. At 4,999 allow exactly one. At 5,000 deny both.
   Never refund a dispatched timeout, cancellation, failed or empty response. On 429 or
   RESOURCE_EXHAUSTED open the circuit for max(60 s, Retry-After), or until reset for known
   period exhaustion. Deny credential errors until configuration changes.
5. Use an authoritative billing-account ledger across keys, projects and devices, calendar
   months in America/Los_Angeles, server clock, with no carryover. Use a single metered
   dispatcher or disjoint preallocated allowances whose sum fits the remaining budget.
   Account for other consumers first. Phase 3's UTC counters and device UserDefaults alone
   cannot enforce this. Missing authoritative allowance, corrupt persistence or failed
   reservation disables paid discovery. Never reset to zero on reinstall or clock rollback.
6. Follow [Places policies](https://developers.google.com/maps/documentation/places/web-service/policies),
   [service terms](https://cloud.google.com/maps-platform/terms/maps-service-terms) and
   [content restrictions](https://cloud.google.com/maps-platform/terms). Use Google Maps with
   required attribution for Places results. Keep OSM as an independent local routing dataset.
   Never feed Places coordinates into point-in-polygon analysis, train on results or enrich
   the graph with them. Discard provider fields on dismissal except permitted place IDs.
   If required attribution or use rights cannot be satisfied with this mask, disable discovery.

## Navigation/FeasibilitySolver.swift

```swift
struct ChargeWindowProposal: Sendable {
    let start, end: P3<Date>
    let addedWh, targetPercent: P3<Double>
}

enum PlanEdit: Sendable {
    case leaveEarlier(P3<Date>)
    case mode(RideMode)
    case order([UUID])
    case dwell(UUID, P3<TimeInterval>)
    case venue(UUID, StopNode)
    case precharge(ChargeWindowProposal)
    case drop(UUID)
}

struct PlanFix: Sendable {
    let baseRevision: UUID
    let edits: [PlanEdit]
    let verified: PlanEvaluation
}

enum SolveOutcome: Sendable {
    case alreadyFeasible(PlanEvaluation)
    case suggestion(PlanFix)
    case exhausted(PlanEvaluation)
    case undetermined(String)
}

protocol FeasibilitySolving: Sendable {
    func solve(_ frame: PlanningFrame) async throws -> SolveOutcome
}
```

Run the unchanged evaluator first. Stop on feasible or unknown. For a known failure search
**by edit count first**, then lexicographically by sorted rank vector, then by magnitude
within ranks, then elapsed time, Wh and stable IDs. Test every eligible single before any pair.
A feasible single drop beats every combination. Return the first verified minimum.
Do not call automatic optimization inside baseline evaluation or silently add edits.

| Rank | One atomic edit | Ordered domain and hard limits |
| --- | --- | --- |
| 1 | Leave earlier | Advance in whole seconds, least first, no earlier than max(now, earliestStart). For fixed other edits the only necessary trial is ceil(max(0,requestedStart−L₁)) seconds earlier. Skip zero, missing bounds and immutable occupied-time conflicts. |
| 2 | Switch mode | Sport → Drive then Eco, Drive → Eco, Eco has none. One whole-trip selection. Reprice paths, ride times and Wh. |
| 3 | Reorder | One nonidentity permutation within the planner's fixed blocks. Fewest pair inversions first, then UUID order. Evaluate even orders that trade time for energy. |
| 4 | Trim dwell | One flexible stop, positive whole seconds up to floor(dwell−minimumDwell), smallest cut first. Never shorten fixed occupancy. |
| 5 | Swap venue | One flexible stop, only preapproved equivalent local substitutes or current authorized results. Require strictly fewer local ride meters across both adjacent legs, or inbound only at terminal. Least relocation distance by local path first. Preserve original ID, rules and dwell. |
| 6 | Pre-charge | One continuous window before preparation, smallest sufficient target. No assumed outlet, wattage or extra departure delay. |
| 7 | Drop | Only the lowest numeric priority remaining optional flexible stop, ties by ascending UUID. Never delete the last stop or any required visit. |

For each combination construct the final stop set, then order, substitutions, dwell and mode,
then recompute bounds, derive the minimum earlier shift and charge. This dependency order
does not change search priority. Allow several trims or swaps on distinct IDs and successive
lowest-priority drops. Enumerate surviving IDs only. At most one shift, mode, order and charge.
Reject no-ops and edits to deleted stops. Canonicalize equivalent final intents, retaining
the least disruptive representation. Re-evaluate complete trials from original evidence.
Never prune a combination solely because its constituents failed separately.

For a fixed trial with no charge compute
`needWh = max(0, C*r/100 + sum(rideWh) − C*q/100)`.
Require needWh>0, valid positive sustained net battery watts P and a confirmed supply.
Target=q+100*needWh/C must not exceed min(100,ceilingPercent). Use the shared
`ChargingGuardService` energy/time helper, extracted for pure use. Reserve
ceil(3600*needWh/P) seconds ending at min(trialStart,availableUntil).
Start must be >=max(now,availableFrom). Credit only needWh and replay all constraints.
Do not count charging concurrently with preparation. Unknown taper or unsupported power
over that interval cannot establish feasibility. Never issue charger or scooter commands.

Stream candidates, check cancellation and stop at 100,000 distinct trial evaluations per solve.
A cap, unresolved cheaper candidate or incomplete graph affecting the answer yields
`.undetermined`, never a claim of minimality or impossibility. `.exhausted` means only that
the finite permitted edit domain failed. Use the same incomplete-search signal for planner
order truncation via the error below.

```swift
enum PlanningSearchError: Error { case incomplete }
```

Replace `TripPlanning.Request.apply(RelaxationProposal)` with `apply(PlanFix)` and expose
`SolveOutcome` alongside `PlannerResult`. Legacy single-change proposals cannot represent
combinations. Never emit `shiftDeadline`. On explicit stationary acceptance check revision,
refresh context, replay the exact edits and publish the whole plan only if still feasible.
A stale tap or changed feasibility requires a fresh proposal.

## Saved trip templates

`Navigation/TemplatePlanning.swift` owns value mapping. `Models/TemplateStore.swift` owns SwiftData.

```swift
struct SavedVisit: Codable, Sendable {
    let id: UUID
    let userLabel: String
    let independentEntrance: GeoCoordinate?
    let placeID, rackID, occurrenceID: String?
    let fixedAt: P3<Date>?
    let dwell, minimumDwell: TimeInterval
    let optionalPriority: Int?
}

struct TemplateDraft: Codable, Sendable {
    let version: Int
    let id: UUID
    let name: String
    let origin: GeoCoordinate?
    let visits: [SavedVisit]
    let mode: RideMode?
    let preferred: Bool
}

@MainActor protocol TemplateStoring: AnyObject {
    func list() throws -> [TemplateDraft]
    func save(_ draft: TemplateDraft) throws
    func remove(id: UUID) throws
}

protocol TemplateResolving: Sendable {
    func resolve(_ draft: TemplateDraft, current: PlanningFrame,
                 events: [DatebookEvent]) throws -> PlanningFrame
}
```

- Extend the existing `TripTemplate` with an optional versioned draft payload via a tested
  SwiftData migration. Version 1 is authoritative when present. The legacy nonoptional
  `StopNode.coordinate` cannot represent an unresolved ID. Keep legacy stops empty for new
  drafts and migrate readers together. No placeholder coordinates. Import old stops in order,
  retain IDs, dwell, fixed instants, rack, origin, preferred flag and mode. Default legacy
  minimum dwell to original dwell and optionalPriority to nil. Require independent source
  confirmation for ambiguous location or title data. Never silently lose legacy records.
- Validate unique IDs, nonempty names and stops, version, dwell bounds, valid independent
  coordinates or a resolvable reference, and mutually exclusive occurrence and fixed time.
  Upsert by template UUID in one transaction. At most one preferred draft, clear others
  atomically. Roll back failed writes. Reject unknown versions without overwriting.
  Save user intent only. Never persist Google display names, coordinates or types,
  learned snapshots, battery, predictions, candidate plans or charge windows in a template.
- Load into a copy. Use saved origin or current fix, saved mode or current selection.
  Resolve exact Datebook occurrence ID to fresh start/end and independent entrance.
  Expired absolute deadlines require explicit rebasing. Missing event, missing entrance,
  ID-only venue without an independent local match, unavailable rack or conflicting timing
  requires user resolution. Never auto-search, roll dates forward or turn fixed into flexible.
  Rebuild rules with current prep, lock, reserve and permitted substitutes. Recompute from
  fresh evidence via evaluate, then solve only when requested. Preferred means preselection.
  No auto-start, background discovery, automatic overwrite or implicit BLE change.

## File boundaries and release checks

Use separate files for `OSMGraphStore`, `GraphSnapper`, `SegmentCostKernel`, `LocalPathSearch`,
`ContourClipper`, `GridPolygonizer`, `PlanPasses`, `FlexibleOrders`, `PlacesRequest`,
`PlacesAllowance`, `RelaxationSequence`, `ChargeWindowCalculator` and template migration.
Keep the four named engines as thin coordinators implementing the corresponding protocols.
Keep SwiftData objects on their owning actor. Only Sendable values cross isolation.
Use DesignSystem tokens, monospaced numeric telemetry, provenance labels and stationary-only
editing and acceptance. Unknown motion locks controls. No planning function writes BLE.

Require matching XCTest files with injected clocks, graph fixtures and a counting transport.
Run preflight, strict Swift 6 iOS build and tests before marking implemented.

| Fixture | Required result |
| --- | --- |
| B=10 Wh, two-way edge forward 6, back 9, no alternate | One-way reaches end. Round-trip reaches exactly 2/3 with legal mid-edge return. Removing reverse and all return paths eliminates positive round-trip spans. |
| Directed cycle with outbound 6 and alternate return 3 | Round-trip reaches destination. Transposed search retains original costs. |
| μ=8, σ=2, B=7 | Costs 11, 8, 6. Only optimistic reaches full edge. Assert nesting on randomized graphs, holes, barriers, zero-cost cycles, missing DEM and sample counts 0/1/4/5. |
| C=300, q=50, r=10, minimum=25 | Ordinary budget 120 Wh, minimum-reserve budget 75 Wh. No calls for any mode or band. |
| Deadline 09:00, prep 60, ride 600, lock 30, walk 90 seconds | Latest preparation 08:47. At 08:45 slack is 120 seconds. A 90-second delta plus 30 dwell passes at exact energy equality. One extra second or Wh fails. |
| Occupied until 10:00, walk back 60, next latest start 10:00 | No earlier departure cures conflict. Delay preserves completed visits and never double-counts walk or battery. |
| Fixed anchors and incompatible mode | No crossing. Reject Eco if late. Verify all seven ranks against exhaustive small fixtures, single versus pair, deterministic ties and cap exhaustion. |
| Deficit 12 Wh, net 60 W | Require 720 seconds. Reject 719 seconds, excess target and missing power. |
| Simultaneous Nearby and Text at 4,999 | Exactly one dispatch. Identical concurrent requests share one permit. Test both masks, joins, cancellation, timeout, restart, month boundary, denied authority and legacy Copilot bypass. |
| Template migration and replay | Round-trip order and IDs, changed battery changes feasibility, deleted occurrence blocks, no provider payload saved, no network on load or solve. |

