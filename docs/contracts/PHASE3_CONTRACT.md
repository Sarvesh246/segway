# Phase 3 · E3Cockpit navigation and energy contract

Design lock for iOS 26+, Swift 6, one app target. Each file stays below 350 lines.
Provider update for 1.2.0. Google Maps SDK remains available for Google planning.
RideMap and DestinationSearch can use MapKit for independent phone maps and cycling directions.
WeatherKit stays out of scope.
Extract codecs, stores and geometry into small helpers.
TripEngine owns schedules and reserve decisions. Copilot, planner, HUD and reachability consume the same solve.

## Swift boundary

Foundation plus existing GeoCoordinate, RideMode, EnergyBaselines and ProvenancedValue. Protocols are exact requirements.
WeatherContextClient, ElevationClient and ScooterRouter are actors conforming to their respective ports.
EnergyPredictor is a stateless struct. Inject one shared quota actor, URLSession transport, clock and stores into clients.
On MainActor snapshot ParkingSpot.id and .coordinate after parking rules and user corrections. Never send SwiftData objects across actors.

```swift
import Foundation
typealias P3<T: Sendable> = ProvenancedValue<T>
enum ContextSource: String, Codable, Sendable { case google, openMeteo, campusDEM }
struct WeatherSample: Codable, Sendable {
    let start, end, fetchedAt: Date
    let source: ContextSource
    let fahrenheit, windMPH, windFromDegrees: Double
}
struct WeatherWindow: Sendable {
    let current: P3<WeatherSample>
    let hourly: [P3<WeatherSample>] // 48 UTC slots from floor(now/hour)
}
protocol WeatherProviding: Sendable {
    func weather(at point: GeoCoordinate) async throws -> WeatherWindow
}
struct HeightSample: Codable, Sendable {
    let meters: Double
    let source: ContextSource
    let fetchedAt: Date
}
struct Station: Sendable {
    let point: GeoCoordinate
    let alongMeters: Double
    let height: P3<HeightSample>
}
protocol ElevationProviding: Sendable {
    func profile(polyline: [GeoCoordinate]) async throws -> [Station]
}
enum RecoveryLevel: Sendable { case low, medium, high }
struct EnergyInputs: Sendable {
    let mode: P3<RideMode>
    let recovery: P3<RecoveryLevel>
    let massKg, usableWh, chargePercent, reservePercent: P3<Double>
    let rates: EnergyBaselines
}
protocol EnergyLearning: Sendable {
    func multiplier(from: GeoCoordinate, to: GeoCoordinate, mode: RideMode) -> P3<Double>
    func seasonalFactor(at date: Date, fahrenheit: Double, mode: RideMode) -> P3<Double>
    func usableCapacityWh(at date: Date) -> P3<Double>
}
struct RideTrace: Sendable {
    let stations: [Station]
    let meters, bicycleSeconds: P3<Double>
    let stopOffsetsMeters: [Double]
    let departure: Date
    let returnDeparture: Date? // nil for one way
    let weather: WeatherWindow
    var polyline: [GeoCoordinate] = [] // optional original geometry for grade overlays
}
struct GradeSpan: Sendable {
    let fromMeters, toMeters: Double
    let gradePercent: P3<Double>
    var points: [GeoCoordinate] = []
}
struct ModeCost: Sendable {
    let mode: RideMode
    let seconds, wh, batteryPoints, remainingPercent: P3<Double>
}
struct EnergyReport: Sendable {
    let selected: P3<ModeCost>
    let alternatives: [ModeCost]
    let coaching: P3<RideMode>
    let steep: P3<[GradeSpan]>
    var range: P3<EnergyRangeBands> = .unavailable(reason: "Range unavailable")
}
struct EnergyRangeBands: Sendable {
    let optimistic, realistic, conservative: Double
}
protocol EnergyPredicting: Sendable {
    func predict(_ trace: RideTrace, inputs: EnergyInputs,
                 learning: (any EnergyLearning)?) -> EnergyReport
}
struct RackTarget: Sendable {
    let id: String
    let coordinate: GeoCoordinate
}
struct RouteQuery: Sendable {
    let origin, entrance: GeoCoordinate
    let rack: RackTarget
    let departure: Date
    let energy: EnergyInputs
}
enum PathKind: Sendable { case bicycle, walk }
struct RouteStep: Sendable {
    let instruction, maneuver: String?
    let meters, staticSeconds: P3<Double>
    let end: P3<GeoCoordinate>
}
struct RouteLeg: Sendable {
    let kind: PathKind
    let points: [GeoCoordinate]
    let steps: [RouteStep]
    let meters, seconds: P3<Double>
}
enum RouteRank: Sendable { case fastest, shortest, mostEnergyEfficient }
struct RouteChoice: Sendable {
    let rack: RackTarget
    let access: RouteLeg
    let walk: RouteLeg?
    let energy: EnergyReport?
    let ranks: Set<RouteRank>
    let totalSeconds, totalMeters, deltaSeconds, deltaBatteryPoints: P3<Double>
}
protocol ScooterRouting: Sendable {
    func choices(for query: RouteQuery) async throws -> [RouteChoice]
}
enum NavigationFailure: Error { case invalidInput, missingKey, quota, offline, denied, malformed, noRoute }
```

