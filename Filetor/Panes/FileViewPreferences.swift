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

    var iconPreviews = UserDefaults.standard.bool(forKey: "iconPreviews") {
        didSet { UserDefaults.standard.set(iconPreviews, forKey: "iconPreviews") }
    }

    private init() {}
}
