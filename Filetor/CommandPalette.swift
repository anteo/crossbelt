import SwiftUI

/// One command in the palette.
struct AppCommand: Identifiable {
    let id: String
    let title: String
    var keys = ""
    var requirement: PaneCommandRequirement = .none
    var isEnabled: @MainActor (AppModel) -> Bool = { _ in true }
    let run: @MainActor (AppModel) -> Void

    func canRun(in app: AppModel) -> Bool { requirement.allows(app) && isEnabled(app) }
}

/// Commands offered by the palette (⌘K). Add new commands here.
@MainActor enum CommandCatalog {
    @MainActor private static func hasImage(_ app: AppModel) -> Bool { app.activeFileSelection.contains { FileTools.isImage($0) } }
    @MainActor private static func hasArchive(_ app: AppModel) -> Bool { app.activeFileSelection.contains { FileTools.isArchive($0) } }

    static let newFolder = AppCommand(id: "newFolder", title: "New Folder", keys: "⇧ ⌘ N",
                                      requirement: .destination(.createDirectory)) { $0.newFolder() }
    static let newFile = AppCommand(id: "newFile", title: "New File", keys: "⌥ ⇧ ⌘ N",
                                    requirement: .destination(.createFile)) { $0.newFile() }

    static let calculateFolderSizes = AppCommand(
        id: "calculateFolderSizes", title: "Calculate Folder Sizes", keys: "⇧ ⌘ S",
        requirement: .localSelection,
        isEnabled: { $0.active.selectedFiles(ordered: false).contains(where: \.isDirectory) }
    ) { app in
        app.active.calculateFolderSizes(for: app.active.selectedFiles())
    }

