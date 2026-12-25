import Foundation

struct FileListDateDisplay: Equatable {
    enum DateFormat: Int, CaseIterable {
        case abbreviated, numeric, iso

        var title: String {
            switch self {
            case .abbreviated: L10n.text("Abbreviated")
            case .numeric: L10n.text("Numeric")
            case .iso: "ISO"
            }
        }

        func string(for date: Date) -> String {
            switch self {
            case .abbreviated: date.formatted(.dateTime.day().month(.abbreviated).year())
            case .numeric: date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year())
            case .iso: Self.isoFormatter.string(from: date)
            }
        }

        private static let isoFormatter = FileListDateDisplay.fixedFormatter("yyyy-MM-dd")
    }

    enum TimeFormat: Int, CaseIterable {
        case system, hours24, hours12

        var title: String {
            switch self {
            case .system: L10n.text("System")
            case .hours24: L10n.text("24-hour")
            case .hours12: L10n.text("12-hour")
            }
        }

        func string(for date: Date) -> String {
            switch self {
            case .system: date.formatted(date: .omitted, time: .shortened)
            case .hours24: Self.formatter24.string(from: date)
            case .hours12: Self.formatter12.string(from: date)
            }
        }

        private static let formatter24 = FileListDateDisplay.fixedFormatter("HH:mm")
        private static let formatter12 = FileListDateDisplay.fixedFormatter("h:mm a")
    }

    private static func fixedFormatter(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = pattern
        return formatter
    }

    var dateFormat: DateFormat = .abbreviated
    var timeFormat: TimeFormat = .system
    var showTimeWithEveryDate = false
    var useRelativeDates = true

    func string(for date: Date) -> String {
        if useRelativeDates {
            let calendar = Calendar.current
            if calendar.isDateInToday(date) { return L10n.text("Today, ") + timeFormat.string(for: date) }
            if calendar.isDateInYesterday(date) { return L10n.text("Yesterday, ") + timeFormat.string(for: date) }
        }
        let day = dateFormat.string(for: date)
        guard showTimeWithEveryDate else { return day }
        return day + (dateFormat == .iso ? " " : ", ") + timeFormat.string(for: date)
    }
}
