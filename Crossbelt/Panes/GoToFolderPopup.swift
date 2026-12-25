import SwiftUI
import AppKit

nonisolated enum GoToInput {
    case location(URL)
    case server(URL?)

    init(_ text: String, from folder: URL?, using fileSystems: FileSystems) {
        var path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.count >= 2, (path.hasPrefix("\"") && path.hasSuffix("\"")) || (path.hasPrefix("'") && path.hasSuffix("'")) {
            path = String(path.dropFirst().dropLast())
        }
        if path.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil {
            let address = URL(string: path)
            if let address, fileSystems.handles(address) {
                self = .location(address.path.isEmpty ? FileReference(address).root ?? address : address)
            } else {
                self = .server(address.flatMap { $0.host?.isEmpty == false ? $0 : nil })
            }
            return
        }
        if let folder, !folder.isFileURL, let root = FileReference(folder).root {
            let start = path.hasPrefix("/") ? [] : folder.pathComponents.filter { $0 != "/" }
            var components = start
            for component in path.split(separator: "/") {
                switch component {
                case ".": continue
                case "..": if !components.isEmpty { components.removeLast() }
                default: components.append(String(component))
                }
            }
            let url = root.appending(path: components.joined(separator: "/"),
                                     directoryHint: path.hasSuffix("/") ? .isDirectory : .notDirectory)
            self = .location(components.isEmpty ? root : url)
        } else {
            let expanded = (path as NSString).expandingTildeInPath
            let hint: URL.DirectoryHint = path.hasSuffix("/") ? .isDirectory : .notDirectory
            if let folder, folder.isFileURL, !expanded.hasPrefix("/") {
                self = .location(folder.appending(path: expanded, directoryHint: hint).standardizedFileURL)
            } else {
                self = .location(URL(filePath: expanded, directoryHint: hint))
            }
        }
    }

    var location: URL? {
        if case .location(let url) = self { return url }
        return nil
    }

    static func entry(at url: URL, using fileSystems: FileSystems) async -> FileItem? {
        if let item = try? await fileSystems.item(at: url) { return item }
        guard !url.isFileURL, !url.hasDirectoryPath, !Task.isCancelled else { return nil }
        return try? await fileSystems.item(at: FileReference(url).directoryURL)
    }
}

/// One popup for Go to and Connect to: a path opens a folder (or a file's folder with the file selected),
/// an address such as smb://server/share connects to the server.
struct GoToFolderPopup: View {
    let app: AppModel
    @State private var text = ""
    @State private var selection: Selection?
    @State private var message: String?
    @State private var waiting = false
    @State private var pathIntent: PathIntent?
    @State private var directorySnapshot: (query: DirectoryQuery, entries: [Entry])?
    @State private var filteredSnapshot: (filter: DirectoryFilter, entries: [Entry])?
    @State private var keyMonitor: Any?
    @FocusState private var focused: Bool
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("recentServers") private var recentServersRaw = ""
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var s: CGFloat { UIScale.value(textSize) }
    private var isBusy: Bool { waiting || pathIntent != nil }
    private let pageRows = 8
    private var rowHeight: CGFloat { 38 * s }

    private enum Action {
        case path(URL)
        case connect(String)
        case savedConnection(UUID)
    }

    private struct Row {
        let icon: String
        let tinted: Bool
        let title: String
        let kind: String
        let action: Action
        /// Text that Tab puts in the field.
        let completion: String?
    }

    private struct Selection: Equatable {
        let index: Int
        let request = UUID()
    }

    nonisolated private struct Entry: Sendable {
        let url: URL
        let isFolder: Bool
    }

    nonisolated private struct DirectoryQuery: Hashable, Sendable {
        let directory: URL
        let showHidden: Bool
    }

    nonisolated private struct DirectoryFilter: Hashable, Sendable {
        let query: DirectoryQuery
        let prefix: String
    }

    nonisolated private struct PathIntent: Hashable, Sendable {
        let url: URL
        let fallback: URL?
        let query: DirectoryQuery?
        let prefix: String
        let session: UUID
        let paneID: UUID
        let generation: Int
    }

    // MARK: Typed text

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var input: GoToInput { GoToInput(trimmed, from: app.active.fileDirectory, using: app.fileSystems) }
    private var isServerInput: Bool { input.location == nil }

    /// A complete address (scheme and host), or nil while it is still being typed.
    private var serverAddress: String? {
        if case .server(let address) = input { return address?.absoluteString }
        return nil
    }