    static let all: [AppCommand] = [
        newFolder,
        newFile,
        AppCommand(id: "projectFolder", title: "New Project Folder…", requirement: .destination(.createDirectory, local: true)) { $0.openProjectFolder() },
        AppCommand(id: "archiveProject", title: "Archive Project…", requirement: .localSelection) { app in
            let selected = app.active.selectedFiles(ordered: false)
            if selected.count == 1, let folder = selected.first, folder.isDirectory {
                app.archiveFolder = folder.url
            }
        },
        AppCommand(id: "savedSearch", title: "New Saved Search…", requirement: .localDirectory) { $0.openNewSavedSearch() },
        AppCommand(id: "rename", title: "Rename…", keys: "F2", requirement: .selection(.rename)) { $0.beginRename($0.activeFileSelection) },
        AppCommand(id: "duplicate", title: "Duplicate", keys: "⌘ D", requirement: .duplicate) { $0.duplicate($0.activeFileSelection) },
        AppCommand(id: "copyTo", title: "Copy to…", requirement: .chooseTransfer(move: false)) { $0.chooseFolderAndTransfer($0.activeFileSelection, move: false) },
        AppCommand(id: "moveTo", title: "Move to…", requirement: .chooseTransfer(move: true)) { $0.chooseFolderAndTransfer($0.activeFileSelection, move: true) },
        AppCommand(id: "trash", title: "Move to Trash", keys: "⌘ ⌫", requirement: .selection(.trash)) { $0.trash($0.activeFileSelection) },
        AppCommand(id: "deleteNow", title: "Delete Immediately…", keys: "⌥ ⌘ ⌫", requirement: .selection(.delete)) { $0.deleteImmediately($0.activeFileSelection) },
        AppCommand(id: "copyOther", title: "Copy to Other Pane", keys: "F5", requirement: .transfer(move: false)) { $0.transfer($0.activeFileSelection, move: false) },
        AppCommand(id: "moveOther", title: "Move to Other Pane", keys: "F6", requirement: .transfer(move: true)) { $0.transfer($0.activeFileSelection, move: true) },
        AppCommand(id: "info", title: "Get Info", keys: "⌘ I", requirement: .localSelection) { $0.getInfo($0.activeFileSelection) },
        calculateFolderSizes,
        AppCommand(id: "compress", title: "Compress", requirement: .archiveOutput(.createFile)) { $0.compress($0.activeFileSelection) },
        AppCommand(id: "decompress", title: "Decompress", requirement: .archiveOutput(.createDirectory), isEnabled: hasArchive) { $0.decompress($0.activeFileSelection) },
        AppCommand(id: "rotL", title: "Rotate Left", requirement: .localSelection, isEnabled: hasImage) { $0.rotateImages($0.activeFileSelection, degrees: 270) },
        AppCommand(id: "rotR", title: "Rotate Right", requirement: .localSelection, isEnabled: hasImage) { $0.rotateImages($0.activeFileSelection, degrees: 90) },
        AppCommand(id: "toPNG", title: "Convert Image to PNG", requirement: .localSelection, isEnabled: hasImage) { $0.convertImages($0.activeFileSelection, format: "png", ext: "png") },
        AppCommand(id: "toJPEG", title: "Convert Image to JPEG", requirement: .localSelection, isEnabled: hasImage) { $0.convertImages($0.activeFileSelection, format: "jpeg", ext: "jpg") },
        AppCommand(id: "toHEIC", title: "Convert Image to HEIC", requirement: .localSelection, isEnabled: hasImage) { $0.convertImages($0.activeFileSelection, format: "heic", ext: "heic") },
        AppCommand(id: "optimize", title: "Optimize Images…", requirement: .localSelection, isEnabled: hasImage) { $0.optimizeImages($0.activeFileSelection) },
        AppCommand(id: "stripMeta", title: "Strip Metadata", requirement: .localSelection, isEnabled: hasImage) { $0.stripMetadata($0.activeFileSelection) },
        AppCommand(id: "toWebP", title: "Convert Image to WebP", requirement: .localSelection, isEnabled: { hasImage($0) && FileTools.canWriteWebP }) { $0.convertImages($0.activeFileSelection, format: "webp", ext: "webp") },
        AppCommand(id: "toTIFF", title: "Convert Image to TIFF", requirement: .localSelection, isEnabled: hasImage) { $0.convertImages($0.activeFileSelection, format: "tiff", ext: "tiff") },
        AppCommand(id: "dupes", title: "Find Duplicates…", requirement: .localDirectory) { $0.findDuplicates() },
        AppCommand(id: "largeFiles", title: "Large Files…", requirement: .localDirectory) { $0.findLargeFiles() },
        AppCommand(id: "compare", title: "Compare Folders…", requirement: .localDirectories) { $0.compareFolders() },
        AppCommand(id: "sync", title: "Synchronize…", requirement: .localSyncDirectories) { $0.synchronize() },
        AppCommand(id: "connect", title: "Connect to Server…") { $0.openConnect() },
        AppCommand(id: "copyPath", title: "Copy Path", requirement: .fileDirectory) { $0.copyPath() },
        AppCommand(id: "swap", title: "Swap Panes") { $0.swapPanes() },
        AppCommand(id: "reload", title: "Reload", keys: "⌥ ⌘ R") { $0.reloadActivePane() },
        AppCommand(id: "hidden", title: "Show or Hide Hidden Files", keys: "⇧ ⌘ .", requirement: .directory(.list)) { $0.active.toggleHidden() },
        AppCommand(id: "search", title: "Search", keys: "⌘ F", requirement: .directory(.list)) { $0.activateSearch() },
        AppCommand(id: "goTo", title: "Go to Folder…", keys: "⇧ ⌘ G") { $0.openGoTo() },
        AppCommand(id: "newTab", title: "New Tab", keys: "⌘ T") { $0.newTab() },
        AppCommand(id: "closeTab", title: "Close Tab", keys: "⌘ W") { $0.closeTab() },
        AppCommand(id: "infoPanel", title: "Show or Hide Info Panel", keys: "⌥ ⌘ I") { $0.showInfo.toggle() },
        AppCommand(id: "shortcuts", title: "Keyboard Shortcuts", keys: "⌥ ⌘ K") { $0.showShortcuts.toggle() },
        AppCommand(id: "customize", title: "Customize Toolbar…") { $0.showCustomize = true },
        AppCommand(id: "restoreToolbar", title: "Restore Toolbar Defaults") { $0.toolbarModel.restoreDefaults() },
        AppCommand(id: "settings", title: "Settings…", keys: "⌘ ,") { $0.showSettings = true },
    ]
}

/// Popup with a search field listing all commands (⌘K).
struct CommandPalette: View {
    let app: AppModel
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("aiProvider") private var aiProvider = 0
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var s: CGFloat { UIScale.value(textSize) }

