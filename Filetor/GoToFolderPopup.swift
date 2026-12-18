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
            self = .location(URL(filePath: (path as NSString).expandingTildeInPath,
                                 directoryHint: path.hasSuffix("/") ? .isDirectory : .notDirectory))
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

/// One popup for ⇧⌘G and Connect to Server: a path opens a folder (or a file's folder with the file selected),
/// an address such as smb://server/share connects to the server.
struct GoToFolderPopup: View {
    let app: AppModel
    @State private var text = ""
    @State private var initialText = ""
    @State private var index = 0
    @State private var message: String?
    @State private var waiting = false
    @State private var pathIntent: PathIntent?
    @State private var directorySnapshot: (query: DirectoryQuery, entries: [Entry])?
    @FocusState private var focused: Bool
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("recentServers") private var recentServersRaw = ""
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var s: CGFloat { UIScale.value(textSize) }
    private var isBusy: Bool { waiting || pathIntent != nil }

    private enum Action {
        case folder(URL)
        case connect(String)
        case savedConnection(UUID)
    }

    private struct Row: Identifiable {
        let id: String
        let icon: String
        let tinted: Bool
        let title: String
        let kind: String
        let action: Action
        /// Text that Tab puts in the field.
        let completion: String?
    }

    nonisolated private struct Entry: Sendable {
        let url: URL
        let isFolder: Bool
    }

    nonisolated private struct DirectoryQuery: Hashable, Sendable {
        let directory: URL
        let showHidden: Bool
    }

    nonisolated private struct PathIntent: Hashable, Sendable {
        let url: URL
        let fallback: URL?
        let query: DirectoryQuery?
        let prefix: String
        let index: Int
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

    /// Nothing typed yet: the recent list and the guide are shown.
    private var untouched: Bool { text == initialText || trimmed.isEmpty }

    /// Folder being typed in, and the start of the name after the last slash.
    private var split: (dir: URL, prefix: String) {
        guard let url = input.location else { return (app.active.currentURL, "") }
        if url.hasDirectoryPath { return (url, "") }
        return (FileReference(url).parentDirectory, url.lastPathComponent)
    }

    private var directoryQuery: DirectoryQuery? {
        guard input.location != nil, !untouched else { return nil }
        let (directory, prefix) = split
        return DirectoryQuery(directory: directory, showHidden: prefix.hasPrefix("."))
    }

    nonisolated private static func readDirectory(_ query: DirectoryQuery, using fileSystems: FileSystems) async -> [Entry] {
        guard let listing = try? await fileSystems.list(query.directory, hidden: query.showHidden),
              listing.error == nil, !Task.isCancelled else { return [] }
        let entries = listing.items.map { Entry(url: $0.url, isFolder: $0.isDirectory) }
        return entries.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.url.lastPathComponent.lowercased() < $1.url.lastPathComponent.lowercased()
        }
    }