    private var showsHistory: Bool { trimmed.isEmpty }
    private var highlightedIndex: Int? { selection?.index ?? (showsHistory ? 0 : nil) }

    /// Folder being typed in, and the start of the name after the last slash.
    private var split: (dir: URL, prefix: String) {
        guard let url = input.location else { return (app.active.currentURL, "") }
        if url.hasDirectoryPath { return (url, "") }
        return (FileReference(url).parentDirectory, url.lastPathComponent)
    }

    private var directoryQuery: DirectoryQuery? {
        guard input.location != nil, !showsHistory else { return nil }
        let (directory, prefix) = split
        return DirectoryQuery(directory: directory, showHidden: app.active.showHidden || prefix.hasPrefix("."))
    }

    private var directoryFilter: DirectoryFilter? {
        guard let query = directoryQuery, directorySnapshot?.query == query else { return nil }
        let prefix = split.prefix
        return prefix.isEmpty ? nil : DirectoryFilter(query: query, prefix: prefix)
    }

    nonisolated private static func readDirectory(_ query: DirectoryQuery, using fileSystems: FileSystems) async -> [Entry] {
        guard let listing = try? await fileSystems.list(query.directory, hidden: query.showHidden),
              listing.error == nil, !Task.isCancelled else { return [] }
        return listing.items.map {
            (entry: Entry(url: $0.url, isFolder: $0.isDirectory), sortName: $0.name.lowercased())
        }.sorted { lhs, rhs in
            if lhs.entry.isFolder != rhs.entry.isFolder { return lhs.entry.isFolder }
            return lhs.sortName < rhs.sortName
        }.map { $0.entry }
    }

    nonisolated private static func matches(_ entry: Entry, prefix: String) -> Bool {
        prefix.isEmpty || entry.url.lastPathComponent.range(
            of: prefix, options: [.caseInsensitive, .diacriticInsensitive, .anchored]
        ) != nil
    }

    private func loadSuggestions(for query: DirectoryQuery) async {
        if directorySnapshot?.query == query { return }
        let worker = Task.detached(priority: .userInitiated) { [fileSystems = app.fileSystems] in
            await Self.readDirectory(query, using: fileSystems)
        }
        let entries = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, app.showGoTo, directoryQuery == query else { return }
        filteredSnapshot = nil
        directorySnapshot = (query, entries)
    }

    private func filterSuggestions(_ filter: DirectoryFilter) async {
        guard let snapshot = directorySnapshot, snapshot.query == filter.query else { return }
        let worker = Task.detached(priority: .userInitiated) { () -> [Entry] in
            var matches: [Entry] = []
            for entry in snapshot.entries {
                guard !Task.isCancelled else { return [] }
                if Self.matches(entry, prefix: filter.prefix) { matches.append(entry) }
            }
            return matches
        }
        let entries = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, app.showGoTo, directoryFilter == filter else { return }
        filteredSnapshot = (filter, entries)
    }

    private var directorySuggestions: [Entry] {
        guard let snapshot = directorySnapshot, snapshot.query == directoryQuery else { return [] }
        guard let filter = directoryFilter else { return snapshot.entries }
        guard let filteredSnapshot, filteredSnapshot.filter == filter else { return [] }
        return filteredSnapshot.entries
    }

    private var recentServers: [String] { recentServersRaw.split(separator: "\n").compactMap { SavedConnection.historyAddress(String($0)) } }
    private var recentFolders: [String] { RecentFolderHistory.shared.paths }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private func displayPath(_ url: URL, isFolder: Bool) -> String {
        let path = url.isFileURL ? abbreviated(url.path) : url.absoluteString
        return isFolder && !path.hasSuffix("/") ? path + "/" : path
    }

    /// `host/share` instead of `smb://host/share`.
    private func serverTitle(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host else { return address }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty ? host : "\(host)/\(path)"
    }

    private func serverRow(_ address: String) -> Row {
        Row(icon: "desktopcomputer", tinted: true, title: serverTitle(address),
            kind: L10n.text("Server"), action: .connect(address), completion: address)
    }

    private func savedRow(_ connection: SavedConnection) -> Row {
        Row(icon: connection.kind.icon, tinted: true,
            title: connection.title, kind: connection.kind.title, action: .savedConnection(connection.id), completion: nil)
    }

    // MARK: Rows

