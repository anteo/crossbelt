import SwiftUI
import Observation

struct ToolbarEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: String
}

struct ToolDef: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var requirement: PaneCommandRequirement = .none
    var needsDual = false
    /// Longer tooltip when the title alone does not say enough.
    var tip: String? = nil
    var isOn: ((AppModel) -> Bool)? = nil
    let run: (AppModel) -> Void
}

enum ToolCatalog {
    /// Items drawn by dedicated views instead of a plain button.
    static let special: [String: (title: String, symbol: String)] = [
        "backfwd": ("Back/Forward", "chevron.left.chevron.right"),
        "title": ("Title", "textformat"),
        "view": ("View", "list.bullet"),
        "space": ("Space", "rectangle.dashed"),
    ]

    static let buttons: [ToolDef] = [
        ToolDef(id: "enclosing", title: "Enclosing Folder", symbol: "chevron.up",
                run: { $0.active.goUp() }),
        ToolDef(id: "dual", title: "Dual Browser", symbol: "rectangle.split.2x1",
                isOn: { $0.dual }, run: { $0.dual.toggle() }),
        ToolDef(id: "swap", title: "Swap Panes", symbol: "arrow.left.arrow.right", needsDual: true,
                run: { $0.swapPanes() }),
        ToolDef(id: "quickLook", title: "Quick Look", symbol: "eye", requirement: .localSelection,
                run: { $0.toggleQuickLook() }),
        ToolDef(id: "hidden", title: "Hidden Files", symbol: "eye.slash", requirement: .directory(.list),
                isOn: { $0.active.showHidden }, run: { $0.active.toggleHidden() }),
        ToolDef(id: "newFolder", title: "New Folder", symbol: "folder.badge.plus", requirement: .destination(.createDirectory),
                run: { $0.newFolder() }),
        ToolDef(id: "projectFolder", title: "New Project Folder", symbol: "folder.badge.gearshape", requirement: .destination(.createDirectory, local: true),
                run: { $0.openProjectFolder() }),
        ToolDef(id: "newFile", title: "New File", symbol: "doc.badge.plus", requirement: .destination(.createFile),
                run: { $0.newFile() }),
        ToolDef(id: "newTab", title: "New Tab", symbol: "plus",
                run: { $0.newTab() }),
        ToolDef(id: "open", title: "Open", symbol: "folder", requirement: .open,
                run: { $0.openSelection() }),
        ToolDef(id: "rename", title: "Rename", symbol: "pencil", requirement: .selection(.rename),
                run: { $0.beginRename($0.activeFileSelection) }),
        ToolDef(id: "duplicate", title: "Duplicate", symbol: "plus.square.on.square", requirement: .duplicate,
                run: { $0.duplicate($0.activeFileSelection) }),
        ToolDef(id: "copy", title: "Copy", symbol: "doc.on.doc", requirement: .transfer(move: false),
                run: { $0.transfer($0.activeFileSelection, move: false) }),
        ToolDef(id: "move", title: "Move", symbol: "arrow.right.doc.on.clipboard", requirement: .transfer(move: true),
                run: { $0.transfer($0.activeFileSelection, move: true) }),
        ToolDef(id: "trash", title: "Move to Trash", symbol: "trash", requirement: .selection(.trash),
                run: { $0.trash($0.activeFileSelection) }),
        ToolDef(id: "compress", title: "Compress", symbol: "arrow.down.right.and.arrow.up.left", requirement: .archiveOutput(.createFile),
                run: { $0.compress($0.activeFileSelection) }),
        ToolDef(id: "decompress", title: "Decompress", symbol: "arrow.up.left.and.arrow.down.right", requirement: .archiveOutput(.createDirectory),
                run: { $0.decompress($0.activeFileSelection) }),
        ToolDef(id: "convert", title: "Convert", symbol: "arrow.triangle.2.circlepath", requirement: .localSelection,
                run: { let images = $0.activeFileSelection.filter { FileTools.isImage($0) }; $0.convertURLs = images.isEmpty ? nil : images }),
        ToolDef(id: "optimize", title: "Optimize", symbol: "photo", requirement: .localSelection,
                run: { $0.optimizeImages($0.activeFileSelection) }),
        ToolDef(id: "stripMeta", title: "Strip Metadata", symbol: "eraser", requirement: .localSelection,
                run: { $0.stripMetadata($0.activeFileSelection) }),
        ToolDef(id: "touch", title: "Touch", symbol: "clock", requirement: .localSelection,
                run: { $0.touch($0.activeFileSelection) }),
        ToolDef(id: "copyPath", title: "Copy Path", symbol: "link", requirement: .fileDirectory,
                run: { $0.copyPath() }),
        ToolDef(id: "terminal", title: "Terminal", symbol: "apple.terminal", requirement: .localDirectory,
                run: { $0.openTerminal() }),
        ToolDef(id: "reload", title: "Reload", symbol: "arrow.clockwise",
                run: { $0.reloadActivePane() }),
        ToolDef(id: "airdrop", title: "AirDrop", symbol: "airplayaudio", requirement: .localSelection,
                run: { $0.airDrop($0.activeFileSelection) }),
        ToolDef(id: "info", title: "Info Panel", symbol: "info.circle",
                isOn: { $0.showInfo }, run: { $0.showInfo.toggle() }),
        ToolDef(id: "connect", title: "Go to", symbol: "arrow.right.circle",
                tip: "Go to a folder or connect to a server (⇧⌘G)", run: { $0.openGoTo() }),
        ToolDef(id: "customize", title: "Settings", symbol: "gearshape",
                run: { $0.showSettings = true }),
    ]

    static func def(_ id: String) -> ToolDef? { buttons.first { $0.id == id } }

    static func title(_ kind: String) -> String { special[kind]?.title ?? def(kind)?.title ?? kind }
    static func symbol(_ kind: String) -> String { special[kind]?.symbol ?? def(kind)?.symbol ?? "questionmark" }

    /// Order of the palette in the Customize sheet.
    static let palette: [String] = [
        "backfwd", "title", "view", "dual", "swap", "enclosing",
        "quickLook", "hidden", "newFolder", "projectFolder", "newFile", "newTab",
        "open", "rename", "duplicate", "copy", "move", "trash", "compress",
        "decompress", "convert", "optimize", "stripMeta", "touch", "copyPath", "terminal", "reload",
        "airdrop", "connect", "info", "customize", "space",
    ]

    static let defaultKinds: [String] = [
        "backfwd", "title", "view", "dual", "swap", "reload", "newFolder", "terminal",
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
