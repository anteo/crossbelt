import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: Built-in commands

enum MenuCommand: String, CaseIterable, Identifiable {
    case openWith, copyToPane, moveToPane, addToDropStack, tags, compress, archiveProject, imageTools
    case copyPath, touch, getInfo, share, reveal, terminal, favorites, deleteNow
    case newFolderWithSelection, showPackage, showInFolder, containingWindow, containingTab

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openWith: "Open With"
        case .copyToPane: "Copy to Other Pane"
        case .moveToPane: "Move to Other Pane"
        case .addToDropStack: "Add to Drop Stack"
        case .tags: "Tags"
        case .compress: "Compress and Decompress"
        case .archiveProject: "Archive Project…"
        case .imageTools: "Image tools"
        case .copyPath: "Copy Path"
        case .touch: "Touch"
        case .getInfo: "Get Info"
        case .share: "Share"
        case .reveal: "Reveal in Finder"
        case .terminal: "Open in Terminal"
        case .favorites: "Add to Favorites"
        case .deleteNow: "Delete Immediately…"
        case .newFolderWithSelection: "New Folder with Selection…"
        case .showPackage: "Show Package Contents"
        case .showInFolder: "Show in Folder"
        case .containingWindow: "Containing Folder in New Window"
        case .containingTab: "Containing Folder in New Tab"
        }
    }

    var subtitle: String? {
        switch self {
        case .archiveProject, .favorites: "Folders only"
        case .newFolderWithSelection: "Files and folders"
        case .showPackage: "Apps and packages only"
        case .showInFolder, .containingWindow, .containingTab: "Search results only"
        case .imageTools: "Rotate, Convert, Optimize and Strip Metadata. Images only"
        default: nil
        }
    }

    static let storageKey = "hiddenMenuCommands"

    static var hidden: Set<String> {
        Set((UserDefaults.standard.string(forKey: storageKey) ?? "").split(separator: ",").map(String.init))
    }

    var isOn: Bool { !MenuCommand.hidden.contains(rawValue) }
}

// MARK: Fixed commands and menu order

/// Commands that are always in the menu: they can be moved, not switched off.
enum FixedCommand: String {
    case open, rename, trash

    var title: String {
        switch self {
        case .open: "Open"
        case .rename: "Rename…"
        case .trash: "Move to Trash"
        }
    }
}

/// The order of the right-click menu. Rows are "f:<fixed>", "c:<built-in>", "u:<custom id>" and "s:<separator id>".
enum MenuLayout {
    static let key = "menuLayout"

    static let defaults: [String] = [
        "f:open", "c:openWith", "s:1",
        "f:rename", "c:copyToPane", "c:moveToPane", "c:addToDropStack", "s:2",
        "c:tags", "s:3",
        "c:compress", "c:archiveProject", "c:imageTools", "c:newFolderWithSelection", "s:4",
        "c:copyPath", "c:touch", "c:getInfo", "c:share", "c:reveal", "c:terminal", "c:showPackage", "s:5",
        "c:favorites", "c:showInFolder", "c:containingWindow", "c:containingTab", "s:6",
        "f:trash", "c:deleteNow",
    ]

    static func load() -> [String] {
        var ids = defaults
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([String].self, from: data) {
            ids = saved
        }
        let customs = CustomCommandStore.load()
        let customIDs = Set(customs.map { "u:" + $0.id.uuidString })
        ids = ids.filter { id in
            if id.hasPrefix("u:") { return customIDs.contains(id) }
            if id.hasPrefix("c:") { return MenuCommand(rawValue: String(id.dropFirst(2))) != nil }
            if id.hasPrefix("f:") { return FixedCommand(rawValue: String(id.dropFirst(2))) != nil }
            return id.hasPrefix("s:")
        }
        // A built-in command that is missing (a new version added it) goes after the default row that precedes it.
        for (i, d) in defaults.enumerated() where !d.hasPrefix("s:") && !ids.contains(d) {
            var at = i == 0 ? 0 : ids.count
            var j = i - 1
            while j >= 0 {
                if let p = ids.firstIndex(of: defaults[j]) { at = p + 1; break }
                j -= 1
            }
            ids.insert(d, at: min(at, ids.count))
        }
        for c in customs where !ids.contains("u:" + c.id.uuidString) {
            ids.insert("u:" + c.id.uuidString, at: customInsertIndex(ids))
        }
        return ids
    }

    static func save(_ ids: [String]) {
        if let data = try? JSONEncoder().encode(ids) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// A new command of the user goes after the last one, or after Show Package Contents.
    static func customInsertIndex(_ ids: [String]) -> Int {
        if let last = ids.lastIndex(where: { $0.hasPrefix("u:") }) { return last + 1 }
        if let p = ids.firstIndex(of: "c:showPackage") { return p + 1 }
        if let t = ids.firstIndex(of: "f:trash") { return t }
        return ids.count
    }
}

// MARK: Custom commands

struct CustomCommand: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case openWith = "Open With"
        case moveTo = "Move to"
        case copyTo = "Copy to"
    }

    var id = UUID()
    var kind: Kind = .openWith
    var title = ""
    var path = ""
    var enabled = true

    var detail: String {
        let name = FileManager.default.displayName(atPath: path)
        return "\(kind.rawValue) · \(name)"
    }

    var suggestedTitle: String {
        let name = FileManager.default.displayName(atPath: path)
        switch kind {
        case .openWith: return "Open in \(name)"
        case .moveTo: return "Move to \(name)"
        case .copyTo: return "Copy to \(name)"
        }
    }
}