    nonisolated private static func suggestions(in entries: [Entry], prefix: String) -> [Entry] {
        Array(entries.lazy.filter {
            prefix.isEmpty || $0.url.lastPathComponent.range(of: prefix, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }.prefix(8))
    }

    private func loadSuggestions(for query: DirectoryQuery) async {
        if directorySnapshot?.query == query { return }
        let worker = Task.detached(priority: .userInitiated) { [fileSystems = app.fileSystems] in
            await Self.readDirectory(query, using: fileSystems)
        }
        let entries = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, app.showGoTo, directoryQuery == query else { return }
        directorySnapshot = (query, entries)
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
        Row(id: "server:" + address, icon: "desktopcomputer", tinted: true, title: serverTitle(address),
            kind: "Server", action: .connect(address), completion: address)
    }

    private func savedRow(_ connection: SavedConnection) -> Row {
        Row(id: "saved-connection:" + connection.id.uuidString, icon: connection.kind.icon, tinted: true,
            title: connection.title, kind: connection.kind.title, action: .savedConnection(connection.id), completion: nil)
    }

    // MARK: Rows

    private var rows: [Row] {
        if case .server = input {
            var out: [Row] = []
            if let address = serverAddress {
                out.append(Row(id: "connect:" + address, icon: "link", tinted: true, title: "Connect to \(serverTitle(address))",
                               kind: "Server", action: .connect(address), completion: nil))
            }
            let q = trimmed.lowercased()
            for r in recentServers where r != serverAddress && r.lowercased().contains(q) {
                out.append(serverRow(r))
                if out.count >= 4 { break }
            }
            return out
        }
        if untouched {
            if !trimmed.isEmpty && input.location?.isFileURL == false { return [] }
            var out: [Row] = []
            for p in recentFolders.prefix(3) {
                let url = URL(filePath: p, directoryHint: .isDirectory)
                out.append(Row(id: "folder:" + p, icon: "folder.fill", tinted: true, title: abbreviated(p), kind: "Folder",
                               action: .folder(url), completion: abbreviated(p) + "/"))
            }
            for r in recentServers.prefix(3) { out.append(serverRow(r)) }
            out += app.connections.items.prefix(3).map(savedRow)
            return out
        }
        let matches = trimmed.contains("/") ? [] : app.connections.items.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
        }.prefix(3).map(savedRow)
        guard let directorySnapshot, directorySnapshot.query == directoryQuery else { return matches }
        return matches + Self.suggestions(in: directorySnapshot.entries, prefix: split.prefix).map { e in
            Row(id: "entry:" + e.url.absoluteString, icon: e.isFolder ? "folder.fill" : "doc", tinted: e.isFolder,
                title: e.url.lastPathComponent, kind: e.isFolder ? "Folder" : "File",
                action: .folder(e.url), completion: displayPath(e.url, isFolder: e.isFolder))
        }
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
        pathIntent = PathIntent(url: url, fallback: fallback, query: query, prefix: split.prefix, index: index,
                                session: app.goToSession, paneID: pane.id, generation: pane.navigationGeneration)
    }

