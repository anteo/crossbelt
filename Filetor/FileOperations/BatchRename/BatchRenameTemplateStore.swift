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

    static let shared = BatchRenameTemplateStore()
    private static let draftKey = "batchRename.lastDraft"
    private static let templatesKey = "batchRename.templates"

    private let defaults: UserDefaults
    private(set) var draft: Draft {
        didSet { defaults.set(try? JSONEncoder().encode(draft), forKey: Self.draftKey) }
    }
    private(set) var templates: [Template] {
        didSet { defaults.set(try? JSONEncoder().encode(templates), forKey: Self.templatesKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        draft = defaults.data(forKey: Self.draftKey).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) } ?? Draft()
        templates = defaults.data(forKey: Self.templatesKey).flatMap { try? JSONDecoder().decode([Template].self, from: $0) } ?? []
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
