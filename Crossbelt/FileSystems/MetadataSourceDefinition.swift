import CoreFoundation
import Foundation
import Observation
import UniformTypeIdentifiers

nonisolated enum MetadataSourceValueType: String, CaseIterable, Codable, Identifiable, Sendable {
    case text, integer, decimal, boolean, date, localDateTime, dateTime, duration, byteSize, dimensions
    case enumeration = "enum", json

    var id: String { rawValue }
    var title: String {
        switch self {
        case .text: L10n.text("Text")
        case .integer: L10n.text("Whole Number")
        case .decimal: L10n.text("Decimal Number")
        case .boolean: L10n.text("True or False")
        case .date: L10n.text("Date")
        case .localDateTime: L10n.text("Local Date and Time")
        case .dateTime: L10n.text("Date and Time with Offset")
        case .duration: L10n.text("Duration (ms)")
        case .byteSize: L10n.text("Size (bytes)")
        case .dimensions: L10n.text("Dimensions")
        case .enumeration: L10n.text("Choice")
        case .json: "JSON"
        }
    }

    var example: Any? {
        switch self {
        case .text: "Acme"
        case .integer: 42
        case .decimal: 2.8
        case .boolean: true
        case .date: "2026-03-14"
        case .localDateTime: "2026-03-14T11:40:00"
        case .dateTime: "2026-03-14T11:40:00+03:00"
        case .duration: 222_000
        case .byteSize: 1_048_576
        case .dimensions: ["width": 1920, "height": 1080]
        case .enumeration: nil
        case .json: ["key": "value"]
        }
    }

    func accepts(_ value: Any) -> Bool {
        switch self {
        case .text, .enumeration: return value is String
        case .json: return JSONSerialization.isValidJSONObject([value])
        case .integer: return Self.integer(value) != nil
        case .decimal: return Self.number(value)?.doubleValue.isFinite == true
        case .boolean:
            return (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true
        case .date, .localDateTime, .dateTime:
            guard let text = value as? String else { return false }
            let clock = #"T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]+)?"#
            let offset = #"(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])"#
            let suffix = self == .date ? "" : self == .localDateTime ? clock : clock + offset
            let pattern = #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}"# + suffix + #"\z"#
            guard text.range(of: pattern, options: .regularExpression) != nil else { return false }
            let date = String(text.prefix(10))
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.date(from: date).map { formatter.string(from: $0) == date } == true
        case .duration, .byteSize:
            return Self.integer(value).map { $0 >= 0 } == true
        case .dimensions:
            guard let size = value as? [String: Any], size.count == 2,
                  let width = size["width"], let height = size["height"] else { return false }
            return Self.integer(width).map { $0 > 0 } == true && Self.integer(height).map { $0 > 0 } == true
        }
    }

    func decoded(_ value: Any) -> MetadataValue? {
        switch self {
        case .text: return (value as? String).map(MetadataValue.text)
        case .integer: return Self.integer(value).map(MetadataValue.integer)
        case .decimal: return Self.number(value).map { .decimal($0.doubleValue) }
        case .boolean: return (value as? NSNumber).map { .boolean($0.boolValue) }
        case .date: return (value as? String).map(MetadataValue.date)
        case .localDateTime: return (value as? String).map(MetadataValue.localDateTime)
        case .dateTime: return (value as? String).map(MetadataValue.dateTime)
        case .duration: return Self.integer(value).map(MetadataValue.duration)
        case .byteSize: return Self.integer(value).map(MetadataValue.byteSize)
        case .enumeration: return (value as? String).map(MetadataValue.enumeration)
        case .json: return .foundation(value)
        case .dimensions:
            guard let size = value as? [String: Any],
                  let width = size["width"].flatMap(Self.integer),
                  let height = size["height"].flatMap(Self.integer) else { return nil }
            return .dimensions(width: width, height: height)
        }
    }

    private static func number(_ value: Any) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    private static func integer(_ value: Any) -> Int64? {
        number(value).flatMap { Int64($0.stringValue) }
    }
}

nonisolated struct MetadataSourceDefinition: Codable, Equatable, Identifiable, Sendable {
    static let nativeMetadataScript = "crossbelt_cli metadata --stdin"

    struct Field: Codable, Equatable, Identifiable, Sendable {
        struct Choice: Codable, Equatable, Identifiable, Sendable {
            var id = UUID()
            var key = ""
            var name = ""
        }

        var id = UUID()
        var key = ""
        var name = ""
        var type = MetadataSourceValueType.text
        var isList = false
        var choices: [Choice]?
        var migratedColumn: FileMetadataField?

        var enumChoices: [Choice] {
            get { choices ?? [] }
            set { choices = newValue.isEmpty ? nil : newValue }
        }

        var example: Any? {
            let value: Any? = type == .enumeration ? enumChoices.first?.key : type.example
            guard let value else { return nil }
            return isList ? [value] as Any : value
        }

        func outputProblem(_ value: Any, fileID: String) -> String? {
            if value is NSNull { return nil }
            let elements = isList ? value as? [Any] : [value]
            guard let elements, elements.allSatisfy(type.accepts) else {
                let typeName = isList ? L10n.format("List of %@", type.title) : type.title
                return L10n.format("Field “%@” for file “%@” must have type %@.", key, fileID, typeName)
            }
            if type == .enumeration {
                let keys = Set(enumChoices.map(\.key))
                if let unknown = elements.compactMap({ $0 as? String }).first(where: { !keys.contains($0) }) {
                    return L10n.format("Unknown choice key “%@” in field “%@” for file “%@”.", unknown, key, fileID)
                }
            }
            return nil
        }

        func decoded(_ value: Any) -> MetadataValue? {
            guard isList else { return type.decoded(value) }
            return (value as? [Any]).map { .list($0.compactMap(type.decoded)) }
        }

        func shellValue(_ text: String) -> Any {
            switch type {
            case .integer, .duration, .byteSize:
                if let value = Int64(text) { return value }
            case .decimal:
                if let value = Double(text) { return value }
            case .boolean:
                if ["true", "1"].contains(text.lowercased()) { return true }
                if ["false", "0"].contains(text.lowercased()) { return false }
            case .dimensions:
                let parts = text.split(whereSeparator: { $0 == "x" || $0 == "×" })
                if parts.count == 2, let width = Int64(parts[0]), let height = Int64(parts[1]) {
                    return ["width": width, "height": height]
                }
            default:
                break
            }
            return text
        }
    }

    var id = UUID()
    var revision = 1
    var name = ""
    var extensions = ""
    var mimeTypes = ""
    var fields = [Field()]
    var script = ""

    func columnID(for field: Field) -> String {
        field.migratedColumn?.columnID ?? "metadata.\(id.uuidString).\(field.id.uuidString)"
    }

    var normalized: Self {
        var source = self
        source.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        source.extensions = Self.tokens(extensions).map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }.joined(separator: ", ")
        source.mimeTypes = Self.tokens(mimeTypes).joined(separator: ", ")
        for index in source.fields.indices {
            source.fields[index].key = fields[index].key.trimmingCharacters(in: .whitespacesAndNewlines)
            source.fields[index].name = fields[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
            if fields[index].type == .enumeration {
                source.fields[index].enumChoices = fields[index].enumChoices.map {
                    var choice = $0
                    choice.key = choice.key.trimmingCharacters(in: .whitespacesAndNewlines)
                    choice.name = choice.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    return choice
                }
            } else {
                source.fields[index].choices = nil
            }
        }
        return source
    }

    var schemaProblem: String? {
        guard !fields.isEmpty else { return L10n.text("Add at least one metadata field.") }
        guard fields.allSatisfy({ !$0.key.isEmpty && !$0.name.isEmpty }) else {
            return L10n.text("Every field needs a JSON key and a display name.")
        }
        guard Set(fields.map(\.key)).count == fields.count else { return L10n.text("JSON keys must be unique within a source.") }
        for field in fields where field.type == .enumeration {
            let choices = field.enumChoices
            guard !choices.isEmpty, choices.allSatisfy({ !$0.key.isEmpty && !$0.name.isEmpty }) else {
                return L10n.format("Add choices with keys and names for field “%@”.", field.name)
            }
            guard Set(choices.map(\.key)).count == choices.count else {
                return L10n.format("Choice keys must be unique in field “%@”.", field.name)
            }
        }
        return nil
    }

    var configurationProblem: String? {
        guard !name.isEmpty else { return L10n.text("Enter a source name.") }
        guard !extensions.isEmpty || !mimeTypes.isEmpty else { return L10n.text("Enter an extension or a MIME type.") }
        if Self.tokens(extensions).contains(where: { $0.contains("/") || $0.contains("*") || $0.hasPrefix(".") }) {
            return L10n.text("Enter file extensions such as pdf or jpg.")
        }
        if Self.tokens(mimeTypes).contains(where: {
            $0.range(of: #"\A(?:[a-z0-9!#$&^_.+-]+/(?:[a-z0-9!#$&^_.+-]+|\*)|\*/\*)\z"#, options: .regularExpression) == nil
        }) {
            return L10n.text("Enter MIME types such as application/pdf or image/*.")
        }
        if let schemaProblem { return schemaProblem }
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return L10n.text("Enter an extraction script.") }
        return nil
    }

    var shellExample: String? {
        switch script.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "":
            return #"""
            # Define a Text field with the key extension.
            extract() {
                local file_path="$1"
                crossbelt_meta_set extension "${file_path:e}"
            }

            crossbelt_meta_each extract
            """#
        case Self.nativeMetadataScript:
            return #"""
            setopt pipefail
            \#(Self.nativeMetadataScript) | while IFS= read -r line; do
                # Transform the JSON result here before returning it.
                print -r -- "$line"
            done
            """#
        default:
            return nil
        }
    }

    var exampleResponse: String? {
        guard schemaProblem == nil else { return nil }
        let pairs: [(String, Any)] = fields.compactMap { field in
            field.example.map { (field.key, $0) }
        }
        let values = Dictionary(uniqueKeysWithValues: pairs)
        let response: [[String: Any]] = [
            ["id": "file-1", "fields": values],
            ["id": "file-2", "fields": [:] as [String: Any]],
        ]
        let lines = response.compactMap { record in
            (try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
        }
        return lines.count == response.count ? lines.joined(separator: "\n") + "\n" : nil
    }

    func classifyFiles(in urls: [URL]) -> (matching: [URL], skipped: [URL], failed: [(url: URL, message: String)]) {
        let extensions = Set(Self.tokens(extensions))
        let mimeTypes = Set(Self.tokens(mimeTypes))
        func matches(_ url: URL) throws -> Bool {
            guard url.isFileURL else { return false }
            let resources = try url.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey])
            guard let isRegular = resources.isRegularFile else { throw CocoaError(.fileReadUnknown) }
            guard isRegular else { return false }
            if extensions.contains(url.pathExtension.lowercased()) || mimeTypes.contains("*/*") { return true }
            guard let type = resources.contentType ?? UTType(filenameExtension: url.pathExtension) else { return false }
            if mimeTypes.contains("image/*"), type.conforms(to: .image) { return true }
            if mimeTypes.contains("audio/*"), type.conforms(to: .audio) { return true }
            return (type.tags[.mimeType] ?? []).contains { tag in
                let mime = tag.lowercased()
                let group = mime.prefix { $0 != "/" }
                return mimeTypes.contains(mime) || mimeTypes.contains("\(group)/*")
            }
        }

        var matching: [URL] = []
        var skipped: [URL] = []
        var failed: [(URL, String)] = []
        for url in urls {
            do {
                if try matches(url) { matching.append(url) }
                else { skipped.append(url) }
            } catch {
                failed.append((url, error.localizedDescription))
            }
        }
        return (matching, skipped, failed)
    }

    func responseProblems(_ json: String) -> [String] {
        if let schemaProblem { return [schemaProblem] }
        guard !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return [L10n.text("Enter at least one result line.")]
        }
        let lines = json.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
        var validator = OutputValidator(fields: fields)
        return lines.enumerated().flatMap { index, line in
            if line.isEmpty && index == lines.count - 1 { return [String]() }
            return validator.read(Data(line), number: index + 1).problems
        }
    }

    struct OutputValidator {
        struct Record {
            var id: String? = nil
            var values: [String: Any]? = nil
            var error: String? = nil
            var problems: [String] = []
        }

        private let fields: [String: Field]
        private var ids: Set<String> = []

        init(fields: [Field]) {
            self.fields = Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0) })
        }

        mutating func read(_ line: Data, number: Int, acceptsShellValues: Bool = false) -> Record {
            guard let result = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                return Record(problems: [L10n.format("Line %lld must be a JSON object.", Int64(number))])
            }
            guard let id = result["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return Record(problems: [L10n.format("Result %lld needs a file ID.", Int64(number))])
            }
            var record = Record(id: id)
            if !ids.insert(id).inserted { record.problems.append(L10n.format("Duplicate file ID “%@”.", id)) }
            if let error = result["error"] as? String, !error.isEmpty, result["fields"] == nil {
                record.error = error
                return record
            }
            let values: [String: Any]
            if acceptsShellValues, let entries = result["_crossbeltMeta"] as? [[String]],
               result["fields"] == nil, result["error"] == nil {
                values = shellValues(entries, fileID: id, problems: &record.problems)
            } else if let fields = result["fields"] as? [String: Any], result["error"] == nil {
                values = fields
            } else {
                record.problems.append(L10n.format("Result “%@” needs a fields object or an error message.", id))
                return record
            }
            for key in values.keys.sorted() {
                guard let field = fields[key] else {
                    record.problems.append(L10n.format("Unknown field “%@” for file “%@”.", key, id))
                    continue
                }
                if let value = values[key], let problem = field.outputProblem(value, fileID: id) {
                    record.problems.append(problem)
                }
            }
            if record.problems.isEmpty { record.values = values }
            return record
        }

        private func shellValues(_ entries: [[String]], fileID: String, problems: inout [String]) -> [String: Any] {
            var values: [String: Any] = [:]
            var lists: [String: [Any]] = [:]
            for entry in entries {
                guard entry.count == 3, entry[0] == "set" || entry[0] == "add" else {
                    problems.append(L10n.format("Invalid shell helper result for file “%@”.", fileID))
                    continue
                }
                let key = entry[1]
                guard let field = fields[key] else {
                    problems.append(L10n.format("Unknown field “%@” for file “%@”.", key, fileID))
                    continue
                }
                guard field.isList == (entry[0] == "add") else {
                    let message = field.isList ? "Use crossbelt_meta_add for list field “%@”." : "Use crossbelt_meta_set for field “%@”."
                    problems.append(L10n.format(message, key))
                    continue
                }
                if field.isList { lists[key, default: []].append(field.shellValue(entry[2])) }
                else { values[key] = field.shellValue(entry[2]) }
            }
            for (key, list) in lists { values[key] = list }
            return values
        }
    }

    private static func tokens(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.lowercased().split { $0 == "," || $0.isWhitespace }.map(String.init).filter { seen.insert($0).inserted }
    }
}

@Observable
final class MetadataSourceStore {
    static let shared = MetadataSourceStore()
    private static let key = "metadataSources.records"
    private let storage: VersionedDefaultsStore<MetadataSourceDefinition>
    private(set) var sources: [MetadataSourceDefinition]

    init(defaults: UserDefaults = .standard) {
        let storage = VersionedDefaultsStore<MetadataSourceDefinition>(defaults: defaults, key: Self.key, version: 3, migrations: [
            1: { data in
                let old = try JSONDecoder().decode(VersionedDefaultsDocument<MetadataSourceDefinition>.self, from: data)
                return try JSONEncoder().encode(VersionedDefaultsDocument(version: 2, records: Self.installMediaSources(old.records)))
            },
            2: { data in
                let old = try JSONDecoder().decode(VersionedDefaultsDocument<MetadataSourceDefinition>.self, from: data)
                return try JSONEncoder().encode(VersionedDefaultsDocument(version: 3, records: Self.useDeclaredFields(old.records)))
            },
        ])
        self.storage = storage
        let loaded = storage.load(importing: "metadataSources.definitions", transform: Self.installMediaSources)
        if defaults.object(forKey: Self.key) == nil {
            let installed = Self.installMediaSources(loaded)
            sources = storage.save(installed) ? installed : loaded
        } else {
            sources = loaded
        }
    }

    nonisolated private static func installMediaSources(_ existing: [MetadataSourceDefinition]) -> [MetadataSourceDefinition] {
        let installed = Set(existing.map(\.id))
        return mediaSources().filter { !installed.contains($0.id) } + existing
    }

    nonisolated private static func useDeclaredFields(_ existing: [MetadataSourceDefinition]) -> [MetadataSourceDefinition] {
        let presets = Dictionary(uniqueKeysWithValues: mediaSources().map { ($0.id, $0) })
        return existing.map { source in
            guard let preset = presets[source.id] else { return source }
            let keys = preset.fields.map(\.key).joined(separator: ",")
            guard source.script == "\(preset.script) --fields \(keys)" else { return source }
            var updated = source
            updated.script = preset.script
            updated.revision += 1
            return updated
        }
    }

    nonisolated private static func mediaSources() -> [MetadataSourceDefinition] {
        let photo = makeSource(.photo, id: UUID(uuidString: "B29CC263-E40B-4AAB-9306-1B42B6269361")!,
                               name: L10n.text("Photo Metadata"), mime: "image/*")
        let audio = makeSource(.audio, id: UUID(uuidString: "BF84101A-CD3B-4C8B-B8CB-BBF7C623C9EA")!,
                               name: L10n.text("Audio Metadata"), mime: "audio/*")
        return [photo, audio]
    }

    nonisolated private static func makeSource(_ media: BuiltInMetadataSource, id: UUID, name: String, mime: String)
        -> MetadataSourceDefinition {
        let fields = FileMetadataField.allCases.filter { media.fields.contains($0) }.map { field in
            let type: MetadataSourceValueType
            switch field {
            case .captureDate: type = .localDateTime
            case .dimensions: type = .dimensions
            case .trackNumber: type = .integer
            case .duration: type = .duration
            default: type = .text
            }
            return MetadataSourceDefinition.Field(key: field.scriptKey, name: field.title, type: type, migratedColumn: field)
        }
        return MetadataSourceDefinition(id: id, name: name, mimeTypes: mime, fields: fields,
                                        script: MetadataSourceDefinition.nativeMetadataScript)
    }

    func save(_ draft: MetadataSourceDefinition) {
        var source = draft.normalized
        guard source.configurationProblem == nil else { return }
        var updated = sources
        if let index = updated.firstIndex(where: { $0.id == source.id }) {
            source.revision = updated[index].revision
            guard source != updated[index] else { return }
            source.revision += 1
            updated[index] = source
        } else {
            updated.append(source)
        }
        persist(updated)
    }

    func delete(_ id: UUID) { persist(sources.filter { $0.id != id }) }

    private func persist(_ updated: [MetadataSourceDefinition]) {
        guard storage.save(updated) else { return }
        sources = updated
    }
}
