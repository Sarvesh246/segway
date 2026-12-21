import Foundation

struct CommuteWeatherAdvice: Equatable, Sendable {
    var rainWindowNudge: String? = nil
    var isWetPavementActive: Bool = false
    var wetCautionText: String? = nil
    var sunsetAt: Date? = nil
    var isAfterSunset: Bool = false
    var shouldDimNightHUD: Bool = false
    var shouldNudgeHeadlight: Bool = false
}

enum CommuteWeatherAdvisor {
    static let rainProbabilityThreshold = 45.0
    static let wetPrecipitationMMThreshold = 0.2

    static func evaluate(
        window: WeatherWindow?,
        nextDeparture: Date?,
        coordinate: GeoCoordinate?,
        isHeadlightOn: Bool?,
        isStationary: Bool,
        now: Date = .now
    ) -> CommuteWeatherAdvice {
        var advice = CommuteWeatherAdvice()

        if let current = window?.current.value {
            let prob = current.precipitationProbability ?? 0
            let mm = current.precipitationMM ?? 0
            if mm >= wetPrecipitationMMThreshold || prob >= 60 {
                advice.isWetPavementActive = true
                advice.wetCautionText = mm >= wetPrecipitationMMThreshold
                    ? "Wet pavement · Brake earlier"
                    : "Rain likely (\(Int(prob.rounded()))%) · Wet braking caution"
            }
        }

        if let hourly = window?.hourly {
            advice.rainWindowNudge = computeRainNudge(hourly: hourly, nextDeparture: nextDeparture, now: now)
        }

        let sunset = window?.current.value?.sunset
            ?? coordinate.flatMap { approximateSunset(at: $0, on: now) }
        advice.sunsetAt = sunset
        if let sunset {
            let civilTwilightEnd = sunset.addingTimeInterval(25 * 60)
            let duskStart = sunset.addingTimeInterval(-15 * 60)
            let cal = Calendar.current
            let hour = cal.component(.hour, from: now)
            let preDawn = hour < 6
            let afterDusk = now >= duskStart || preDawn
            advice.isAfterSunset = now >= sunset || preDawn
            advice.shouldDimNightHUD = afterDusk || now >= civilTwilightEnd
            advice.shouldNudgeHeadlight = advice.isAfterSunset && isStationary && (isHeadlightOn != true)
        }

        return advice
    }

    private static func computeRainNudge(
        hourly: [P3<WeatherSample>],
        nextDeparture: Date?,
        now: Date
    ) -> String? {
        let horizonEnd = (nextDeparture ?? now).addingTimeInterval(3 * 3_600)
        let upcomingRain = hourly.compactMap(\.value).first { sample in
            sample.end > now && sample.start <= horizonEnd && (
                (sample.precipitationMM ?? 0) >= wetPrecipitationMMThreshold
                    || (sample.precipitationProbability ?? 0) >= rainProbabilityThreshold
            )
        }
        guard let rain = upcomingRain else { return nil }
        let rainTime = rain.start.formatted(date: .omitted, time: .shortened)
        if let departure = nextDeparture {
            let leadMinutes = Int(rain.start.timeIntervalSince(departure) / 60)
            if leadMinutes <= 0 && rain.end > departure {
                return "Rain expected at \(rainTime) — pack rain gear or leave earlier."
            }
            if (1...35).contains(leadMinutes) {
                let leaveEarly = max(5, min(20, 25 - leadMinutes))
                return "Rain starts at \(rainTime) — leave \(leaveEarly) min early to stay dry."
            }
        } else if rain.start > now, rain.start.timeIntervalSince(now) <= 2 * 3_600 {
            return "Rain starts around \(rainTime) — plan a dry window."
        }
        return nil
    }

    /// NOAA-style civil sunset estimate so Night-Glare HUD works even completely offline.
    static func approximateSunset(at coord: GeoCoordinate, on date: Date) -> Date? {
        guard coord.isValid else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        guard let dayOfYear = cal.ordinality(of: .day, in: .year, for: date) else { return nil }
        let latRad = coord.latitude * .pi / 180.0
        let declination = -23.44 * .pi / 180.0 * cos(2.0 * .pi / 365.0 * Double(dayOfYear + 10))
        let zenith = 90.833 * .pi / 180.0
        let cosH = (cos(zenith) - sin(latRad) * sin(declination)) / (cos(latRad) * cos(declination))
        guard cosH >= -1.0, cosH <= 1.0 else { return nil }
        let halfDayHours = acos(cosH) * 180.0 / .pi / 15.0
        let tzOffsetHours = Double(TimeZone.current.secondsFromGMT(for: date)) / 3600.0
        let solarNoonLocal = 12.0 - (coord.longitude / 15.0 - tzOffsetHours)
        let sunsetHours = solarNoonLocal + halfDayHours
        let startOfDay = cal.startOfDay(for: date)
        return startOfDay.addingTimeInterval(sunsetHours * 3600.0)
    }
}
