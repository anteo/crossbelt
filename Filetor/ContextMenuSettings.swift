import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: Built-in commands

enum MenuCommand: String, CaseIterable, Identifiable {
    case openWith, copyToPane, moveToPane, tags, compress, archiveProject, imageTools
    case copyPath, touch, getInfo, share, reveal, terminal, favorites, deleteNow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openWith: "Open With"
        case .copyToPane: "Copy to Other Pane"
        case .moveToPane: "Move to Other Pane"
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
        }
    }

    var subtitle: String? {
        switch self {
        case .archiveProject, .favorites: "Folders only"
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
        group("Commands") {
            ForEach(Array(MenuCommand.allCases.enumerated()), id: \.element.id) { index, command in
                switchRow(command.title, subtitle: command.subtitle, isOn: commandBinding(command),
                          last: index == MenuCommand.allCases.count - 1)
            }
        }
        Text("Open, Rename… and Move to Trash are always shown.")
            .font(.system(size: 12 * s))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, -14 * s)
        group("My commands") {
            if customCommands.isEmpty {
                row("No commands yet", "Add one to open files in an app, or to move or copy them to a folder.", last: true) {
                    EmptyView()
                }
            }
            ForEach(Array(customCommands.enumerated()), id: \.element.id) { index, command in
                row(command.title, command.detail, last: index == customCommands.count - 1) {
                    HStack(spacing: 10) {
                        Button("Edit…") { commandEditor = command }
                            .buttonStyle(PathsButtonStyle(scale: s))
                            .help("Edit this command")
                        Toggle("", isOn: customBinding(command)).labelsHidden().toggleStyle(PillSwitchStyle(scale: s))
                    }
                }
            }
        }
        HStack {
            Button("Add Command…") {
                commandEditor = CustomCommand()
            }
            .buttonStyle(PathsButtonStyle(scale: s))
            .help("Add a command to the right-click menu")
            Spacer()
        }
        .padding(.top, -10 * s)
    }

    func saveEditedCommand(_ command: CustomCommand) {
        var c = command
        if c.title.trimmingCharacters(in: .whitespaces).isEmpty { c.title = c.suggestedTitle }
        if let i = customCommands.firstIndex(where: { $0.id == c.id }) {
            customCommands[i] = c
        } else {
            customCommands.append(c)
        }
        CustomCommandStore.save(customCommands)
        commandEditor = nil
    }

    func deleteEditedCommand(_ command: CustomCommand) {
        customCommands.removeAll { $0.id == command.id }
        CustomCommandStore.save(customCommands)
        commandEditor = nil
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