enum CustomCommandStore {
    static let key = "customMenuCommands"

    static func load() -> [CustomCommand] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([CustomCommand].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [CustomCommand]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: Settings page

extension SettingsSheet {
    func commandBinding(_ command: MenuCommand) -> Binding<Bool> {
        Binding(
            get: { !hiddenCommands.split(separator: ",").map(String.init).contains(command.rawValue) },
            set: { on in
                var set = Set(hiddenCommands.split(separator: ",").map(String.init))
                if on { set.remove(command.rawValue) } else { set.insert(command.rawValue) }
                hiddenCommands = set.sorted().joined(separator: ",")
            })
    }

    func customBinding(_ command: CustomCommand) -> Binding<Bool> {
        Binding(
            get: { customCommands.first { $0.id == command.id }?.enabled ?? false },
            set: { on in
                guard let i = customCommands.firstIndex(where: { $0.id == command.id }) else { return }
                customCommands[i].enabled = on
                CustomCommandStore.save(customCommands)
            })
    }

    @ViewBuilder var contextMenuContent: some View {
        group("Menu") {
            ForEach(Array(menuIDs.enumerated()), id: \.element) { index, id in
                menuRow(id, last: index == menuIDs.count - 1)
                    .onDrop(of: [.plainText], delegate: MenuRowDrop(id: id, ids: $menuIDs, dragging: $draggingID))
            }
        }
        Text("Drag the handle to change the order. Items that do not apply to the selection are skipped, and separators next to each other are shown once.")
            .font(.system(size: 12 * s))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, -14 * s)
        HStack(spacing: 8) {
            Button("Add Command…") {
                commandEditor = CustomCommand()
            }
            .buttonStyle(PathsButtonStyle(scale: s))
            .help("Add a command to the right-click menu")
            Button("Add Separator") {
                menuIDs.insert("s:" + UUID().uuidString, at: min(1, menuIDs.count))
                MenuLayout.save(menuIDs)
            }
            .buttonStyle(PathsButtonStyle(scale: s))
            .help("Adds a separator at the top of the list. Drag it where you want it.")
            Button(confirmReset ? "Reset" : "Reset Menu…") {
                if confirmReset {
                    MenuLayout.reset()
                    menuIDs = MenuLayout.load()
                    confirmReset = false
                } else {
                    confirmReset = true
                }
            }
            .buttonStyle(PathsButtonStyle(scale: s))
            .help(confirmReset
                  ? "Click again to restore the default order and separators. Switches and your own commands stay."
                  : "Restore the default order and separators")
            Spacer()
        }
        .padding(.top, -10 * s)
    }

    func menuRowTitle(_ id: String) -> String {
        if id.hasPrefix("s:") { return "Separator" }
        if id.hasPrefix("f:"), let fixed = FixedCommand(rawValue: String(id.dropFirst(2))) { return fixed.title }
        if id.hasPrefix("c:"), let command = MenuCommand(rawValue: String(id.dropFirst(2))) { return command.title }
        if id.hasPrefix("u:"), let command = customCommands.first(where: { "u:" + $0.id.uuidString == id }) { return command.title }
        return ""
    }

    @ViewBuilder func menuRow(_ id: String, last: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12 * s))
                    .foregroundStyle(.secondary)
                    .frame(width: 18 * s, height: 24 * s)
                    .contentShape(Rectangle())
                    .onDrag {
                        draggingID = id
                        return NSItemProvider(object: id as NSString)
                    } preview: {
                        Text(menuRowTitle(id))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
                    }
                    .help("Drag to change the order")
                menuRowContent(id)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10 * s)
            if !last { Divider().padding(.horizontal, 14) }
        }
    }

    @ViewBuilder func menuRowContent(_ id: String) -> some View {
        if id.hasPrefix("s:") {
            Text("Separator").foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Button("Remove") {
                menuIDs.removeAll { $0 == id }
                MenuLayout.save(menuIDs)
            }
            .buttonStyle(PathsButtonStyle(scale: s))
            .help("Remove this separator")
        } else if id.hasPrefix("f:"), let fixed = FixedCommand(rawValue: String(id.dropFirst(2))) {
            Text(fixed.title)
            Spacer(minLength: 12)
            Text("Always shown").foregroundStyle(.secondary)
        } else if id.hasPrefix("c:"), let command = MenuCommand(rawValue: String(id.dropFirst(2))) {
            VStack(alignment: .leading, spacing: 2) {
                Text(command.title)
                if let sub = command.subtitle {
                    Text(sub).font(.system(size: 11 * s)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: commandBinding(command)).labelsHidden().toggleStyle(PillSwitchStyle(scale: s))
        } else if id.hasPrefix("u:"), let command = customCommands.first(where: { "u:" + $0.id.uuidString == id }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(command.title)
                Text(command.detail).font(.system(size: 11 * s)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            HStack(spacing: 10) {
                Button("Edit…") { commandEditor = command }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .help("Edit this command")
                Toggle("", isOn: customBinding(command)).labelsHidden().toggleStyle(PillSwitchStyle(scale: s))
            }
        }
    }

    func saveEditedCommand(_ command: CustomCommand) {
        var c = command
        if c.title.trimmingCharacters(in: .whitespaces).isEmpty { c.title = c.suggestedTitle }
        if let i = customCommands.firstIndex(where: { $0.id == c.id }) {
            customCommands[i] = c
        } else {
            customCommands.append(c)
            menuIDs.insert("u:" + c.id.uuidString, at: MenuLayout.customInsertIndex(menuIDs))
            MenuLayout.save(menuIDs)
        }
        CustomCommandStore.save(customCommands)
        commandEditor = nil
    }

    func deleteEditedCommand(_ command: CustomCommand) {
        customCommands.removeAll { $0.id == command.id }
        CustomCommandStore.save(customCommands)
        menuIDs.removeAll { $0 == "u:" + command.id.uuidString }
        MenuLayout.save(menuIDs)
        commandEditor = nil
    }
}

/// Moves the dragged row to the row it is dragged over, so the list reorders while dragging.
struct MenuRowDrop: DropDelegate {
    let id: String
    @Binding var ids: [String]
    @Binding var dragging: String?

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != id,
              let from = ids.firstIndex(of: d), let to = ids.firstIndex(of: id) else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            ids.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
        MenuLayout.save(ids)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        MenuLayout.save(ids)
        return true
    }
}

// MARK: Editor

struct CommandEditor: View {
    @State var command: CustomCommand
    let isNew: Bool
    let scale: CGFloat
    let onSave: (CustomCommand) -> Void
    let onDelete: (CustomCommand) -> Void
    let onCancel: () -> Void
    @State private var confirmDelete = false

    private var kindIndex: Binding<Int> {
        Binding(
            get: { CustomCommand.Kind.allCases.firstIndex(of: command.kind) ?? 0 },
            set: { i in
                let kind = CustomCommand.Kind.allCases[i]
                if kind != command.kind {
                    command.kind = kind
                    command.path = ""
                }
            })
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        if command.kind == .openWith {
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.prompt = "Choose"
        } else {
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "Choose"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        command.path = url.path
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
                .contentShape(Rectangle())
                .onTapGesture { onCancel() }
            VStack(alignment: .leading, spacing: 16 * scale) {
                Text(isNew ? "Add Command" : "Edit Command")
                    .font(.system(size: 22 * scale, weight: .semibold))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Type").font(.system(size: 12 * scale)).foregroundStyle(.secondary)
                    SegmentedChoice(options: CustomCommand.Kind.allCases.map(\.rawValue), selection: kindIndex, scale: scale)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Name in the menu").font(.system(size: 12 * scale)).foregroundStyle(.secondary)
                    TextField(command.path.isEmpty ? "Name" : command.suggestedTitle, text: $command.title)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(command.kind == .openWith ? "Application" : "Folder")
                        .font(.system(size: 12 * scale)).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        if !command.path.isEmpty {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: command.path))
                                .resizable().frame(width: 20, height: 20)
                            Text(FileManager.default.displayName(atPath: command.path)).lineLimit(1)
                        } else {
                            Text(command.kind == .openWith ? "No application chosen" : "No folder chosen")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Choose…") { choose() }
                            .buttonStyle(PathsButtonStyle(scale: scale))
                            .help(command.kind == .openWith ? "Choose an application" : "Choose a folder")
                    }
                    if command.kind == .openWith {
                        Text("The command is shown for files that this application can open.")
                            .font(.system(size: 12 * scale)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    if !isNew {
                        if confirmDelete {
                            Button("Delete") { onDelete(command) }
                                .buttonStyle(PathsButtonStyle(scale: scale))
                                .help("Delete this command. This cannot be undone.")
                        } else {
                            Button("Delete…") { confirmDelete = true }
                                .buttonStyle(PathsButtonStyle(scale: scale))
                                .help("Delete this command")
                        }
                    }
                    Spacer()
                    Button("Cancel") { onCancel() }
                        .buttonStyle(PathsButtonStyle(scale: scale))
                        .keyboardShortcut(.cancelAction)
                        .help("Close without saving")
                    Button(isNew ? "Add" : "Save") { onSave(command) }
                        .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
                        .disabled(command.path.isEmpty)
                        .keyboardShortcut(.defaultAction)
                        .help(command.path.isEmpty ? "Choose an application or folder first" : "Save this command")
                }
            }
            .padding(26)
            .frame(width: 440 * scale, height: 380 * scale)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))
        }
    }
}
