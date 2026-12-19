import Foundation

nonisolated enum AppLanguage: String, CaseIterable {
    case system
    case english = "en"
    case russian = "ru"

    static let preferenceKey = "interfaceLanguage"

    static let current: AppLanguage = {
        let preference = UserDefaults.standard.string(forKey: preferenceKey)
        if let preference, let language = AppLanguage(rawValue: preference), language != .system {
            return language
        }
        return Bundle.main.preferredLocalizations.first == AppLanguage.russian.rawValue ? .russian : .english
    }()

    var title: String {
        switch self {
        case .system: L10n.text("System")
        case .english: "English"
        case .russian: "Русский"
        }
    }

    fileprivate static let bundle: Bundle = {
        guard let url = Bundle.main.url(forResource: current.rawValue, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return .main }
        return bundle
    }()

    static let locale = Locale(identifier: current.rawValue)
}

nonisolated enum L10n {
    static func text(_ key: String, table: String? = nil) -> String {
        AppLanguage.bundle.localizedString(forKey: key, value: nil, table: table)
    }

    static func count(_ key: String, _ count: Int) -> String {
        format(key, Int64(count))
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: AppLanguage.locale, arguments: arguments)
    }
}