    private var results: [(cmd: AppCommand, enabled: Bool)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let matches = CommandCatalog.all.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }
        let pairs = matches.map { (cmd: $0, enabled: $0.canRun(in: app)) }
        let prefix = pairs.filter { q.isEmpty || $0.cmd.title.lowercased().hasPrefix(q.lowercased()) }
        let rest = pairs.filter { !(q.isEmpty || $0.cmd.title.lowercased().hasPrefix(q.lowercased())) }
        let ordered = prefix + rest
        var list = ordered.filter(\.enabled) + ordered.filter { !$0.enabled }
        // A sentence can be sent to the AI as a search. It comes first when no command matches, otherwise last.
        if aiProvider != 0, PaneCommandRequirement.localDirectory.allows(app), q.split(separator: " ").count >= 2 {
            let ask = AppCommand(id: "askAI", title: "Search with AI: \(q)", requirement: .localDirectory) { app in
                app.active.filter = q
                app.active.askAI(q)
            }
            if matches.isEmpty { list = [(cmd: ask, enabled: true)] } else { list.append((cmd: ask, enabled: true)) }
        }
        return list
    }

    private func run(_ i: Int) {
        let list = results
        guard list.indices.contains(i), list[i].enabled else { return }
        let cmd = list[i].cmd
        app.showPalette = false
        DispatchQueue.main.async {
            if cmd.canRun(in: app) { cmd.run(app) }
        }
    }

    var body: some View {
        let list = results
        ZStack(alignment: .top) {
            Color.black.opacity(0.16)
                .ignoresSafeArea()
                .onTapGesture { app.dismissFileOverlay(\.showPalette) }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(aiProvider != 0 ? "Search actions or ask AI…" : "Search actions…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16 * s))
                        .focused($focused)
                        .onSubmit { run(index) }
                        .onKeyPress(.downArrow) { index = min(index + 1, max(list.count - 1, 0)); return .handled }
                        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                        .onChange(of: query) { _, _ in index = 0 }
                }
                .padding(.horizontal, 18)
                .frame(height: 54 * s)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.cmd.id) { i, r in
                                row(r.cmd, enabled: r.enabled, selected: i == index)
                                    .id(r.cmd.id)
                                    .onTapGesture { run(i) }
                            }
                            if list.isEmpty {
                                Text("No matching commands")
                                    .font(.system(size: 13.5 * s))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, minHeight: 60 * s)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 380 * s)
                    .onChange(of: index) { _, new in
                        if list.indices.contains(new) { proxy.scrollTo(list[new].cmd.id) }
                    }
                }
                Divider()
                HStack(spacing: 18) {
                    Text("↑ ↓ to move")
                    Text("Return to run")
                    Text("Esc to close")
                    Spacer(minLength: 0)
                }
                .font(.system(size: 12 * s))
                .foregroundStyle(Color.primary.opacity(0.5))
                .padding(.horizontal, 18)
                .frame(height: 36 * s)
                .background(Color.primary.opacity(0.03))
            }
            .frame(width: 560 * s)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.12)))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
            .scaleEffect(reduceMotion || appeared ? 1 : 0.97, anchor: .top)
            .padding(.top, 92)
        }
        .onAppear {
            // Let the menu key equivalent finish dispatching before focusing the new field.
            DispatchQueue.main.async {
                if app.showPalette { focused = true }
            }
            withAnimation(.easeOut(duration: 0.16)) { appeared = true }
        }
    }

    private func row(_ cmd: AppCommand, enabled: Bool, selected: Bool) -> some View {
        HStack(spacing: 0) {
            Text(cmd.title)
                .font(.system(size: 14 * s))
                .foregroundStyle(enabled ? Color.primary : Color.primary.opacity(0.35))
            Spacer(minLength: 12)
            if !cmd.keys.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(cmd.keys.split(separator: " ").enumerated()), id: \.offset) { _, k in
                        Text(String(k))
                            .font(.system(size: 12 * s))
                            .foregroundStyle(enabled ? Color.primary : Color.primary.opacity(0.35))
                            .frame(minWidth: 24 * s, minHeight: 22 * s)
                            .padding(.horizontal, 2)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.1)))
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 38 * s)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected && enabled ? Color.filetor.opacity(0.14) : Color.clear))
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
    }
}

/// One-time hint shown after the first launch: "Press ⌘K to browse actions".
struct ActionsHint: View {
    let app: AppModel
    @AppStorage("actionsHintShown") private var shown = false
    @AppStorage("textSize") private var textSize = 1
    @State private var visible = false

    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        ZStack {
            // Keeps the view alive so the .task below runs even while the hint is hidden.
            Color.clear.frame(width: 1, height: 1).allowsHitTesting(false)
            if visible {
                HStack(spacing: 10) {
                    Text("Press")
                    HStack(spacing: 4) {
                        key("⌘")
                        key("K")
                    }
                    Text("to browse actions")
                    Button { withAnimation { visible = false } } label: {
                        Text("✕")
                            .font(.system(size: 11 * s))
                            .frame(width: 24 * s, height: 24 * s)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 4)
                }
                .font(.system(size: 14 * s))
                .foregroundStyle(.white)
                .padding(.leading, 18)
                .padding(.trailing, 10)
                .frame(height: 44 * s)
                .background(Capsule().fill(Color(white: 0.11)))
                .shadow(color: .black.opacity(0.28), radius: 15, y: 10)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .task {
            guard !shown else { return }
            try? await Task.sleep(for: .seconds(1))
            shown = true
            withAnimation { visible = true }
            try? await Task.sleep(for: .seconds(12))
            withAnimation { visible = false }
        }
        .onChange(of: app.showPalette) { _, on in
            if on { withAnimation { visible = false } }
        }
    }

    private func key(_ k: String) -> some View {
        Text(k)
            .font(.system(size: 12.5 * s))
            .padding(.horizontal, 6)
            .frame(minWidth: 24 * s, minHeight: 24 * s)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.16)))
    }
}