Propagate CancellationError. Invalid geometry throws invalidInput. Context outages return unavailable slots/stations.
Routes failures throw NavigationFailure. Never return a fabricated path, empty success or synthetic live telemetry.
Use .measured only for actual observations at observation time. Provider models, terrain, interpolated cues, ETA,
range, deltas and energy are .estimated(confidence: 0, sampleCount: 0) until calibrated. Preserve learned evidence.
Required missing inputs propagate .unavailable(reason:). Otherwise oldest stale dependency wins via
.stale(value, lastMeasured: originalDate). Never refresh age on reads. Use .map for unit conversions.
Store neither secrets nor raw coordinates in logs. Use Keychain, HTTPS, ephemeral sessions and no URLCache.
Build queries via URLComponents with POSIX decimals. Never forward keys on redirect or to Open-Meteo.

## Quota gate

- Single-flight identical requests across screens before dispatch. Key by service, operation, normalized inputs,
  page token and credential scope. Only the last cancelled subscriber cancels transport. Discard superseded solves.
- Reserve one unit atomically per outbound HTTP attempt, including pages, fallback and failed calls. Persist per-service
  UTC day/month counters and cooldowns across restarts. Require explicit Google daily/monthly caps (unset or zero disables).
  Check caps before dispatch. Set project limits separately. Device counters cannot enforce shared Cloud quotas.
- Missing Google credential, exhausted local allowance, 429, RESOURCE_EXHAUSTED or explicit quota reason opens
  the service circuit. Respect Retry-After (seconds or HTTP date), minimum 15 min for remote exhaustion,
  through reset for known budget periods. No retry loops. Routes has no secondary provider.
- No fallback on cancellation, malformed success, generic auth denial or invalid input. Offline uses eligible cached
  context only. Timeouts/5xx use stale or unavailable. One 10 s timeout per attempt. No polling on GPS, pan or redraw.
- Per origin/rack/entrance solve: ≤3 Routes calls, one origin weather cell (≤3 Google + ≤1 Open-Meteo),
  ≤4 bicycle profiles (each ≤1 Google + ≤2 Open-Meteo). No new requests for ranking, coaching or reverse simulation.
  Fail closed on Open-Meteo quota. Free endpoint only for eligible noncommercial use. Count batched locations
  individually against local limits of 500/min, 4,000/hour and 9,000/day across both endpoints.

## Navigation/WeatherContextClient.swift

- GET `https://weather.googleapis.com/v1/currentConditions:lookup` and
  GET `https://weather.googleapis.com/v1/forecast/hours:lookup` with query
  `key=K&location.latitude=LAT&location.longitude=LON&unitsSystem=IMPERIAL`.
  Only hourly adds `&hours=48&pageSize=24`. Follow nextPageToken once as URL-escaped pageToken with identical parameters.
- Exact X-Goog-FieldMask for current and hourly respectively (no spaces or wildcard):

```text
currentTime,temperature.degrees,temperature.unit,wind.speed.value,wind.speed.unit,wind.direction.degrees
nextPageToken,forecastHours.interval,forecastHours.temperature.degrees,forecastHours.temperature.unit,forecastHours.wind.speed.value,forecastHours.wind.speed.unit,forecastHours.wind.direction.degrees
```

- Parse RFC3339 currentTime and interval.startTime/endTime in UTC. Require FAHRENHEIT and MILES_PER_HOUR.
  Reject nonfinite readings, negative speeds and invalid angles. Normalize 360 to 0. Calm needs no bearing.
  Index by [start,end), deduplicate starts, mark gaps unavailable. Never stretch the last hour.
- On any Google quota gate above, stop Google and replace the window atomically with one keyless GET
  `https://api.open-meteo.com/v1/forecast?latitude=LAT&longitude=LON&current=temperature_2m,wind_speed_10m,wind_direction_10m&hourly=temperature_2m,wind_speed_10m,wind_direction_10m&temperature_unit=fahrenheit&wind_speed_unit=mph&forecast_hours=48&timezone=GMT&timeformat=unixtime`.
  Read current.time and hourly.time (Unix seconds), matching variable keys and equal-length parallel arrays.
  Validate units. Nulls invalidate that slot. Hourly ends at start + 3600 s. Current ends at start + 900 s.
