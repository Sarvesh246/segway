import Foundation

extension TripEngine.Path {
    struct Progress {
        let deviationMeters: Double
        let remainingFraction: Double
    }

    /// Fraction of the path remaining at a step's end, used to notice skipped turns.
    func remainingFraction(atStepEnd step: Step) -> Double? {
        progress(at: step.end)?.remainingFraction
    }

    /// Project onto each short route segment in a local east/north plane.
    /// Scale the resulting fraction by the provider's distance and duration.
    func progress(at fix: GeoCoordinate) -> Progress? {
        guard fix.isValid, points.count > 1 else { return nil }
        let longitudeScale = cos(fix.latitude * .pi / 180)
        let meters = 6_371_008.8 * .pi / 180
        func local(_ point: GeoCoordinate) -> (x: Double, y: Double) {
            let delta = (point.longitude - fix.longitude + 540).truncatingRemainder(dividingBy: 360) - 180
            return (delta * longitudeScale * meters, (point.latitude - fix.latitude) * meters)
        }
        var total = 0.0
        var along = 0.0
        var closest = Double.infinity
        var a = local(points[0])
        for point in points.dropFirst() {
            let b = local(point)
            let dx = b.x - a.x
            let dy = b.y - a.y
            let squared = dx * dx + dy * dy
            if squared > 0 {
                let t = min(1, max(0, -(a.x * dx + a.y * dy) / squared))
                let distance = hypot(a.x + t * dx, a.y + t * dy)
                let length = sqrt(squared)
                if distance < closest {
                    closest = distance
                    along = total + t * length
                }
                total += length
            }
            a = b
        }
        guard total.isFinite, total > 0, closest.isFinite else { return nil }
        return Progress(deviationMeters: closest, remainingFraction: max(0, 1 - along / total))
    }
}
