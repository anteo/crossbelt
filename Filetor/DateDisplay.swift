import Foundation

/// How dates and times are written in the file list. The settings are on the Rows page.
enum DateDisplay {
    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let hours24: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let hours12: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm a"
        return f
    }()
    private static let system: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    /// format: 0 abbreviated, 1 numeric, 2 ISO.
    static func date(_ d: Date, format: Int) -> String {
        switch format {
        case 1: return d.formatted(.dateTime.day().month(.twoDigits).year())
        case 2: return iso.string(from: d)
        default: return d.formatted(.dateTime.day().month(.abbreviated).year())
        }
    }

    /// mode: 0 follows the region set in macOS, 1 24-hour, 2 12-hour.
    static func time(_ d: Date, mode: Int) -> String {
        switch mode {
        case 1: return hours24.string(from: d)
        case 2: return hours12.string(from: d)
        default: return system.string(from: d)
        }
    }

    /// A date for the list columns, written the way the settings say.
    static func list(_ d: Date) -> String {
        let defaults = UserDefaults.standard
        let format = defaults.integer(forKey: "dateFormat")
        let timeMode = defaults.integer(forKey: "timeFormat")
        let withTime = defaults.bool(forKey: "dateWithTime")
        let relative = defaults.object(forKey: "relativeDates") as? Bool ?? true
        let cal = Calendar.current
        let time = time(d, mode: timeMode)
        if relative {
            if cal.isDateInToday(d) { return "Today, " + time }
            if cal.isDateInYesterday(d) { return "Yesterday, " + time }
        }
        let day = date(d, format: format)
        guard withTime else { return day }
        return day + (format == 2 ? " " : ", ") + time
    }

    /// A fixed sample date for the example line in Settings.
    static func example(format: Int) -> String {
        let sample = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 12)) ?? Date()
        return date(sample, format: format)
    }
}
