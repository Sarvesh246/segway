import Foundation

enum WeatherCodecs {
    static let currentFieldMask =
        "currentTime,temperature.degrees,temperature.unit,wind.speed.value,wind.speed.unit,wind.direction.degrees,precipitation.probability.percent,precipitation.qpf.quantity"
    static let hourlyFieldMask =
        "nextPageToken,forecastHours.interval,forecastHours.temperature.degrees,forecastHours.temperature.unit,forecastHours.wind.speed.value,forecastHours.wind.speed.unit,forecastHours.wind.direction.degrees,forecastHours.precipitation.probability.percent,forecastHours.precipitation.qpf.quantity"

    private struct GoogleValue: Decodable { let degrees: Double?; let value: Double?; let unit: String? }
    private struct GoogleWind: Decodable { let speed: GoogleValue?; let direction: GoogleValue? }
    private struct GooglePrecipProb: Decodable { let percent: Double? }
    private struct GoogleQPF: Decodable { let quantity: Double?; let unit: String? }
    private struct GooglePrecipitation: Decodable { let probability: GooglePrecipProb?; let qpf: GoogleQPF? }
    private struct GoogleInterval: Decodable { let startTime: String?; let endTime: String? }
    private struct GoogleCurrent: Decodable {
        let currentTime: String?
        let temperature: GoogleValue?
        let wind: GoogleWind?
        let precipitation: GooglePrecipitation?
    }
    private struct GoogleHour: Decodable {
        let interval: GoogleInterval?
        let temperature: GoogleValue?
        let wind: GoogleWind?
        let precipitation: GooglePrecipitation?
    }
    private struct GoogleHourlyPage: Decodable {
        let nextPageToken: String?
        let forecastHours: [GoogleHour]?
    }

    private struct OpenMeteoResponse: Decodable {
        struct CurrentUnits: Decodable { let temperature_2m: String?; let wind_speed_10m: String? }
        struct Current: Decodable {
            let time: Double?
            let temperature_2m: Double?
            let wind_speed_10m: Double?
            let wind_direction_10m: Double?
            let precipitation: Double?
            let precipitation_probability: Double?
        }
        struct Hourly: Decodable {
            let time: [Double]?
            let temperature_2m: [Double?]?
            let wind_speed_10m: [Double?]?
            let wind_direction_10m: [Double?]?
            let precipitation: [Double?]?
            let precipitation_probability: [Double?]?
        }
        let current_units: CurrentUnits?
        let hourly_units: CurrentUnits?
        let current: Current?
        let hourly: Hourly?
    }

    static func parseGoogleCurrent(_ data: Data, fetchedAt: Date) throws -> WeatherSample {
        let dec = try JSONDecoder().decode(GoogleCurrent.self, from: data)
        guard let timeStr = dec.currentTime, let start = POSIXFormatting.parseRFC3339UTC(timeStr),
              let temp = dec.temperature?.degrees, dec.temperature?.unit == "FAHRENHEIT",
              let wind = dec.wind?.speed?.value, dec.wind?.speed?.unit == "MILES_PER_HOUR",
              let bearing = normalizeBearing(dec.wind?.direction?.degrees, windMPH: wind),
              temp.isFinite, wind.isFinite, wind >= 0 else {
            throw NavigationFailure.malformed
        }
        let prob = dec.precipitation?.probability?.percent
        let mm = normalizePrecipMM(dec.precipitation?.qpf)
        return WeatherSample(start: start, end: start.addingTimeInterval(900), fetchedAt: fetchedAt,
                             source: .google, fahrenheit: temp, windMPH: wind, windFromDegrees: bearing,
                             precipitationProbability: prob, precipitationMM: mm)
    }

    static func parseGoogleHourlyPage(_ data: Data, fetchedAt: Date) throws -> (samples: [WeatherSample], nextPageToken: String?) {
        let dec = try JSONDecoder().decode(GoogleHourlyPage.self, from: data)
        guard let hours = dec.forecastHours else { throw NavigationFailure.malformed }
        var out: [WeatherSample] = []
        for item in hours {
            guard let sStr = item.interval?.startTime, let eStr = item.interval?.endTime,
                  let start = POSIXFormatting.parseRFC3339UTC(sStr),
                  let end = POSIXFormatting.parseRFC3339UTC(eStr), end > start,
                  let temp = item.temperature?.degrees, item.temperature?.unit == "FAHRENHEIT",
                  let wind = item.wind?.speed?.value, item.wind?.speed?.unit == "MILES_PER_HOUR",
                  let bearing = normalizeBearing(item.wind?.direction?.degrees, windMPH: wind),
                  temp.isFinite, wind.isFinite, wind >= 0 else {
                throw NavigationFailure.malformed
            }
            let prob = item.precipitation?.probability?.percent
            let mm = normalizePrecipMM(item.precipitation?.qpf)
            out.append(WeatherSample(start: start, end: end, fetchedAt: fetchedAt, source: .google,
                                     fahrenheit: temp, windMPH: wind, windFromDegrees: bearing,
                                     precipitationProbability: prob, precipitationMM: mm))
        }
        let token = dec.nextPageToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (out, (token?.isEmpty == false) ? token : nil)
    }

