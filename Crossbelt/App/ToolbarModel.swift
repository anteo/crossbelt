import SwiftUI
import Observation

struct ToolbarEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: String
}

enum ToolCatalog {
    /// Items drawn by dedicated views instead of a plain button.
    static let special: [String: (title: String, symbol: String)] = [
        "backfwd": (L10n.text("Back/Forward"), "chevron.left.chevron.right"),
        "title": (L10n.text("Title"), "textformat"),
        "view": (L10n.text("View"), "list.bullet"),
        "space": (L10n.text("Space"), "rectangle.dashed"),
    ]

    static func command(_ kind: String) -> AppCommand? {
        CommandCatalog.all.first { $0.toolbar?.kind == kind }
            ?? CommandCatalog.externalTools.first { $0.id == kind }
    }

    static func title(_ kind: String) -> String {
        if let title = special[kind]?.title { return title }
        if let command = command(kind) { return command.toolbar?.title ?? command.title }
        return kind
    }
    static func symbol(_ kind: String) -> String {
        special[kind]?.symbol ?? command(kind)?.toolbar?.symbol ?? "questionmark"
    }

    /// Order of the palette in the Customize sheet.
    static var palette: [String] {
        ["backfwd", "title", "view"] + CommandCatalog.all.compactMap { command in
            guard let item = command.toolbar, !CommandCatalog.viewModes.contains(where: { $0.id == command.id }) else { return nil }
            return item.kind
        } + CommandCatalog.externalTools.map(\.id) + ["space"]
    }

    static let defaultKinds: [String] = [
        "backfwd", "title", "transfers", "view", "dual", "swap", "clonePane", "reload", "newFolder", "terminal",
        "copyPath", "connect", "customize",
    ]
}

@Observable
final class ToolbarModel {
    var entries: [ToolbarEntry]
    var showLabels: Bool

    private static let key = "toolbar.entries.v1"
    private static let labelsKey = "toolbar.showLabels.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([ToolbarEntry].self, from: data) {
            entries = decoded.filter { ToolCatalog.palette.contains($0.kind) }
        } else {
            entries = ToolCatalog.defaultKinds.map { ToolbarEntry(kind: $0) }
        }
        showLabels = UserDefaults.standard.bool(forKey: Self.labelsKey)
    }

    func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
        UserDefaults.standard.set(showLabels, forKey: Self.labelsKey)
    }

    func restoreDefaults() {
        entries = ToolCatalog.defaultKinds.map { ToolbarEntry(kind: $0) }
        showLabels = false
        save()
    }

    func contains(_ kind: String) -> Bool { entries.contains { $0.kind == kind } }

    func toggle(_ kind: String) {
        if kind == "space" {
            entries.append(ToolbarEntry(kind: kind))
        } else if let i = entries.firstIndex(where: { $0.kind == kind }) {
            entries.remove(at: i)
        } else {
            entries.append(ToolbarEntry(kind: kind))
        }
        save()
    }

    func drop(_ payload: String, onto target: UUID?) {
        // A moved item takes the slot that the destination occupied before the move.
        let destination = target.flatMap { id in entries.firstIndex { $0.id == id } }
        var entry: ToolbarEntry
        if payload.hasPrefix("new:") {
            let kind = String(payload.dropFirst(4))
            guard ToolCatalog.palette.contains(kind), kind == "space" || !contains(kind) else { return }
            entry = ToolbarEntry(kind: kind)
        } else if payload.hasPrefix("move:"),
                  let id = UUID(uuidString: String(payload.dropFirst(5))),
                  let idx = entries.firstIndex(where: { $0.id == id }) {
            if id == target { return }
            entry = entries.remove(at: idx)
        } else {
            return
        }
        entries.insert(entry, at: destination ?? entries.endIndex)
        save()
    }

    func removeDropped(_ payload: String) {
        guard payload.hasPrefix("move:"), let id = UUID(uuidString: String(payload.dropFirst(5))) else { return }
        entries.removeAll { $0.id == id }
        save()
    }
}
