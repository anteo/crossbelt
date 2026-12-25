import Foundation

nonisolated struct BatchRenameRule: Codable, Identifiable, Equatable, Sendable {
    enum Operation: String, CaseIterable, Codable, Sendable {
        case replace = "Replace Text", replaceRegex = "Replace with Regex"
        case add = "Add Text", changeCase = "Change Case"
        case number = "Numbering", date = "Add Date", metadata = "Add Metadata"
    }

    enum Target: String, CaseIterable, Codable, Sendable {
        case name = "Name"
        case fileExtension = "Extension"
        case extensionWithDot = "Extension with Dot"
        case entireName = "Name and Extension"
    }

    enum Position: String, CaseIterable, Codable, Sendable {
        case beginning = "Beginning", end = "End"
    }

    enum LetterCase: String, CaseIterable, Codable, Sendable {
        case lower = "Lowercase", upper = "Uppercase", capitalized = "Title Case"
    }

    enum DateSource: String, CaseIterable, Codable, Sendable {
        case created = "Created", modified = "Modified"
    }

    enum DateFormat: String, CaseIterable, Codable, Sendable {
        case yearMonthDay = "yyyy-MM-dd"
        case compact = "yyyyMMdd"
        case dayMonthYear = "dd.MM.yyyy"
        case monthDay = "MM-dd"
        case dateAndTime = "yyyy-MM-dd_HH-mm-ss"
        case time = "HH-mm-ss"
        case custom = "Custom…"
    }

    struct InvalidPattern: LocalizedError, Equatable, Sendable {
        let ruleID: UUID
        let message: String
        var errorDescription: String? { message }
    }

    struct MetadataField: Codable, Hashable, Sendable {
        let sourceID: UUID
        let fieldID: UUID
    }

    var id = UUID()
    var operation: Operation = .replace
    var target: Target = .name
    var position: Position = .end
    var letterCase: LetterCase = .lower
    var dateSource: DateSource = .modified
    var dateFormat: DateFormat = .yearMonthDay
    var customDateFormat = "yyyy-MM-dd"
    var datePrefix = ""
    var dateSuffix = ""
    var find = ""
    var text = ""
    var caseSensitive = true
    var start = "1"
    var step = "1"
    var digits = "1"
    var metadataField: MetadataField?

    func isTextEdit(of previous: Self) -> Bool {
        var comparison = self
        comparison.find = previous.find
        comparison.text = previous.text
        comparison.start = previous.start
        comparison.step = previous.step
        comparison.digits = previous.digits
        comparison.customDateFormat = previous.customDateFormat
        comparison.datePrefix = previous.datePrefix
        comparison.dateSuffix = previous.dateSuffix
        return comparison == previous
    }

    var numberSettings: (start: Int64, step: Int64, digits: Int)? {
        guard let start = Int64(start), let step = Int64(step), step != 0,
              let digits = Int(digits), (1...12).contains(digits) else { return nil }
        return (start, step, digits)
    }

    func compileRegex() throws -> NSRegularExpression? {
        guard operation == .replaceRegex, !find.isEmpty else { return nil }
        do {
            return try NSRegularExpression(pattern: find, options: caseSensitive ? [] : .caseInsensitive)
        } catch {
            throw InvalidPattern(ruleID: id, message: L10n.text("Invalid regular expression."))
        }
    }

    func makeDateFormatter() throws -> DateFormatter? {
        guard operation == .date else { return nil }
        let pattern = dateFormat == .custom ? customDateFormat : dateFormat.rawValue
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        let whitespace = CharacterSet.whitespacesAndNewlines
        guard !pattern.trimmingCharacters(in: whitespace).isEmpty,
              !formatter.string(from: Date(timeIntervalSinceReferenceDate: 0)).trimmingCharacters(in: whitespace).isEmpty else {
            throw InvalidPattern(ruleID: id, message: L10n.text("The date format must produce text."))
        }
        return formatter
    }

    func apply(to name: String, at index: Int, item: FileItem, metadataToken: String?, dateFormatter: DateFormatter?,
               regex: NSRegularExpression?) -> String? {
        let isFolder = item.expandable
        let ext = isFolder ? "" : (name as NSString).pathExtension
        let dottedExtension = ext.isEmpty ? "" : "." + ext
        let stem = String(name.dropLast(dottedExtension.count))
        let separatesInsertion = target == .name || target == .entireName
        let value: String
        switch target {
        case .name: value = stem
        case .fileExtension, .extensionWithDot:
            guard !isFolder else { return name }
            value = target == .fileExtension ? ext : dottedExtension
        case .entireName: value = name
        }

        let result: String
        switch operation {
        case .replace:
            guard !find.isEmpty else { return name }
            result = value.replacingOccurrences(of: find, with: text, options: caseSensitive ? [] : .caseInsensitive)
        case .replaceRegex:
            guard let regex else { return name }
            result = regex.stringByReplacingMatches(
                in: value, range: NSRange(value.startIndex..<value.endIndex, in: value), withTemplate: text
            )
        case .add:
            result = inserting(text, into: value)
        case .changeCase:
            switch letterCase {
            case .lower: result = value.lowercased()
            case .upper: result = value.uppercased()
            case .capitalized: result = value.capitalized
            }
        case .number:
            guard let settings = numberSettings else { return nil }
            let (offset, offsetOverflow) = settings.step.multipliedReportingOverflow(by: Int64(index))
            let (number, numberOverflow) = settings.start.addingReportingOverflow(offset)
            guard !offsetOverflow, !numberOverflow else { return nil }
            let token = String(format: "%0*lld", Int32(settings.digits), number)
            result = inserting(token, into: text.isEmpty ? value : text, separated: separatesInsertion)
        case .date:
            let date = dateSource == .created ? item.created : item.modified
            guard date != .distantPast, let dateFormatter else { return nil }
            let formattedDate = dateFormatter.string(from: date)
            guard !formattedDate.isEmpty else { return nil }
            result = inserting(datePrefix + formattedDate + dateSuffix, into: value)
        case .metadata:
            guard let token = metadataToken else { return name }
            result = inserting(datePrefix + token + dateSuffix, into: value)
        }

        switch target {
        case .name: return result + dottedExtension
        case .fileExtension: return result.isEmpty ? stem : stem + "." + result
        case .extensionWithDot: return stem + result
        case .entireName: return result
        }
    }

    private func inserting(_ text: String, into value: String, separated: Bool = false) -> String {
        let separator = separated && !value.isEmpty ? " " : ""
        return position == .beginning ? text + separator + value : value + separator + text
    }

    static func filenameToken(_ metadata: FileMetadataValue) -> String? {
        let text: String
        switch metadata.value {
        case .null: return nil
        case .localDateTime(let date), .dateTime(let date):
            text = date.replacingOccurrences(of: "T", with: "_").replacingOccurrences(of: ":", with: "-")
        case .duration(let milliseconds):
            let seconds = milliseconds / 1_000
            text = "\(seconds / 60)-" + String(format: "%02lld", seconds % 60)
        case .dimensions(let width, let height):
            text = "\(width)×\(height)"
        default: text = metadata.filename
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}

nonisolated struct BatchRenamePreview: Sendable {
    struct Row: Identifiable, Sendable {
        let url: URL
        let name: String
        var problem: String?
        var id: URL { url }
        var original: String { url.lastPathComponent }
        var changed: Bool { original != name }
    }

    struct Result: Sendable {
        let rows: [Row]
        let changedOrConflictingRows: [Row]
        let changedCount: Int
        let conflictCount: Int
        let columnWidths: [BatchRenamePreviewColumn: CGFloat]
    }

    struct Request: Equatable, Sendable {
        static let typingDelay: Duration = .milliseconds(200)
        let rules: [BatchRenameRule]
        var waitsForTyping = false
        var metadataSources: [MetadataSourceDefinition] = []
        var scriptHelpers = ""

        @concurrent
        func evaluate(in preview: BatchRenamePreview) async throws -> Result {
            if waitsForTyping { try await Task.sleep(for: Self.typingDelay) }
            let rows = try await preview.rows(for: rules, sources: metadataSources, helpers: scriptHelpers)
            var changedOrConflictingRows: [Row] = []
            var changedCount = 0
            var conflictCount = 0
            let heading = BatchRenamePreviewColumn.Measurement()
            let proposed = BatchRenamePreviewColumn.Measurement(emphasized: true)
            let padding = BatchRenamePreviewColumn.cellInset * 2 + 4
            var widths = Dictionary(uniqueKeysWithValues: BatchRenamePreviewColumn.nameColumns.map {
                ($0, heading.width(of: $0.title) + padding)
            })
            for (row, entry) in zip(rows, preview.entries) {
                try Task.checkCancellation()
                let changed = row.changed
                let hasConflict = row.problem != nil
                if changed { changedCount += 1 }
                if hasConflict { conflictCount += 1 }
                if changed || hasConflict { changedOrConflictingRows.append(row) }
                widths[.original, default: 0] = max(widths[.original, default: 0], entry.nameWidth + padding)
                let newWidth = changed ? proposed.width(of: row.name) : entry.nameWidth
                widths[.proposed, default: 0] = max(widths[.proposed, default: 0], newWidth + padding)
            }
            return Result(rows: rows, changedOrConflictingRows: changedOrConflictingRows,
                          changedCount: changedCount, conflictCount: conflictCount, columnWidths: widths)
        }
    }

    private struct Entry: Sendable {
        let item: FileItem
        let directory: URL
        let nameWidth: CGFloat
        var url: URL { item.url }
    }

    private struct Directory: Sendable {
        let caseSensitive: Bool
        let canStage: Bool
        let names: Set<String>?

        func key(_ name: String) -> String {
            caseSensitive ? name : name.folding(options: [.caseInsensitive], locale: nil)
        }
    }

    private let entries: [Entry]
    private let directories: [URL: Directory]
    private let fileSystems: FileSystems

    @concurrent
    static func load(urls: [URL], nativeURLs: [URL], using fileSystems: FileSystems = .shared) async throws -> Self {
        var directories: [URL: Directory] = [:]
        var entries: [Entry] = []
        let measurement = BatchRenamePreviewColumn.Measurement()
        for (url, native) in zip(urls, nativeURLs) {
            try Task.checkCancellation()
            let parent = native.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            if directories[parent] == nil {
                let caseSensitive = (try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                    .volumeSupportsCaseSensitiveNames ?? true
                let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path)
                directories[parent] = Directory(
                    caseSensitive: caseSensitive,
                    canStage: LocalFileWorkspace.shared.supportsWorkspace(at: parent),
                    names: names.map { Set(caseSensitive ? $0 : $0.map { $0.folding(options: [.caseInsensitive], locale: nil) }) }
                )
            }
            let values = try? native.resourceValues(forKeys: [
                .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey,
                .fileSizeKey, .creationDateKey, .contentModificationDateKey,
            ])
            let item = FileItem(reference: FileReference(url), isDirectory: values?.isDirectory == true,
                                isPackage: values?.isPackage == true, isLink: values?.isSymbolicLink == true || values?.isAliasFile == true,
                                size: Int64(values?.fileSize ?? 0), modified: values?.contentModificationDate ?? .distantPast,
                                created: values?.creationDate ?? .distantPast)
            entries.append(Entry(item: item, directory: parent, nameWidth: measurement.width(of: item.name)))
        }
        return Self(entries: entries, directories: directories, fileSystems: fileSystems)
    }

    @concurrent
    func rows(for rules: [BatchRenameRule], sources: [MetadataSourceDefinition] = [], helpers: String = "") async throws -> [Row] {
        try Task.checkCancellation()
        let sourcesByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        let preparedRules = try rules.map {
            try Task.checkCancellation()
            var metadataField: (sourceID: UUID, key: String)?
            if $0.operation == .metadata {
                guard let selection = $0.metadataField else {
                    throw BatchRenameRule.InvalidPattern(ruleID: $0.id, message: L10n.text("Choose a metadata field."))
                }
                guard let field = sourcesByID[selection.sourceID]?.fields.first(where: { $0.id == selection.fieldID }) else {
                    throw BatchRenameRule.InvalidPattern(ruleID: $0.id, message: L10n.text("Unavailable field"))
                }
                metadataField = (selection.sourceID, field.key)
            }
            return (rule: $0, regex: try $0.compileRegex(), dateFormatter: try $0.makeDateFormatter(), metadataField: metadataField)
        }
        let sourceIDs = Set(preparedRules.compactMap { $0.metadataField?.sourceID })
        var metadataBySource: [UUID: FileMetadataExtractor.Results] = [:]
        if !sourceIDs.isEmpty {
            let items = entries.map(\.item)
            for source in sources where sourceIDs.contains(source.id) {
                try Task.checkCancellation()
                metadataBySource[source.id] = await fileSystems.fileMetadata(for: items, using: source, helpers: helpers)
            }
        }
        var changingSources: [URL: Set<String>] = [:]
        var destinations: [URL: [String: Int]] = [:]
        var rows: [Row] = []
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let original = entry.url.lastPathComponent
            var name = original
            var problem: String?
            for (rule, regex, dateFormatter, metadataField) in preparedRules {
                let token = metadataField.flatMap {
                    metadataBySource[$0.sourceID]?[entry.url]?[$0.key]
                }.flatMap(BatchRenameRule.filenameToken)
                guard let next = rule.apply(to: name, at: index, item: entry.item, metadataToken: token, dateFormatter: dateFormatter,
                                            regex: regex) else {
                    problem = rule.operation == .date ? L10n.text("The selected date is unavailable.")
                        : L10n.text("Enter a valid start, nonzero step and 1–12 digits.")
                    break
                }
                name = next
            }
            problem = problem ?? BatchRenamePlan.invalidName(name)
            rows.append(Row(url: entry.url, name: name, problem: problem))
            guard problem == nil, let directory = directories[entry.directory] else { continue }
            destinations[entry.directory, default: [:]][directory.key(name), default: 0] += 1
            if name != original { changingSources[entry.directory, default: []].insert(directory.key(original)) }
        }

        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            guard rows[index].problem == nil, let directory = directories[entry.directory] else { continue }
            let name = rows[index].name
            let key = directory.key(name)
            if (destinations[entry.directory]?[key] ?? 0) > 1 {
                rows[index].problem = L10n.format("Two items in the same folder would get the name \"%@\".", name)
            } else if rows[index].changed {
                guard let names = directory.names else {
                    rows[index].problem = L10n.text("Couldn’t check names in this folder.")
                    continue
                }
                if names.contains(key) {
                    if changingSources[entry.directory]?.contains(key) != true {
                        rows[index].problem = L10n.format("%@ already exists.", name)
                    } else if !directory.canStage {
                        rows[index].problem = L10n.text("This rename needs temporary names on the destination volume. Rename the items separately.")
                    }
                }
            }
        }
        return rows
    }
}
