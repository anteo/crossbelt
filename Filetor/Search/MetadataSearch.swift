import Foundation

nonisolated struct MetadataSearchCondition: Codable, Hashable, Identifiable, Sendable {
    enum Part: String, Codable, Hashable, Sendable { case value, width, height }

    struct FieldID: Hashable {
        let sourceID: UUID
        let fieldID: UUID
    }

    enum Comparison: String, Codable, Hashable, CaseIterable, Sendable {
        case contains, equal, atLeast, atMost, recentDays

        var title: String {
            switch self {
            case .contains: L10n.text("Contains")
            case .equal: L10n.text("Equals")
            case .atLeast: L10n.text("At least")
            case .atMost: L10n.text("At most")
            case .recentDays: L10n.text("Modified")
            }
        }
    }

    var id = UUID()
    let sourceID: UUID
    let fieldID: UUID
    let part: Part
    let label: String
    var comparison: Comparison
    var text = ""

    var fieldKey: FieldID { .init(sourceID: sourceID, fieldID: fieldID) }
    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func chip(symbolic: Bool) -> String {
        let operation: String
        switch comparison {
        case .contains: operation = "~"
        case .equal: operation = "="
        case .atLeast: operation = ">="
        case .atMost: operation = "<="
        case .recentDays: return "\(label) · \(L10n.format("Last %@ days", text))"
        }
        return "\(label) \(symbolic ? operation : comparison.title.lowercased()) \(text)"
    }
}

nonisolated struct MetadataConditionGroup: Identifiable {
    struct Bounds {
        var lower = ""
        var upper = ""
    }

    let id: MetadataSearchCondition.FieldID
    let conditions: [MetadataSearchCondition]

    func bounds(for part: MetadataSearchCondition.Part) -> Bounds {
        let clauses = conditions.filter { $0.part == part && !$0.isEmpty }
        let exact = clauses.first { $0.comparison == .equal }?.text ?? ""
        return Bounds(lower: clauses.first { $0.comparison == .atLeast }?.text ?? exact,
                      upper: clauses.first { $0.comparison == .atMost }?.text ?? exact)
    }

    static func group(_ conditions: [MetadataSearchCondition]) -> [Self] {
        let byField = Dictionary(grouping: conditions, by: \.fieldKey)
        var seen = Set<MetadataSearchCondition.FieldID>()
        return conditions.compactMap { condition in
            let key = condition.fieldKey
            guard seen.insert(key).inserted, let clauses = byField[key] else { return nil }
            return Self(id: key, conditions: clauses)
        }
    }
}