    static func parseOpenMeteo(_ data: Data, fetchedAt: Date) throws -> (current: WeatherSample?, hourly: [WeatherSample]) {
        let dec = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
        if let cu = dec.current_units {
            guard cu.temperature_2m == "°F", (cu.wind_speed_10m == "mp/h" || cu.wind_speed_10m == "mph") else {
                throw NavigationFailure.malformed
            }
        }
        if let hu = dec.hourly_units {
            guard hu.temperature_2m == "°F", (hu.wind_speed_10m == "mp/h" || hu.wind_speed_10m == "mph") else {
                throw NavigationFailure.malformed
            }
        }
        var curSample: WeatherSample?
        if let cur = dec.current, let ts = cur.time, ts.isFinite,
           let temp = cur.temperature_2m, let wind = cur.wind_speed_10m,
           temp.isFinite, wind.isFinite, wind >= 0,
           let bearing = normalizeBearing(cur.wind_direction_10m, windMPH: wind) {
            let start = Date(timeIntervalSince1970: ts)
            curSample = WeatherSample(start: start, end: start.addingTimeInterval(900), fetchedAt: fetchedAt,
                                      source: .openMeteo, fahrenheit: temp, windMPH: wind, windFromDegrees: bearing,
                                      precipitationProbability: cur.precipitation_probability,
                                      precipitationMM: cur.precipitation)
        }
        guard let h = dec.hourly, let times = h.time, let temps = h.temperature_2m,
              let winds = h.wind_speed_10m, let dirs = h.wind_direction_10m,
              times.count == temps.count, times.count == winds.count, times.count == dirs.count else {
            throw NavigationFailure.malformed
        }
        var hourly: [WeatherSample] = []
        for i in times.indices {
            guard times[i].isFinite, let temp = temps[i], let wind = winds[i],
                  temp.isFinite, wind.isFinite, wind >= 0,
                  let bearing = normalizeBearing(dirs[i], windMPH: wind) else { continue }
            let start = Date(timeIntervalSince1970: times[i])
            let prob = (h.precipitation_probability?.indices.contains(i) == true) ? h.precipitation_probability?[i] : nil
            let mm = (h.precipitation?.indices.contains(i) == true) ? h.precipitation?[i] : nil
            hourly.append(WeatherSample(start: start, end: start.addingTimeInterval(3600), fetchedAt: fetchedAt,
                                        source: .openMeteo, fahrenheit: temp, windMPH: wind, windFromDegrees: bearing,
                                        precipitationProbability: prob, precipitationMM: mm))
        }
        return (curSample, hourly)
    }

    static func buildWindow(current: WeatherSample?, hourly: [WeatherSample], now: Date,
                            staleDate: Date?, reason: String) -> WeatherWindow {
        let floorHour = floor(now.timeIntervalSince1970 / 3600.0) * 3600.0
        var byStart: [TimeInterval: WeatherSample] = [:]
        for sample in hourly {
            let key = floor(sample.start.timeIntervalSince1970 / 3600.0) * 3600.0
            if byStart[key] == nil { byStart[key] = sample }
        }
        let curP3: P3<WeatherSample> = {
            guard let current else { return .unavailable(reason: reason) }
            if let staleDate { return .stale(current, lastMeasured: staleDate) }
            return .estimated(current, confidence: 0, sampleCount: 0)
        }()
        let slots: [P3<WeatherSample>] = (0..<48).map { offset in
            let slotStart = floorHour + Double(offset) * 3600.0
            let slotDate = Date(timeIntervalSince1970: slotStart)
            if let match = byStart.values.first(where: { slotDate >= $0.start && slotDate < $0.end }) ?? byStart[slotStart] {
                if let staleDate { return .stale(match, lastMeasured: staleDate) }
                return .estimated(match, confidence: 0, sampleCount: 0)
            }
            return .unavailable(reason: reason)
        }
        return WeatherWindow(current: curP3, hourly: slots)
    }

    private static func normalizeBearing(_ raw: Double?, windMPH: Double) -> Double? {
        if windMPH == 0, raw == nil { return 0 }
        guard let raw, raw.isFinite, (0...360).contains(raw) else { return nil }
        return raw == 360 ? 0 : raw
    }

    private static func normalizePrecipMM(_ qpf: GoogleQPF?) -> Double? {
        guard let q = qpf?.quantity, q.isFinite, q >= 0 else { return nil }
        if qpf?.unit == "INCHES" { return q * 25.4 }
        return q
    }
}
