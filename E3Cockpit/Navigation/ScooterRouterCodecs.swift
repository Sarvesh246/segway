import Foundation

enum ScooterRouterCodecs {
    static let fieldMask =
        "routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline," +
        "routes.legs.steps.navigationInstruction,routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration"

    private struct RoutesResponse: Decodable {
        struct Route: Decodable {
            struct Polyline: Decodable { let encodedPolyline: String? }
            struct Leg: Decodable {
                struct Step: Decodable {
                    struct Nav: Decodable { let instructions: String?; let maneuver: String? }
                    let navigationInstruction: Nav?
                    let distanceMeters: Double?
                    let staticDuration: String?
                }
                let steps: [Step]?
            }
            let duration: String?
            let distanceMeters: Double?
            let polyline: Polyline?
            let legs: [Leg]?
        }
        let routes: [Route]?
    }

    struct ParsedRoute: Sendable {
        let leg: RouteLeg
        let stopOffsetsMeters: [Double]
    }

    static func makeRequestBody(origin: GeoCoordinate, destination: GeoCoordinate, travelMode: String) throws -> Data {
        let body: [String: Any] = [
            "origin": ["location": ["latLng": ["latitude": origin.latitude, "longitude": origin.longitude]]],
            "destination": ["location": ["latLng": ["latitude": destination.latitude, "longitude": destination.longitude]]],
            "travelMode": travelMode,
            "computeAlternativeRoutes": true
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func parseRoutes(_ data: Data, kind: PathKind, fetchedAt: Date) throws -> [ParsedRoute] {
        let dec: RoutesResponse
        do {
            dec = try JSONDecoder().decode(RoutesResponse.self, from: data)
        } catch {
            throw NavigationFailure.malformed
        }
        guard let rawRoutes = dec.routes else { return [] }
        var seenPolylines: Set<String> = []
        var parsed: [ParsedRoute] = []

        for route in rawRoutes {
            guard let encoded = route.polyline?.encodedPolyline else { throw NavigationFailure.malformed }
            if !seenPolylines.insert(encoded).inserted { continue }
            guard let points = PolylineCodec.decode(encoded),
                  let distance = route.distanceMeters, distance.isFinite, distance > 0,
                  let durStr = route.duration, let seconds = POSIXFormatting.parseProtobufDuration(durStr) else {
                throw NavigationFailure.malformed
            }

            let rawSteps = (route.legs ?? []).flatMap { $0.steps ?? [] }
            let stepDistances = rawSteps.map { $0.distanceMeters }
            let allStepsHaveDistance = !rawSteps.isEmpty && stepDistances.allSatisfy {
                guard let d = $0 else { return false }
                return d.isFinite && d >= 0
            }
            let sumStepMeters = allStepsHaveDistance ? stepDistances.compactMap { $0 }.reduce(0, +) : 0
            let canLocateSteps = allStepsHaveDistance && sumStepMeters > 0

            let (cumArc, totalArc) = arcLengths(for: points)
            guard totalArc.isFinite, totalArc > 0 else { throw NavigationFailure.malformed }
            var steps: [RouteStep] = []
            var stopOffsets: [Double] = []
            var runningMeters = 0.0

            for (idx, raw) in rawSteps.enumerated() {
                let stepMetersP3: P3<Double>
                if let d = raw.distanceMeters, d.isFinite, d >= 0 {
                    stepMetersP3 = .estimated(d, confidence: 0, sampleCount: 0)
                    runningMeters += d
                } else {
                    stepMetersP3 = .unavailable(reason: "Step distance unavailable")
                }

                let stepSecP3: P3<Double>
                if let s = raw.staticDuration, let sec = POSIXFormatting.parseProtobufDuration(s) {
                    stepSecP3 = .estimated(sec, confidence: 0, sampleCount: 0)
                } else {
                    stepSecP3 = .unavailable(reason: "Step duration unavailable")
                }

                let endP3: P3<GeoCoordinate>
                if canLocateSteps, totalArc > 0 {
                    let offset = totalArc * (runningMeters / sumStepMeters)
                    let coord = pointAtOffset(offset, points: points, cumArc: cumArc)
                    endP3 = .estimated(coord, confidence: 0, sampleCount: 0)
                    let maneuver = raw.navigationInstruction?.maneuver
                    let isInterior = idx < rawSteps.count - 1 && offset > 0 && offset < totalArc
                    if isInterior, (maneuver == "TURN_LEFT" || maneuver == "TURN_RIGHT") {
                        if stopOffsets.last.map({ abs($0 - offset) > 1e-3 }) ?? true {
                            stopOffsets.append(offset)
                        }
                    }
                } else {
                    endP3 = .unavailable(reason: "Step end unavailable")
                }

                steps.append(RouteStep(
                    instruction: raw.navigationInstruction?.instructions,
                    maneuver: raw.navigationInstruction?.maneuver,
                    meters: stepMetersP3,
                    staticSeconds: stepSecP3,
                    end: endP3
                ))
            }

            let leg = RouteLeg(
                kind: kind,
                points: points,
                steps: steps,
                meters: .estimated(distance, confidence: 0, sampleCount: 0),
                seconds: .estimated(seconds, confidence: 0, sampleCount: 0)
            )
            parsed.append(ParsedRoute(leg: leg, stopOffsetsMeters: stopOffsets))
            if parsed.count >= 4 { break }
        }
        return parsed
    }

    private static func arcLengths(for points: [GeoCoordinate]) -> ([Double], Double) {
        var cum: [Double] = [0]
        cum.reserveCapacity(points.count)
        for i in 1..<points.count {
            cum.append(cum[i - 1] + points[i - 1].distance(to: points[i]))
        }
        return (cum, cum.last ?? 0)
    }

    private static func pointAtOffset(_ offset: Double, points: [GeoCoordinate], cumArc: [Double]) -> GeoCoordinate {
        guard let total = cumArc.last, total > 0 else { return points[0] }
        let clamped = min(total, max(0, offset))
        var edge = 0
        while edge + 1 < cumArc.count - 1 && cumArc[edge + 1] < clamped { edge += 1 }
        let segLen = cumArc[edge + 1] - cumArc[edge]
        let f = segLen > 0 ? (clamped - cumArc[edge]) / segLen : 0
        return PolylineCodec.interpolateGreatCircle(from: points[edge], to: points[edge + 1], fraction: f)
    }
}

extension RouteLeg {
    var tripEnginePath: TripEngine.Path? {
        guard let m = meters.value, let s = seconds.value, points.count >= 2 else { return nil }
        let mappedSteps = steps.compactMap { step -> TripEngine.Path.Step? in
            guard let text = step.instruction, !text.isEmpty, let end = step.end.value else { return nil }
            return TripEngine.Path.Step(instruction: text, end: end)
        }
        return TripEngine.Path(points: points, steps: mappedSteps, seconds: s, miles: m / 1609.344)
    }
}
