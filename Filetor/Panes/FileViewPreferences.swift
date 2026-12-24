import Foundation
import Observation

@Observable
final class FileViewPreferences {
    static let shared = FileViewPreferences()

    var foldersFirst = UserDefaults.standard.object(forKey: "foldersFirst") as? Bool ?? true {
        didSet { UserDefaults.standard.set(foldersFirst, forKey: "foldersFirst") }
    }

    var calculateAllFolderSizes = UserDefaults.standard.bool(forKey: "calculateFolderSizes") {
        didSet { UserDefaults.standard.set(calculateAllFolderSizes, forKey: "calculateFolderSizes") }
    }

    var showExtensions = UserDefaults.standard.object(forKey: "showExtensions") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showExtensions, forKey: "showExtensions") }
    }

    var truncateNamesInMiddle = UserDefaults.standard.bool(forKey: "truncateNamesInMiddle") {
        didSet { UserDefaults.standard.set(truncateNamesInMiddle, forKey: "truncateNamesInMiddle") }
    }

    var dateFormat = FileListDateDisplay.DateFormat(rawValue: UserDefaults.standard.integer(forKey: "fileListDateFormat")) ?? .abbreviated {
        didSet { UserDefaults.standard.set(dateFormat.rawValue, forKey: "fileListDateFormat") }
    }

    var timeFormat = FileListDateDisplay.TimeFormat(rawValue: UserDefaults.standard.integer(forKey: "fileListTimeFormat")) ?? .system {
        didSet { UserDefaults.standard.set(timeFormat.rawValue, forKey: "fileListTimeFormat") }
    }

    var showTimeWithEveryDate = UserDefaults.standard.bool(forKey: "fileListShowTimeWithEveryDate") {
        didSet { UserDefaults.standard.set(showTimeWithEveryDate, forKey: "fileListShowTimeWithEveryDate") }
    }

    var useRelativeDates = UserDefaults.standard.object(forKey: "fileListUseRelativeDates") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useRelativeDates, forKey: "fileListUseRelativeDates") }
    }

    var dateDisplay: FileListDateDisplay {
        FileListDateDisplay(dateFormat: dateFormat, timeFormat: timeFormat,
                            showTimeWithEveryDate: showTimeWithEveryDate, useRelativeDates: useRelativeDates)
    }

    var iconPreviews = UserDefaults.standard.bool(forKey: "iconPreviews") {
        didSet { UserDefaults.standard.set(iconPreviews, forKey: "iconPreviews") }
    }

    private init() {}
}
