import Foundation

/// Rider-facing clock times in the phone's 12- or 24-hour style.
enum ClockText {
    static func minute(_ minuteOfDay: Int, calendar: Calendar = .current) -> String {
        let start = calendar.startOfDay(for: .now)
        guard let date = calendar.date(bySettingHour: (minuteOfDay / 60) % 24, minute: minuteOfDay % 60,
                                       second: 0, of: start) else { return "—" }
        return date.formatted(date: .omitted, time: .shortened)
    }
}