- Grid key G(s): floor meridional arc from south pole / s for row, then floor eastward arc from −180°
  at row midpoint / s for column (sphere R=6371008.8 m, wrap longitude, clamp latitude at poles).
  Cache one window per G(2000 m) in memory, first request coordinate, 900 s fresh from first fetch.
  Reindex on hour rollover. On failure retain last current and matching hours stale with original fetch date. Delete at age
  3600 s even offline, including derived copies. Purge on backgrounding and check age before every read. No Google weather archival in TripRecord or learning.
- Use current within its interval, otherwise hourly at segment start. Stale current is display-only.
  Meteorological wind comes FROM the given true bearing. Both bearings clockwise from north.
  `v_hw = v_wind * cos((theta_wind - theta_ride) * pi/180)` in mph. Positive opposes travel.

## Navigation/ElevationClient.swift

- Drop consecutive duplicates. Sum GeoCoordinate.distance along the decoded path to get L > 0. For n = min(149, ceil(L/75)),
  sample iL/n for i = 0...n by great-circle interpolation along edges. Preserve bends for display and both endpoints for physics.
- Probe persistent, device-local G(25 m) cells before network. Key by grid version, dataset revision, source, row and column.
  Use cell centers for misses, deduplicate in first-seen order and scatter back to stations. Commit only validated batches atomically.
  Seed campus cells from independently licensed Copernicus DEM covering campus bounds. Retain until dataset revision changes or reset.
  Open-Meteo cells expire after 365 days. Full coverage costs zero elevation calls in either direction, including after relaunch.
- Without a complete local layer GET `https://maps.googleapis.com/maps/api/elevation/json?locations=LAT,LON%7CLAT,LON&key=K`
  (one pipe-separated list, ≤150 pairs, six decimals, no path/samples or field mask). Require status OK, one finite
  results[i].elevation in meters per input, matching location/order. Google heights are transient for this solve only.
  Never persist Google geometry as a grid index or Google heights. Google-only misses can recur outside seeded coverage.
- On quota gate or OVER_QUERY_LIMIT use GET `https://api.open-meteo.com/v1/elevation?latitude=A,B&longitude=C,D`
  with aligned CSV batches ≤100, no key. Require equal-length finite elevation[] meters. OVER_DAILY_LIMIT is ambiguous,
  treat as denied unless quota confirmed. Mark failed cells unavailable. Never substitute sea level or bridge a missing pair.
  Use one source per profile. Prefer complete campus DEM then complete Open-Meteo. Otherwise request the entire
  profile from Google once. On fallback fill only missing Open-Meteo cells. Flag coarse DEM grades as estimates.

## Navigation/ScooterRouter.swift

POST `https://routes.googleapis.com/directions/v2:computeRoutes` with Content-Type: application/json, X-Goog-Api-Key: K and exactly
```http
X-Goog-FieldMask: routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline,routes.legs.steps.navigationInstruction,routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration
```
Essentials request template (replace numeric example coordinates). Never send routingPreference, intermediates, traffic or extra fields.
```json
{"origin":{"location":{"latLng":{"latitude":30.61,"longitude":-96.34}}},"destination":{"location":{"latLng":{"latitude":30.62,"longitude":-96.35}}},"travelMode":"BICYCLE","computeAlternativeRoutes":true}
```
- Require distinct origin and rack. Origin → recommended rack. Only HTTP 200 with absent/empty routes permits one WALK retry to rack (dismount, no scooter energy).
  Independently request WALK rack → entrance once, same body shape and alternatives flag. Omit walk if rack equals entrance.
  Share fastest valid walk across choices. Missing required walk fails noRoute. No direct-to-building scooter shortcut.
- Parse routes[] in response order, ≤4 unique paths by encodedPolyline. Decode signed delta E5 lat/lon, validate bounds,
  positive distanceMeters and protobuf duration seconds (fractional s suffix allowed). Reject broken geometry as malformed.
  Read legs[].steps[] in order, navigationInstruction.{instructions,maneuver}, distanceMeters and staticDuration.
  Missing cues allow overview only. Estimate step end at L × cumulative step meters / sum step meters if complete and positive.
  Replace GoogleTripClient.path GeoJSON/endLocation decoding. Adapt to TripEngine.Path only after validation, retain provenance
  alongside steps for RouteGuidance. Show Google beta warning about potentially missing sidewalks and cycling paths.
- Rank ascending total seconds (mode ETA + walk), total meters (access + walk), and selected one-way Wh respectively.
  Break ties by total seconds, meters, then response index. Union winning badges on one choice. Omit energy badge if any
  cost missing/stale or walking fallback. Sort fastest first. Signed deltas = choice minus fastest, seconds and battery
  percentage points (negative saves). Missing mode uses Google duration for comparison only. Never infer scooter legality.

## Navigation/EnergyPredictor.swift

