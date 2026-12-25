import Foundation
import Security

/// Which AI Crossbelt talks to. Stored in the "aiProvider" setting.
enum AIProvider: Int {
    case off = 0, other = 1, local = 2
}

/// Settings and connection checks for the AI features. The API key lives in the Keychain, never in preferences.
enum AIStore {
    static let defaultLocalAddress = "http://localhost:11434"

    private static let service = "Crossbelt AI"
    private static let account = "other-api-key"

    private static func keychainQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func apiKey() -> String {
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func setAPIKey(_ key: String) {
        SecItemDelete(keychainQuery() as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var query = keychainQuery()
        query[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(query as CFDictionary, nil)
    }

    /// Address of the chat endpoint of an OpenAI-compatible service, from the base address the user typed.
    static func chatURL(base: String) -> URL? {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        return URL(string: text + "/chat/completions")
    }

    /// Sends one tiny request to check the address, key and model name. Returns a short message for the settings page.
    static func testOther(base: String, model: String) async -> String {
        let key = apiKey()
        guard let url = chatURL(base: base) else { return L10n.text("Enter the base address first.") }
        guard !model.trimmingCharacters(in: .whitespaces).isEmpty else { return L10n.text("Enter a model name first.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model,
            "messages": [["role": "user", "content": "ping"]],
        ] as [String: Any])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { return L10n.text("Connected.") }
            if code == 401 || code == 403 { return L10n.text("The key was not accepted.") }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = json["error"] as? [String: Any], let message = error["message"] as? String {
                return message
            }
            return L10n.format("Request failed (%@).", "\(code)")
        } catch {
            return L10n.text("Could not reach the service.")
        }
    }

    /// Models installed in a local Ollama-style server.
    static func localModels(address: String) async -> (models: [String], message: String) {
        let base = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: base.hasSuffix("/") ? base + "api/tags" : base + "/api/tags") else {
            return ([], L10n.text("Bad address."))
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = json["models"] as? [[String: Any]] else { return ([], L10n.text("Unexpected answer.")) }
            let names = list.compactMap { $0["name"] as? String }
            return (names, names.isEmpty ? L10n.text("No models installed.") : L10n.format("Found %@.", "\(names.count)"))
        } catch {
            return ([], L10n.text("Nothing is running at this address."))
        }
    }
}

// MARK: - Asking in words

/// The model's reply, before resolving broad kinds into Crossbelt's search categories.
nonisolated private struct AIQuery {
    var name: String?
    var kinds: [String] = []
    var extensions: [String] = []
    var tags: [String] = []
    var after: Date?
    var before: Date?
    var minBytes: Int64?
    var maxBytes: Int64?

    var filters: SavedSearch {
        let images = SearchGroup.imageExtensions.isSubset(of: Set(extensions))
        let specific = images ? extensions.filter { !SearchGroup.imageExtensions.contains($0) } : extensions
        let groups = SearchGroup.all.map(\.key).filter { kinds.contains($0) || ($0 == "images" && images) }
        return SavedSearch(nameContains: name ?? "", groups: groups,
                           extensions: specific.joined(separator: ", "), tags: tags.isEmpty ? nil : tags,
                           modifiedAfter: after, modifiedBefore: before, minBytes: minBytes, maxBytes: maxBytes)
    }
}

extension AIStore {
    private static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "name": ["type": ["string", "null"]],
            "kinds": ["type": "array", "items": ["type": "string", "enum": SearchGroup.all.map(\.key)]],
            "extensions": ["type": "array", "items": ["type": "string"]],
            "tags": ["type": "array", "items": ["type": "string"]],
            "modified_after": ["type": ["string", "null"]],
            "modified_before": ["type": ["string", "null"]],
            "min_size_mb": ["type": ["number", "null"]],
            "max_size_mb": ["type": ["number", "null"]],
        ],
        "required": ["name", "kinds", "extensions", "tags", "modified_after", "modified_before", "min_size_mb", "max_size_mb"],
    ]

    private static func instructions(today: String) -> String {
        """
        You turn a request to find files into a JSON filter. The request can be in any language. Today is \(today).
        Reply with JSON only, with exactly these keys:
        {"name": string or null, "kinds": [strings], "extensions": [strings], "tags": [strings], "modified_after": "YYYY-MM-DD" or null, "modified_before": "YYYY-MM-DD" or null, "min_size_mb": number or null, "max_size_mb": number or null}
        Rules:
        - name: only the distinctive words that should appear in the file name (a company, a person, a project), separated by spaces. Leave out generic words such as file, document, invoice and their translations. null if there are none.
        - kinds: use the general categories images, design, pdf, documents, video, folders. Photos are images. For an explicit format such as PNG, use extensions instead. Otherwise [].
        - extensions: lowercase, without a dot. Use [] unless the request names a specific format or a kind with no general category.
        - tags: Finder tag names explicitly mentioned in the request. Multiple tags match any of those names. Otherwise [].
        - Design files: vector files are svg, ai, eps, vectorcraft. Illustrator files are ai. Photoshop files are psd, psb. VectorCraft files are vectorcraft. FigCraft files are figcraft. Figma files are fig. Sketch files are sketch. InDesign files are indd, idml.
        - modified_after is the first day of the period, modified_before is the last day, both inclusive. "last year" or "lani" means the previous calendar year, "last March" or "lanskega marca" means March of the previous calendar year, "this month" means the current month, "last week" means the previous week, "yesterday" or "včeraj" means the previous day (both dates the same day). A request can combine several kinds and specific extensions.
        - Sizes in megabytes. "večji od", "larger than", "bigger than", "over", "nad" set min_size_mb. "manjši od", "smaller than", "under", "pod" set max_size_mb.
        - Set a field only when the request says it. Never invent dates or sizes. Without a time expression both dates are null.
        Examples:
        "pdf večji od 5 MB" -> {"name": null, "kinds": ["pdf"], "extensions": [], "tags": [], "modified_after": null, "modified_before": null, "min_size_mb": 5, "max_size_mb": null}
        "slike manjše od 2 MB" -> {"name": null, "kinds": ["images"], "extensions": [], "tags": [], "modified_after": null, "modified_before": null, "min_size_mb": null, "max_size_mb": 2}
        "račun za Elektro iz lanskega marca" (today 2026-11-21) -> {"name": "Elektro", "kinds": [], "extensions": [], "tags": [], "modified_after": "2025-03-01", "modified_before": "2025-03-31", "min_size_mb": null, "max_size_mb": null}
        "VectorCraft and Illustrator files from last week" (today 2026-11-21) -> {"name": null, "kinds": [], "extensions": ["vectorcraft","ai"], "tags": [], "modified_after": "2026-11-09", "modified_before": "2026-11-15", "min_size_mb": null, "max_size_mb": null}
        "Vector files from yesterday" (today 2026-11-21) -> {"name": null, "kinds": [], "extensions": ["svg","ai","eps","vectorcraft"], "tags": [], "modified_after": "2026-11-20", "modified_before": "2026-11-20", "min_size_mb": null, "max_size_mb": null}
        "Photos from last week" (today 2026-11-21) -> {"name": null, "kinds": ["images"], "extensions": [], "tags": [], "modified_after": "2026-11-09", "modified_before": "2026-11-15", "min_size_mb": null, "max_size_mb": null}
        "PDFs from last week" (today 2026-11-21) -> {"name": null, "kinds": ["pdf"], "extensions": [], "tags": [], "modified_after": "2026-11-09", "modified_before": "2026-11-15", "min_size_mb": null, "max_size_mb": null}
        "PSD files from yesterday" (today 2026-11-21) -> {"name": null, "kinds": [], "extensions": ["psd"], "tags": [], "modified_after": "2026-11-20", "modified_before": "2026-11-20", "min_size_mb": null, "max_size_mb": null}
        "PSD files with the name fitness" -> {"name": "fitness", "kinds": [], "extensions": ["psd"], "tags": [], "modified_after": null, "modified_before": null, "min_size_mb": null, "max_size_mb": null}
        "zip files from this month" (today 2026-11-21) -> {"name": null, "kinds": [], "extensions": ["zip"], "tags": [], "modified_after": "2026-11-01", "modified_before": "2026-11-30", "min_size_mb": null, "max_size_mb": null}
        """
    }

    private static func parse(_ text: String) -> AIQuery? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        var query = AIQuery()
        if let name = json["name"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            query.name = name.trimmingCharacters(in: .whitespaces)
        }
        query.kinds = (json["kinds"] as? [String] ?? []).map { $0.lowercased() }
        query.extensions = (json["extensions"] as? [String] ?? []).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.filter { !$0.isEmpty }
        var seenTags = Set<String>()
        query.tags = (json["tags"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenTags.insert($0.lowercased()).inserted }
        if let s = json["modified_after"] as? String, let d = day.date(from: s) { query.after = d }
        if let s = json["modified_before"] as? String, let d = day.date(from: s) {
            query.before = Calendar.current.date(byAdding: .day, value: 1, to: d)
        }
        if let mb = json["min_size_mb"] as? Double, mb >= 0 { query.minBytes = Int64(exactly: (mb * 1_000_000).rounded(.down)) }
        if let mb = json["max_size_mb"] as? Double, mb >= 0 { query.maxBytes = Int64(exactly: (mb * 1_000_000).rounded(.down)) }
        return query
    }

    /// Small models mix up "larger" and "smaller" and invent dates. Sizes are read from the words directly,
    /// and dates are dropped when the sentence has no time expression at all.
    private static func applyRules(to query: inout AIQuery, prompt: String) {
        let text = prompt.lowercased()
        let units: [String: Double] = ["kb": 1_000, "mb": 1_000_000, "gb": 1_000_000_000]
        func size(_ words: String) -> Int64? {
            let pattern = "(?:\\b(?:" + words + ")\\b)\\s*(?:od|than|of)?\\s*(\\d+(?:[.,]\\d+)?)\\s*(kb|mb|gb)"
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let number = Range(match.range(at: 1), in: text), let unit = Range(match.range(at: 2), in: text),
                  let value = Double(text[number].replacingOccurrences(of: ",", with: ".")),
                  let factor = units[String(text[unit])] else { return nil }
            return Int64(exactly: (value * factor).rounded(.down))
        }
        let larger = size("večji|večja|večje|vecji|larger|bigger|greater|over|above|nad|more than|at least|vsaj")
        let smaller = size("manjši|manjša|manjše|manjsi|smaller|under|below|pod|less than|at most")
        if larger != nil || smaller != nil {
            query.minBytes = larger
            query.maxBytes = smaller
        }
        let timeWords = ["lani", "lansk", "last", "this", "ta mesec", "ta teden", "letos", "danes", "today", "včeraj", "yesterday", "week", "teden", "month", "mesec",
                         "year", "leto", "ago", "nazaj", "older", "newer", "starejš", "novejš", "since", "before", "after", "pred ", "po ",
                         "вчера", "сегодня", "недел", "месяц", "год", "назад", "после", "до ", "прошл",
                         "jan", "feb", "mar", "apr", "maj", "jun", "jul", "avg", "aug", "sep", "okt", "oct", "nov", "dec"]
        let hasYear = text.range(of: "\\b(19|20)\\d\\d\\b", options: .regularExpression) != nil
        if !hasYear, !timeWords.contains(where: { text.contains($0) }) {
            query.after = nil
            query.before = nil
        }
    }

    /// Asks the chosen AI to turn a sentence into filters. Returns the filters, or a short message when it fails.
    static func interpret(_ prompt: String) async -> Result<SavedSearch, AIFailure> {
        let provider = AIProvider(rawValue: UserDefaults.standard.integer(forKey: "aiProvider")) ?? .off
        let today: String = {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: Date())
        }()
        let system = instructions(today: today)
        let reply: String
        switch provider {
        case .off:
            return .failure(AIFailure(message: L10n.text("AI is off. Turn it on in AI Search settings.")))
        case .other:
            let key = apiKey()
            let model = (UserDefaults.standard.string(forKey: "aiOtherModel") ?? "").trimmingCharacters(in: .whitespaces)
            guard let url = chatURL(base: UserDefaults.standard.string(forKey: "aiOtherURL") ?? ""), !model.isEmpty else {
                return .failure(AIFailure(message: L10n.text("Set the address and model in Settings, AI.")))
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: [
                "model": model,
                "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]],
            ] as [String: Any])
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { return .failure(AIFailure(message: code == 401 || code == 403 ? L10n.text("The API key was not accepted.") : L10n.format("The AI request failed (%@).", "\(code)"))) }
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = json["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any],
                      let text = message["content"] as? String else { return .failure(AIFailure(message: L10n.text("Unexpected answer from the AI."))) }
                reply = text
            } catch {
                return .failure(AIFailure(message: L10n.text("Could not reach the AI service.")))
            }
        case .local:
            let base = (UserDefaults.standard.string(forKey: "aiLocalAddress") ?? defaultLocalAddress).trimmingCharacters(in: .whitespacesAndNewlines)
            let model = UserDefaults.standard.string(forKey: "aiLocalModel") ?? ""
            guard !model.isEmpty else { return .failure(AIFailure(message: L10n.text("Choose a local model in Settings, AI."))) }
            guard let url = URL(string: base.hasSuffix("/") ? base + "api/chat" : base + "/api/chat") else { return .failure(AIFailure(message: L10n.text("Bad local address."))) }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 120
            request.httpBody = try? JSONSerialization.data(withJSONObject: [
                "model": model, "stream": false, "format": schema, "options": ["temperature": 0],
                "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]],
            ] as [String: Any])
            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let message = json["message"] as? [String: Any],
                      let text = message["content"] as? String else { return .failure(AIFailure(message: L10n.text("Unexpected answer from the local model."))) }
                reply = text
            } catch {
                return .failure(AIFailure(message: L10n.text("Nothing is running at the local address.")))
            }
        }
        guard var query = parse(reply) else {
            return .failure(AIFailure(message: L10n.text("Could not turn that into a search. Try describing the name, kind or date.")))
        }
        applyRules(to: &query, prompt: prompt)
        let filters = query.filters
        guard !filters.isEmpty else {
            return .failure(AIFailure(message: L10n.text("Could not turn that into a search. Try describing the name, kind or date.")))
        }
        return .success(filters)
    }
}

struct AIFailure: Error {
    var message: String
}
