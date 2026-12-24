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
            case .numeric: date.formatted(.dateTime.day().month(.twoDigits).year())
            case .iso: Self.isoFormatter.string(from: date)
            }
        }

        private static let isoFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = .autoupdatingCurrent
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter
        }()
    }

    var dateFormat: DateFormat = .abbreviated

    func string(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) || calendar.isDateInYesterday(date) {
            let prefix = calendar.isDateInToday(date) ? L10n.text("Today, ") : L10n.text("Yesterday, ")
            return prefix + date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
        }
        return dateFormat.string(for: date)
    }
}