Uncalibrated coefficients are planning priors. Validate finite positive mass (rider + scooter + load), rates and capacity,
charge and reserve in 0...100. Use EnergyBaselines[mode] (Eco/Drive/Sport 11/15/21 Wh/mi priors).
Read positive usable capacity from the immutable learning snapshot first, then EnergyInputs.usableWh
from IntelligenceProfile, then the estimated 340 Wh prior (368 Wh nominal for reference).
- For interval horizontal arc x > 0, d = x/L × route.distanceMeters / 1609.344 miles. Use forward initial bearing.
  Δh = next height − previous height in meters. Tag |100Δh/x| > 12 as Steep Grade with signed grade and clipped
  original polyline between offsets. Unknown heights make grade coverage and cost unavailable.
- Mode ETA = max(bicycleSeconds, 3600 × totalMiles / planningMPH), Eco/Drive/Sport planningMPH = 10/15/18.
  Allocate by x/L. Stop proxies are distinct interior step ends with TURN_LEFT or TURN_RIGHT maneuvers,
  projected to arc offsets (empty when unavailable). Count offsets in (start,end]. f_stops = 1 + 0.05 × count.
  Let r = max(0, (planningMPH + v_hw) / planningMPH). Use quadratic wind drag
  f_wind = clamp(1 + 0.0125 × planningMPH × (r² − 1), 0.70, 1.60), preserving the prior's slope at calm.
- E_flat = d × WhMi_mode × alpha_seg × f_wind × f_stops. g = 9.80665 m/s². E_up = m × g × max(Δh,0) / (3600 × 0.78).
  E_regen = eta_regen × m × g × max(−Δh,0) / 3600. Verified Energy Recovery register Low/Medium/High maps to
  0.15/0.175/0.20. Unknown, stale, disabled or unverified earns zero credit. Never read a UI preference as hardware.
- E_seg = max(0, (E_flat + E_up) × cold − E_regen) Wh. cold = 1 + 0.01 × max(0,55 − °F). Apply once.
  Stage 7 passes an immutable snapshot. Positive finite multiplier replaces alpha_seg = 1. Positive finite seasonalFactor
  replaces cold, never stacks. Normalize SeasonalEnergyBin to baseline after removing wind/stops, °C = (°F−32)×5/9.
- Sum unrounded Wh, batteryPoints = 100 × Wh / C_usable, remainingPercent = chargePercent − batteryPoints (retain deficits).
  Missing weather makes consumption unavailable. Without charge, Wh and battery points remain computable.
  Replace TripEngine.Battery distance-only math with summed reports.
  The range bands extrapolate the simulated route's Wh/mi using charge above reserve. Realistic uses the simulated
  rate, optimistic uses 80% of that rate, conservative uses 120%. These factors are planning priors.
- For a return, reverse stations and offsets (L−s), negate Δh and rotate relative wind angle by 180° once (reverse ride
  bearing, keep absolute wind FROM). Re-evaluate weather at returnDeparture + elapsed and directional learning. Sum both legs.
  Walk time stays outside ModeCost. Simulation gives no reverse directions. If Sport falls below reserve, recommend first feasible Drive then Eco after full
  recomputation, expose time and battery costs for both. No stale decisions, automatic writes or motion-lock bypass.
  No feasible downgrade returns unavailable coaching. Evaluate reserve on the entire requested trip before rounding.

## Acceptance and references

Fixture tests must pin both masks, both modes, pagination and page-two 429, missing keys, cancellation, concurrent caps,
899/900/3600 s age boundaries, 150 stations → 100+50, warm restart zero terrain calls and no Google persistence.
Verify wind 10 mph north → north/east/south = +10/0/−10, 45°F → 1.10, exactly 12% untagged, reverse climb,
unknown recovery, learned replacement, tie badges, walking fallback and reserve crossover. Verify billed SKU in Cloud before release.
Show Google attribution, Open-Meteo attribution and Copernicus credit with source changes. Review applicable terms before shipping.
- [Weather](https://developers.google.com/maps/documentation/weather/reference/rest/v1/forecast.hours/lookup) · [Google retention](https://cloud.google.com/maps-platform/terms/maps-service-terms) · [Elevation policy](https://developers.google.com/maps/documentation/elevation/policies)
- [Routes](https://developers.google.com/maps/documentation/routes/reference/rest/v2/TopLevel/computeRoutes) · [Modes](https://developers.google.com/maps/documentation/routes/reference/rest/v2/RouteTravelMode) · [Elevation requests](https://developers.google.com/maps/documentation/elevation/requests-elevation)
- [Open-Meteo forecast](https://open-meteo.com/en/docs) · [Terrain](https://open-meteo.com/en/docs/elevation-api) · [Terms](https://open-meteo.com/en/terms)
