import Foundation

nonisolated enum AppLanguage: String {
    case english = "en"
    case russian = "ru"
    case german = "de"
    case french = "fr"
    case spanish = "es"
    case brazilianPortuguese = "pt-BR"
    case simplifiedChinese = "zh-Hans"
    case japanese = "ja"
    case italian = "it"

    static let current = Bundle.main.preferredLocalizations.first.flatMap(AppLanguage.init(rawValue:)) ?? .english

    var title: String {
        switch self {
        case .english: "English"
        case .russian: "Русский"
        case .german: "Deutsch"
        case .french: "Français"
        case .spanish: "Español"
        case .brazilianPortuguese: "Português (Brasil)"
        case .simplifiedChinese: "简体中文"
        case .japanese: "日本語"
        case .italian: "Italiano"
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