    private func resolve(_ intent: PathIntent) async {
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
                let matches = Self.suggestions(in: await Self.readDirectory(query, using: fileSystems), prefix: intent.prefix)
                if matches.indices.contains(intent.index) { return matches[intent.index] }
            }
            return nil
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, pathIntent == intent, app.showGoTo, app.goToSession == intent.session else { return }
        pathIntent = nil
        let pane = app.active
        guard pane.id == intent.paneID, pane.navigationGeneration == intent.generation else { return }
        guard let result else {
            message = "Not found"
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
            message = "Use a supported address without a password or query."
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
            message = "Another connection is in progress."
            return
        }
        recentServersRaw = remember(recentServersRaw, adding: clean)
        waiting = true
    }

    private func run(_ action: Action) {
        switch action {
        case .folder(let url): go(to: url)
        case .connect(let address): connect(address)
        case .savedConnection(let id):
            guard let connection = app.connections.item(id) else { return }
            let pane = app.active
            close()
            app.openConnection(connection, in: pane)
        }
    }

    private func submit(_ list: [Row]) {
        if isBusy { return }
        guard case .location(let exact) = input else {
            if let address = serverAddress { connect(address) } else { message = "Add a server name" }
            return
        }
        if list.indices.contains(index), case .savedConnection = list[index].action {
            run(list[index].action)
            return
        }
        if trimmed.isEmpty && !untouched { message = "Type a path or server address"; return }
        if untouched {
            if list.indices.contains(index) { run(list[index].action) } else { go(to: exact) }
            return
        }
        let fallback: URL?
        if list.indices.contains(index), case .folder(let url) = list[index].action { fallback = url }
        else { fallback = nil }
        let pendingQuery = directorySnapshot?.query != directoryQuery ? directoryQuery : nil
        go(to: exact, fallback: fallback, query: pendingQuery)
    }

    private func complete(_ list: [Row]) {
        guard list.indices.contains(index), let completion = list[index].completion else { return }
        text = completion
        index = 0
    }

    // MARK: View

    private var returnHint: String {
        if case .server = input { return "Connect" }
        if untouched { return "Go or connect" }
        return "Go"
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
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                editor.setSelectedRange(NSRange(location: editor.string.count, length: 0))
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
        .help("Start with \(value)")
    }

    var body: some View {
        let list = rows
        let query = directoryQuery
        let intent = pathIntent
        ZStack(alignment: .top) {
            Color.black.opacity(0.16)
                .ignoresSafeArea()
                .onTapGesture { app.dismissFileOverlay(\.showGoTo) }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: isServerInput ? "server.rack" : "folder").foregroundStyle(.secondary)
                    TextField("Path or server address", text: $text)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16 * s))
                        .focused($focused)
                        .disabled(isBusy)
                        .onSubmit { submit(list) }
                        .onKeyPress(.tab) { complete(list); return .handled }
                        .onKeyPress(.downArrow) { index = min(index + 1, max(list.count - 1, 0)); return .handled }
                        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                        .onChange(of: text) { _, _ in index = 0; message = nil }
                    if !isBusy {
                        if untouched {
                            Text("esc")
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
                            .help("Clear the field and show recent folders and servers")
                        }
                    }
                    if isBusy {
                        ProgressView().controlSize(.small)
                        Text(waiting ? "Connecting…" : "Opening…").font(.system(size: 12 * s)).foregroundStyle(.secondary)
                    } else if let message {
                        Text(message).font(.system(size: 12 * s)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18)
                .frame(height: 56 * s)
                if !isBusy, !list.isEmpty {
                    Divider()
                    if untouched {
                        Text(app.connections.items.isEmpty ? "Recent" : "Recent and Saved")
                            .font(.system(size: 12 * s))
                            .foregroundStyle(Color.primary.opacity(0.45))
                            .padding(.horizontal, 18)
                            .padding(.top, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, row in
                            HStack(spacing: 12) {
                                Image(systemName: row.icon)
                                    .foregroundStyle(row.tinted ? AnyShapeStyle(Color.filetor) : AnyShapeStyle(.secondary))
                                    .frame(width: 20 * s)
                                Text(row.title).lineLimit(1)
                                Spacer(minLength: 12)
                                Text(row.kind).font(.system(size: 12 * s)).foregroundStyle(.secondary)
                            }
                            .font(.system(size: 14 * s))
                            .padding(.horizontal, 18)
                            .frame(height: 38 * s)
                            .background(RoundedRectangle(cornerRadius: 8).fill(i == index ? Color.filetor.opacity(0.14) : Color.clear))
                            .padding(.horizontal, 8)
                            .contentShape(Rectangle())
                            .onTapGesture { run(row.action) }
                        }
                    }
                    .padding(.vertical, 6)
                }
                if !isBusy {
                    Divider()
                    VStack(alignment: .leading, spacing: 6 * s) {
                        HStack(spacing: 8) {
                            chip("/Volumes/", insert: "/Volumes/")
                            chip("~/", insert: "~/")
                            Text("open a folder")
                        }
                        HStack(spacing: 8) {
                            chip("smb://", insert: "smb://")
                            Text("connects to a server, for example smb://nas.local/media")
                        }
                        HStack(spacing: 8) {
                            chip("sftp://", insert: "sftp://")
                            chip("s3://", insert: "s3://")
                            chip("nfs://", insert: "nfs://")
                            chip("https://", insert: "https://")
                            Spacer()
                            Button("New Connection…") {
                                let pane = app.active
                                close()
                                app.showConnectionForm(in: pane)
                            }
                            .buttonStyle(.link)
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
                        HStack(spacing: 6) { key("esc"); Text("Close") }
                    } else {
                        HStack(spacing: 6) { key("↩"); Text(returnHint) }
                        if !isServerInput { HStack(spacing: 6) { key("tab"); Text("Complete") } }
                        HStack(spacing: 6) { key("esc"); Text("Close") }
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
        .task(id: intent) { if let intent { await resolve(intent) } }
        .onAppear {
            let prefill = app.goToPrefill
            app.goToPrefill = nil
            let folder = app.active.fileDirectory.map { displayPath($0, isFolder: true) }
            initialText = prefill ?? folder ?? ""
            text = initialText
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
    }
}
