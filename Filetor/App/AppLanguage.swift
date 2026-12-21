import Foundation

nonisolated enum AppLanguage: String {
    case english = "en"
    case russian = "ru"

    static let current = Bundle.main.preferredLocalizations.first.flatMap(AppLanguage.init(rawValue:)) ?? .english

    var title: String {
        switch self {
        case .english: "English"
        case .russian: "Русский"
        }
    }

    static let locale = Locale(identifier: current.rawValue)
}

nonisolated enum L10n {
    static func text(_ key: String, table: String? = nil) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: table)
    }

    static func count(_ key: String, _ count: Int) -> String {
        format(key, Int64(count))
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: AppLanguage.locale, arguments: arguments)
    }
}