    private var shortcutRows: [Row] {
        if case .server = input {
            var out: [Row] = []
            if let address = serverAddress {
                out.append(Row(icon: "link", tinted: true, title: L10n.format("Connect to %@", "\(serverTitle(address))"),
                               kind: L10n.text("Server"), action: .connect(address), completion: nil))
            }
            let q = trimmed.lowercased()
            for r in recentServers where r != serverAddress && r.lowercased().contains(q) {
                out.append(serverRow(r))
                if out.count >= 4 { break }
            }
            return out
        }
        if showsHistory {
            var out: [Row] = []
            for p in recentFolders.prefix(3) {
                let url = URL(filePath: p, directoryHint: .isDirectory)
                out.append(Row(icon: "folder.fill", tinted: true, title: abbreviated(p), kind: L10n.text("Folder"),
                               action: .path(url), completion: displayPath(url, isFolder: true)))
            }
            for r in recentServers.prefix(3) { out.append(serverRow(r)) }
            out += app.connections.items.prefix(3).map(savedRow)
            return out
        }
        return trimmed.contains("/") ? [] : app.connections.items.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
        }.prefix(3).map(savedRow)
    }

    private func row(at position: Int, shortcuts: [Row], entries: [Entry]) -> Row {
        if position < shortcuts.count { return shortcuts[position] }
        let entry = entries[position - shortcuts.count]
        return Row(icon: entry.isFolder ? "folder.fill" : "doc", tinted: entry.isFolder,
                   title: entry.url.lastPathComponent, kind: entry.isFolder ? L10n.text("Folder") : L10n.text("File"),
                   action: .path(entry.url), completion: displayPath(entry.url, isFolder: entry.isFolder))
    }

    private func row(at position: Int) -> Row? {
        let shortcuts = shortcutRows
        let entries = directorySuggestions
        guard position >= 0, position < shortcuts.count + entries.count else { return nil }
        return row(at: position, shortcuts: shortcuts, entries: entries)
    }

    // MARK: Actions

    private func close() { app.dismissFileOverlay(\.showGoTo) }

    private func remember(_ list: String, adding value: String) -> String {
        var items = list.split(separator: "\n").map(String.init).filter { $0 != value }
        items.insert(value, at: 0)
        return items.prefix(5).joined(separator: "\n")
    }

    private func go(to url: URL, fallback: URL? = nil, query: DirectoryQuery? = nil) {
        guard !isBusy else { return }
        let pane = app.active
        message = nil
        pathIntent = PathIntent(url: url, fallback: fallback, query: query, prefix: split.prefix,
                                session: app.goToSession, paneID: pane.id, generation: pane.navigationGeneration)
    }

    private func resolve(_ intent: PathIntent) async {
        let cachedEntries = directorySnapshot.flatMap { $0.query == intent.query ? $0.entries : nil }
        let worker = Task.detached(priority: .userInitiated) { [fileSystems = app.fileSystems] () -> Entry? in
            if let exact = await GoToInput.entry(at: intent.url, using: fileSystems) {
                return Entry(url: exact.url, isFolder: exact.isDirectory)
            }
            guard !Task.isCancelled else { return nil }
            if let fallback = intent.fallback {
                guard let item = await GoToInput.entry(at: fallback, using: fileSystems) else { return nil }
                return Entry(url: item.url, isFolder: item.isDirectory)
            }
            if let query = intent.query {
                let entries: [Entry]
                if let cachedEntries { entries = cachedEntries }
                else { entries = await Self.readDirectory(query, using: fileSystems) }
                return entries.first { Self.matches($0, prefix: intent.prefix) }
            }
            return nil
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, pathIntent == intent, app.showGoTo, app.goToSession == intent.session else { return }
        pathIntent = nil
        let pane = app.active
        guard pane.id == intent.paneID, pane.navigationGeneration == intent.generation else { return }
        guard let result else {
            message = L10n.text("Not found")
            focused = true
            return
        }
        if result.isFolder {
            if result.url.isFileURL {
                RecentFolderHistory.shared.record(result.url)
            }
            pane.navigate(to: result.url)
        } else {
            pane.navigate(to: FileReference(result.url).parentDirectory, selecting: result.url)
        }
        close()
    }

    /// Mounts the share; the popup stays open ("Connecting…") until macOS has finished or failed.
    private func connect(_ address: String) {
        guard !isBusy else { return }
        guard let url = URL(string: address), let connection = SavedConnection.from(url),
              let clean = SavedConnection.historyAddress(address) else {
            message = L10n.text("Use a supported address without a password or query.")
            return
        }
        if let saved = app.connections.items.first(where: {
            $0.kind == connection.kind && $0.address == connection.address && $0.kind != .s3
        }) {
            let pane = app.active
            recentServersRaw = remember(recentServersRaw, adding: clean)
            close()
            app.openConnection(saved, in: pane)
            return
        }
        if !connection.kind.usesSystemMount {
            let pane = app.active
            recentServersRaw = remember(recentServersRaw, adding: clean)
            close()
            app.showConnectionForm(connection, in: pane)
            return
        }
        guard app.connect(.address(url), in: app.active, fromGoTo: true) else {
            message = L10n.text("Another connection is in progress.")
            return
        }
        recentServersRaw = remember(recentServersRaw, adding: clean)
        waiting = true
    }

    private func run(_ action: Action) {
        switch action {
        case .path(let url): go(to: url)
        case .connect(let address): connect(address)
        case .savedConnection(let id):
            guard let connection = app.connections.item(id) else { return }
            let pane = app.active
            close()
            app.openConnection(connection, in: pane)
        }
    }

    private func submit() {
        guard !isBusy else { return }
        if let highlightedIndex, let row = row(at: highlightedIndex) {
            run(row.action)
            return
        }
        if showsHistory { message = L10n.text("Type a path or server address"); return }
        guard case .location(let exact) = input else {
            if let address = serverAddress { connect(address) } else { message = L10n.text("Add a server name") }
            return
        }
        let first = row(at: 0)
        if let first, case .savedConnection = first.action {
            run(first.action)
            return
        }
        let fallback: URL?
        if let first, case .path(let url) = first.action { fallback = url }
        else { fallback = nil }
        let needsSuggestions = directorySnapshot?.query != directoryQuery
            || directoryFilter.map { $0 != filteredSnapshot?.filter } == true
        let pendingQuery = needsSuggestions ? directoryQuery : nil
        go(to: exact, fallback: fallback, query: pendingQuery)
    }

    private func moveSelection(_ key: PaneNavigationKey) {
        guard !isBusy, let movement = key.selectionMovement(columns: 1, pageRows: pageRows) else { return }
        let count = shortcutRows.count + directorySuggestions.count
        if let position = movement.destination(from: highlightedIndex, count: count) {
            selection = Selection(index: position)
        }
    }

    private func complete() {
        let highlighted = highlightedIndex
        guard highlighted != nil || shortcutRows.count + directorySuggestions.count == 1,
              let completion = row(at: highlighted ?? 0)?.completion else { return }
        selection = nil
        insert(completion)
    }

    private func monitorKeys() {
        guard let window = NSApp.keyWindow else { return }
        let session = app.goToSession
        // Consume popup navigation before the window's menu shortcuts can route it to a pane.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window, app.showGoTo, app.goToSession == session,
                  let key = PaneNavigationKey(event) else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers == .command {
                switch key {
                case .left: moveSelection(.home)
                case .right: moveSelection(.end)
                case .up: moveSelection(.pageUp)
                case .down: moveSelection(.pageDown)
                default: return event
                }
                return nil
            }
            guard modifiers.isEmpty, focused, let editor = window.firstResponder as? NSTextView,
                  !editor.hasMarkedText() else { return event }
            switch key {
            case .up, .down:
                moveSelection(key)
            case .enter:
                if !event.isARepeat { submit() }
            default:
                return event
            }
            return nil
        }
    }

    // MARK: View

    private var returnHint: String {
        if case .server = input { return L10n.text("Connect") }
        if showsHistory { return L10n.text("Go or connect") }
        return L10n.text("Go")
    }

    /// Key cap, drawn like in the search popup.
    private func key(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11 * s))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.1)))
    }

    /// Puts the text of an example into the field, with the caret at the end.
    private func insert(_ value: String) {
        text = value
        focused = true
        placeCaretAtEnd()
    }

    private func placeCaretAtEnd() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            if app.showGoTo, focused, let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            }
        }
    }

    private func chip(_ label: String, insert value: String) -> some View {
        Button { insert(value) } label: {
            Text(label)
                .font(.system(size: 12 * s, design: .monospaced))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
        .help(L10n.format("Start with %@", "\(value)"))
    }

    private func suggestionList(shortcuts: [Row], entries: [Entry]) -> some View {
        let count = shortcuts.count + entries.count
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { position in
                        let row = row(at: position, shortcuts: shortcuts, entries: entries)
                        HStack(spacing: 12) {
                            Image(systemName: row.icon)
                                .foregroundStyle(row.tinted ? AnyShapeStyle(Color.crossbelt) : AnyShapeStyle(.secondary))
                                .frame(width: 20 * s)
                            Text(row.title).lineLimit(1)
                            Spacer(minLength: 12)
                            Text(row.kind).font(.system(size: 12 * s)).foregroundStyle(.secondary)
                        }
                        .font(.system(size: 14 * s))
                        .padding(.horizontal, 18)
                        .frame(height: rowHeight)
                        .background(RoundedRectangle(cornerRadius: 8)
                            .fill(position == highlightedIndex ? Color.crossbelt.opacity(0.14) : Color.clear))
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                        .onTapGesture { run(row.action) }
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(height: CGFloat(min(count, pageRows)) * rowHeight + 12)
            .onChange(of: selection) { _, selected in
                if let selected, selected.index < count { proxy.scrollTo(selected.index) }
            }
        }
        .id(text)
    }

    var body: some View {
        let shortcuts = shortcutRows
        let entries = directorySuggestions
        let query = directoryQuery
        let filter = directoryFilter
        let intent = pathIntent
        ZStack(alignment: .top) {
            Color.black.opacity(0.16)
                .ignoresSafeArea()
                .onTapGesture { app.dismissFileOverlay(\.showGoTo) }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: isServerInput ? "server.rack" : "folder").foregroundStyle(.secondary)
                    TextField(L10n.text("Path or server address"), text: $text)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16 * s))
                        .focused($focused)
                        .disabled(isBusy)
                        .onSubmit { submit() }
                        .onKeyPress(.tab) { complete(); return .handled }
                        .onChange(of: text) { _, _ in selection = nil; message = nil }
                    if !isBusy {
                        if showsHistory {
                            Text(L10n.text("esc"))
                                .font(.system(size: 11 * s))
                                .foregroundStyle(Color.primary.opacity(0.55))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
                        } else {
                            Button { text = ""; focused = true } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.text("Clear the field and show recent folders and servers"))
                        }
                    }
                    if isBusy {
                        ProgressView().controlSize(.small)
                        Text(waiting ? L10n.text("Connecting…") : L10n.text("Opening…")).font(.system(size: 12 * s)).foregroundStyle(.secondary)
                    } else if let message {
                        Text(message).font(.system(size: 12 * s)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18)
                .frame(height: 56 * s)
                if !isBusy, !shortcuts.isEmpty || !entries.isEmpty {
                    Divider()
                    if showsHistory {
                        Text(app.connections.items.isEmpty ? L10n.text("Recent") : L10n.text("Recent and Saved"))
                            .font(.system(size: 12 * s))
                            .foregroundStyle(Color.primary.opacity(0.45))
                            .padding(.horizontal, 18)
                            .padding(.top, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    suggestionList(shortcuts: shortcuts, entries: entries)
                }
                if !isBusy {
                    Divider()
                    VStack(alignment: .leading, spacing: 6 * s) {
                        HStack(spacing: 8) {
                            chip("/Volumes/", insert: "/Volumes/")
                            chip("~/", insert: "~/")
                            Text(L10n.text("open a folder"))
                        }
                        HStack(spacing: 8) {
                            chip("smb://", insert: "smb://")
                            chip("sftp://", insert: "sftp://")
                            chip("s3://", insert: "s3://")
                            chip("nfs://", insert: "nfs://")
                            chip("https://", insert: "https://")
                            Text(L10n.text("connect to a server"))
                        }
                    }
                    .font(.system(size: 12 * s))
                    .foregroundStyle(Color.primary.opacity(0.55))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10 * s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack(spacing: 18) {
                    if isBusy {
                        HStack(spacing: 6) { key("esc"); Text(L10n.text("Close")) }
                    } else {
                        HStack(spacing: 6) { key("↩"); Text(returnHint) }
                        if !isServerInput { HStack(spacing: 6) { key("tab"); Text(L10n.text("Complete")) } }
                        HStack(spacing: 6) { key("esc"); Text(L10n.text("Close")) }
                    }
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
        .task(id: query) { if let query { await loadSuggestions(for: query) } }
        .task(id: filter) { if let filter { await filterSuggestions(filter) } }
        .task(id: intent) { if let intent { await resolve(intent) } }
        .onAppear {
            monitorKeys()
            let prefill = app.goToPrefill
            app.goToPrefill = nil
            let folder = app.active.fileDirectory.map { displayPath($0, isFolder: true) }
            text = prefill ?? folder ?? ""
            // Let the menu key equivalent finish dispatching before focusing the new field.
            DispatchQueue.main.async {
                guard app.showGoTo else { return }
                focused = true
                if prefill != nil {
                    // The caret goes after "smb://" instead of the whole text being selected.
                    placeCaretAtEnd()
                }
            }
            withAnimation(.easeOut(duration: 0.16)) { appeared = true }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }
}
