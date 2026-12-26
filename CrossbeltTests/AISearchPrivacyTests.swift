import Foundation
import Testing

@Test(arguments: ["de", "en", "es", "fr", "it", "ja", "pt-BR", "ru", "zh-Hans"])
func aiSearchPrivacyExplanationIsAvailableInTheAppLanguage(language: String) throws {
    let stringsURL = try #require(Bundle.main.url(forResource: "Localizable", withExtension: "strings",
                                                  subdirectory: nil, localization: language))
    let languageDirectory = stringsURL.deletingLastPathComponent()
    #expect(languageDirectory.lastPathComponent == "\(language).lproj")
    let bundle = try #require(Bundle(url: languageDirectory))
    let keys = [
        "What the model receives",
        "The model receives your search query and the current date. Crossbelt applies the returned filters to your files.",
    ]

    for key in keys {
        let value = bundle.localizedString(forKey: key, value: "Missing privacy explanation", table: nil)
        #expect(!value.isEmpty && value != "Missing privacy explanation")
        #expect((value == key) == (language == "en"))
    }
}