nonisolated enum MetadataSearchDate {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func date(_ text: String) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [4, 2, 2], let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)), string(date) == text else { return nil }
        return date
    }

    static func string(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

nonisolated struct MetadataSearchField: Identifiable {
    enum Kind { case text, integer, decimal, date }

    let field: MetadataSourceDefinition.Field
    let part: MetadataSearchCondition.Part
    let kind: Kind

    var id: String { field.id.uuidString + part.rawValue }
    var label: String {
        switch part {
        case .value: field.name
        case .width: L10n.format("%@ — width (px)", field.name)
        case .height: L10n.format("%@ — height (px)", field.name)
        }
    }
    var numericUnit: String? {
        switch field.type {
        case .duration: L10n.text("Milliseconds")
        case .byteSize: L10n.text("Bytes")
        default: nil
        }
    }
    var comparisons: [MetadataSearchCondition.Comparison] {
        switch kind {
        case .text: [.contains, .equal]
        case .date: [.equal, .atLeast, .atMost, .recentDays]
        case .integer, .decimal: [.equal, .atLeast, .atMost]
        }
    }

    static func options(in source: MetadataSourceDefinition) -> [Self] {
        source.fields.flatMap { field -> [Self] in
            guard !field.isList else { return [] }
            let kind: Kind
            switch field.type {
            case .text, .enumeration: kind = .text
            case .integer, .duration, .byteSize: kind = .integer
            case .decimal: kind = .decimal
            case .date, .localDateTime, .dateTime: kind = .date
            case .dimensions: return [.init(field: field, part: .width, kind: .integer), .init(field: field, part: .height, kind: .integer)]
            case .boolean, .json: return []
            }
            return [.init(field: field, part: .value, kind: kind)]
        }
    }

    static func option(for condition: MetadataSearchCondition, in sources: [MetadataSourceDefinition]) -> Self? {
        guard let source = sources.first(where: { $0.id == condition.sourceID }) else { return nil }
        return options(in: source).first { $0.field.id == condition.fieldID && $0.part == condition.part }
    }

    func condition(in source: MetadataSourceDefinition) -> MetadataSearchCondition {
        .init(sourceID: source.id, fieldID: field.id, part: part, label: "\(source.name) · \(label)",
              comparison: kind == .text ? .contains : .equal)
    }

    func condition(in source: MetadataSourceDefinition, comparison: MetadataSearchCondition.Comparison,
                   value: String) -> MetadataSearchCondition {
        var result = condition(in: source)
        result.comparison = comparison
        result.text = value
        return result
    }

    func conditions(in source: MetadataSourceDefinition, bounds: MetadataConditionGroup.Bounds) -> [MetadataSearchCondition] {
        [condition(in: source, comparison: .atLeast, value: bounds.lower),
         condition(in: source, comparison: .atMost, value: bounds.upper)].filter { !$0.isEmpty }
    }
}

nonisolated struct MetadataSearch: Sendable {
    struct Context: Sendable {
        let sources: [MetadataSourceDefinition]
        let helpers: String
        var refresh = false
    }

    private enum Operand: Sendable {
        case string(String), integer(Int64), decimal(Double)

        init?(_ text: String, kind: MetadataSearchField.Kind) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            switch kind {
            case .text: self = .string(text)
            case .integer:
                guard let value = Int64(text) else { return nil }
                self = .integer(value)
            case .decimal:
                guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return nil }
                self = .decimal(value)
            case .date:
                guard MetadataSearchDate.date(text) != nil, let value = Int64(text.replacingOccurrences(of: "-", with: "")) else { return nil }
                self = .integer(value)
            }
        }

        func matches(_ value: FileMetadataValue, part: MetadataSearchCondition.Part, comparison: MetadataSearchCondition.Comparison) -> Bool {
            switch (self, value.value) {
            case (.string(let expected), .text), (.string(let expected), .enumeration):
                return comparison == .contains ? SavedSearch.contains(expected, in: value.display)
                    : value.display.compare(expected, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            case (.integer(let expected), .integer(let actual)), (.integer(let expected), .duration(let actual)),
                 (.integer(let expected), .byteSize(let actual)):
                return compare(actual, expected, comparison)
            case (.decimal(let expected), .decimal(let actual)): return compare(actual, expected, comparison)
            case (.integer(let expected), .dimensions(let width, let height)):
                return compare(part == .width ? width : height, expected, comparison)
            case (.integer(let expected), .date(let text)), (.integer(let expected), .localDateTime(let text)):
                return calendarDay(String(text.prefix(10))).map { compare($0, expected, comparison) } ?? false
            case (.integer(let expected), .dateTime(let text)):
                let formatter = ISO8601DateFormatter()
                if text.contains(".") { formatter.formatOptions.insert(.withFractionalSeconds) }
                guard let date = formatter.date(from: text) else { return false }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = .current
                let day = calendar.dateComponents([.year, .month, .day], from: date)
                guard let year = day.year, let month = day.month, let number = day.day else { return false }
                return compare(Int64(year * 10_000 + month * 100 + number), expected, comparison)
            default: return false
            }
        }

        private func calendarDay(_ text: String) -> Int64? {
            Int64(text.replacingOccurrences(of: "-", with: ""))
        }

        private func compare<T: Comparable>(_ actual: T, _ expected: T, _ comparison: MetadataSearchCondition.Comparison) -> Bool {
            switch comparison {
            case .equal: actual == expected
            case .atLeast, .recentDays: actual >= expected
            case .atMost: actual <= expected
            case .contains: false
            }
        }
    }

    private struct Rule: Sendable {
        let key: String
        let part: MetadataSearchCondition.Part
        let comparison: MetadataSearchCondition.Comparison
        let operand: Operand

        func matches(_ fields: FileMetadataExtractor.Fields) -> Bool {
            fields[key].map { operand.matches($0, part: part, comparison: comparison) } ?? false
        }
    }

    private let sources: [(source: MetadataSourceDefinition, rules: [Rule])]
    private let context: Context
    private let fileSystems: FileSystems

    static func valid(_ condition: MetadataSearchCondition, sources: [MetadataSourceDefinition]) -> Bool {
        rule(for: condition, sources: sources) != nil
    }

    private static func rule(for condition: MetadataSearchCondition, sources: [MetadataSourceDefinition]) -> Rule? {
        guard let option = MetadataSearchField.option(for: condition, in: sources), option.comparisons.contains(condition.comparison) else { return nil }
        var text = condition.text
        if condition.comparison == .recentDays {
            let calendar = Calendar.current
            guard let days = Int(text), (1...3650).contains(days),
                  let from = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: .now)) else { return nil }
            text = MetadataSearchDate.string(from)
        }
        guard let operand = Operand(text, kind: option.kind) else { return nil }
        return Rule(key: option.field.key, part: condition.part, comparison: condition.comparison, operand: operand)
    }

    init?(conditions: [MetadataSearchCondition], context: Context, fileSystems: FileSystems) {
        var rulesBySource: [UUID: [Rule]] = [:]
        for condition in conditions {
            guard let rule = Self.rule(for: condition, sources: context.sources) else { return nil }
            rulesBySource[condition.sourceID, default: []].append(rule)
        }
        sources = context.sources.compactMap { source in rulesBySource[source.id].map { (source, $0) } }
        self.context = context
        self.fileSystems = fileSystems
    }

    func scan(_ files: [FileItem], emit: (FileItem) -> Bool) async {
        guard let final = sources.last, !files.isEmpty else { return }
        if context.refresh { await fileSystems.invalidateFileMetadata(at: Set(files.map(\.url))) }
        var candidates = files
        for group in sources.dropLast() {
            let updates = await fileSystems.fileMetadataUpdates(for: candidates, using: group.source, helpers: context.helpers,
                                                               priority: .background, cancelUnsharedReads: true)
            var matches = Set<URL>()
            for await update in updates where group.rules.allSatisfy({ $0.matches(update.fields) }) { matches.insert(update.url) }
            candidates.removeAll { !matches.contains($0.url) }
            guard !candidates.isEmpty, !Task.isCancelled else { return }
        }
        let items = Dictionary(candidates.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let updates = await fileSystems.fileMetadataUpdates(for: candidates, using: final.source, helpers: context.helpers,
                                                           priority: .background, cancelUnsharedReads: true)
        for await update in updates {
            guard !Task.isCancelled else { return }
            if let item = items[update.url], final.rules.allSatisfy({ $0.matches(update.fields) }), !emit(item) { return }
        }
    }
}
