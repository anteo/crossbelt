import Foundation
import Observation

@Observable
final class BatchRenameTemplateStore {
    struct Draft: Codable, Equatable {
        var rules: [BatchRenameRule] = [BatchRenameRule()]
        var templateID: UUID?
    }

    struct Template: Codable, Identifiable {
        var id = UUID()
        var name: String
        var rules: [BatchRenameRule]
    }

    private struct Stored<Value: Codable>: Codable {
        let value: Value
    }

    private struct LegacyChain: Decodable {
        struct Rule: Decodable {
            let contentField: String?
        }

        let rules: [Rule]

        func migrate(_ currentRules: inout [BatchRenameRule], fields: [FileMetadataField: BatchRenameRule.MetadataField]) {
            for (index, legacy) in zip(currentRules.indices, rules) where currentRules[index].operation == .metadata {
                let oldName = legacy.contentField ?? FileMetadataField.captureDate.rawValue
                currentRules[index].metadataField = FileMetadataField(rawValue: oldName).flatMap { fields[$0] }
            }
        }
    }

    static let shared = BatchRenameTemplateStore(metadataSources: .shared)
    private static let draftKey = "batchRename.lastDraft"
    private static let templatesKey = "batchRename.templates"

    private let defaults: UserDefaults
    private(set) var draft: Draft {
        didSet { Self.save(draft, at: Self.draftKey, in: defaults) }
    }
    private(set) var templates: [Template] {
        didSet { Self.save(templates, at: Self.templatesKey, in: defaults) }
    }

    init(defaults: UserDefaults = .standard, metadataSources: MetadataSourceStore? = nil) {
        self.defaults = defaults
        func fieldsForMigration() -> [FileMetadataField: BatchRenameRule.MetadataField] {
            Self.migrationFields(in: (metadataSources ?? MetadataSourceStore(defaults: defaults)).sources)
        }
        draft = Self.restore(Draft.self, at: Self.draftKey, in: defaults) { draft, data in
            let legacy = try JSONDecoder().decode(LegacyChain.self, from: data)
            legacy.migrate(&draft.rules, fields: fieldsForMigration())
        } ?? Draft()
        templates = Self.restore([Template].self, at: Self.templatesKey, in: defaults) { templates, data in
            let chains = try JSONDecoder().decode([LegacyChain].self, from: data)
            let fields = fieldsForMigration()
            for (index, legacy) in zip(templates.indices, chains) {
                legacy.migrate(&templates[index].rules, fields: fields)
            }
        } ?? []
    }

    private static func migrationFields(in sources: [MetadataSourceDefinition]) -> [FileMetadataField: BatchRenameRule.MetadataField] {
        let fields = sources.flatMap { source in
            source.fields.compactMap { field in
                field.migratedColumn.map { old in
                    (old, BatchRenameRule.MetadataField(sourceID: source.id, fieldID: field.id))
                }
            }
        }
        return Dictionary(fields, uniquingKeysWith: { first, _ in first })
    }

    private static func restore<Value: Codable>(_ type: Value.Type, at key: String, in defaults: UserDefaults,
                                                migrate: (inout Value, Data) throws -> Void) -> Value? {
        guard let data = defaults.data(forKey: key) else { return nil }
        let decoder = JSONDecoder()
        if let stored = try? decoder.decode(Stored<Value>.self, from: data) { return stored.value }
        guard var legacy = try? decoder.decode(type, from: data) else { return nil }
        do {
            try migrate(&legacy, data)
            save(legacy, at: key, in: defaults)
        } catch { return nil }
        return legacy
    }

    private static func save<Value: Codable>(_ value: Value, at key: String, in defaults: UserDefaults) {
        if let encoded = try? JSONEncoder().encode(Stored(value: value)) { defaults.set(encoded, forKey: key) }
    }

    func remember(_ newDraft: Draft) {
        if draft != newDraft { draft = newDraft }
    }

    func containsName(_ name: String) -> Bool {
        templates.contains { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    func addTemplate(named name: String, rules: [BatchRenameRule]) -> Template? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !rules.isEmpty, !containsName(name) else { return nil }
        let template = Template(name: name, rules: rules)
        templates.append(template)
        return template
    }

    func updateTemplate(_ id: UUID, rules: [BatchRenameRule]) {
        guard !rules.isEmpty, let index = templates.firstIndex(where: { $0.id == id }) else { return }
        templates[index].rules = rules
    }

    func deleteTemplate(_ id: UUID) {
        templates.removeAll { $0.id == id }
        if draft.templateID == id { draft.templateID = nil }
    }
}
