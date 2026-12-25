import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

nonisolated struct PreviewEntry: Identifiable, Sendable {
    /// Full path of a folder item, or the path inside the archive.
    let path: String
    let name: String
    let isDirectory: Bool
    let size: Int64?
    let date: Date?
    let depth: Int
    var id: String { path }
}

nonisolated enum ArchiveKind {
    static func isArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["zip", "tar", "tgz", "tbz", "tbz2", "txz", "7z", "rar"].contains(ext) { return true }
        if ["gz", "bz2", "xz"].contains(ext) { return url.deletingPathExtension().pathExtension.lowercased() == "tar" }
        return false
    }
}

// MARK: - Folder listing

nonisolated enum FolderPreview {
    static func list(_ url: URL) -> [PreviewEntry]? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        let items = urls.map { u -> PreviewEntry in
            let v = try? u.resourceValues(forKeys: Set(keys))
            let dir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
            return PreviewEntry(path: u.path, name: u.lastPathComponent, isDirectory: dir,
                                size: dir ? nil : Int64(v?.fileSize ?? 0), date: v?.contentModificationDate, depth: 0)
        }
        return items.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

// MARK: - Archive listing (read only, nothing is extracted)

nonisolated enum ArchiveListing {
    struct Result { let entries: [PreviewEntry]; let files: Int; let unpacked: Int64; let truncated: Bool }

    static let rowLimit = 5000

    static func list(_ url: URL, backend: any ArchiveBackend) -> Result? {
        guard let index = try? backend.index(at: url) else { return nil }
        var folderSizes: [[String]: Int64] = [:]
        var files = 0
        for entry in index.entries.values where !entry.isDirectory && entry.path.first != "__MACOSX" {
            files += 1
            for depth in 0..<entry.path.count {
                let folder = Array(entry.path.prefix(depth))
                let (size, overflow) = folderSizes[folder, default: 0].addingReportingOverflow(entry.size)
                folderSizes[folder] = overflow ? .max : size
            }
        }

        func children(of path: [String]) -> [ArchiveEntry] {
            (index.children[path] ?? []).filter { $0.path.first != "__MACOSX" }.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return ($0.path.last ?? "").localizedStandardCompare($1.path.last ?? "") == .orderedAscending
            }
        }

        var rows: [PreviewEntry] = []
        var pending = Array(children(of: []).reversed())
        while rows.count < rowLimit, let entry = pending.popLast() {
            guard let name = entry.path.last else { continue }
            rows.append(PreviewEntry(path: entry.path.joined(separator: "/"), name: name,
                                     isDirectory: entry.isDirectory, size: entry.isDirectory ? folderSizes[entry.path, default: 0] : entry.size,
                                     date: entry.modified, depth: entry.path.count - 1))
            if entry.isDirectory { pending.append(contentsOf: children(of: entry.path).reversed()) }
        }
        return Result(entries: rows, files: files, unpacked: folderSizes[[], default: 0], truncated: !pending.isEmpty)
    }
}

// MARK: - Panel

struct SpacePreviewPanel: View {
    let app: AppModel
    let url: URL
    @Environment(\.closePanel) private var close
    @AppStorage("textSize") private var textSize = 1
    @State private var folder: URL
    @State private var history: [URL] = []
    @State private var entries: [PreviewEntry] = []
    @State private var loading = true
    @State private var failed = false
    @State private var truncated = false
    @State private var files = 0
    @State private var unpacked: Int64 = 0
    @State private var selected: String?
    @State private var expanded: Set<String> = []

    init(app: AppModel, url: URL) {
        self.app = app
        self.url = url
        _folder = State(initialValue: url)
    }

    private var s: CGFloat { UIScale.value(textSize) }
    private var isArchive: Bool { ArchiveKind.isArchive(url) }

    private var visible: [PreviewEntry] {
        guard isArchive else { return entries }
        return entries.filter { e in
            let comps = e.path.split(separator: "/")
            var prefix = ""
            for c in comps.dropLast() {
                prefix = prefix.isEmpty ? String(c) : prefix + "/" + c
                if !expanded.contains(prefix) { return false }
            }
            return true
        }
    }

    private var title: String { isArchive ? url.lastPathComponent : folder.lastPathComponent }

    private var summary: String {
        if loading { return L10n.text("Reading…") }
        if failed { return isArchive ? L10n.text("This archive could not be read.") : L10n.text("This folder could not be read.") }
        if isArchive {
            let unp = ByteCountFormatter.string(fromByteCount: unpacked, countStyle: .file)
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let zipped = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            return L10n.format("%@ files, %@ unpacked, %@ packed", "\(files)", "\(unp)", "\(zipped)") + (truncated ? L10n.format(". Showing the first %@ entries", "\(ArchiveListing.rowLimit)") : "")
        }
        return "\(entries.count) \(entries.count == 1 ? "item" : "items")"
    }

    private func load() async {
        loading = true
        failed = false
        let target = folder
        let archive = isArchive
        if archive {
            let r = await Task.detached(priority: .userInitiated) { [url, backend = app.archiveBackend] in
                ArchiveListing.list(url, backend: backend)
            }.value
            if let r {
                entries = r.entries; files = r.files; unpacked = r.unpacked; truncated = r.truncated
                expanded = r.entries.count <= 300 ? Set(r.entries.filter(\.isDirectory).map(\.path)) : []
            } else { entries = []; failed = true }
        } else {
            let r = await Task.detached(priority: .userInitiated) { FolderPreview.list(target) }.value
            if let r { entries = r } else { entries = []; failed = true }
        }
        selected = nil
        loading = false
    }

    private func activate(_ e: PreviewEntry) {
        if isArchive {
            if e.isDirectory { if expanded.contains(e.path) { expanded.remove(e.path) } else { expanded.insert(e.path) } }
        } else if e.isDirectory {
            history.append(folder)
            folder = URL(fileURLWithPath: e.path)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: e.path))
        }
    }

    private func icon(_ e: PreviewEntry) -> NSImage {
        if !isArchive { return ThemedFolderIcon.icon(forFile: URL(fileURLWithPath: e.path), side: 18 * s) }
        if e.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
        let ext = (e.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if !isArchive && !history.isEmpty {
                    Button { folder = history.removeLast() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 13 * s, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.crossbelt)
                    .help(L10n.text("Back"))
                }
                Image(nsImage: isArchive ? NSWorkspace.shared.icon(forFile: url.path) : ThemedFolderIcon.icon(forFile: folder, side: 28 * s))
                    .resizable().frame(width: 28 * s, height: 28 * s)
                Text(title).font(.system(size: 20 * s, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if isArchive {
                    Text(L10n.text("Read only"))
                        .font(.system(size: 11.5 * s))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.18)))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                FilePathText(url: isArchive ? url : folder, lines: 1)
                Text(summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if !entries.isEmpty {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text(L10n.text("Name")).frame(maxWidth: .infinity, alignment: .leading)
                        Text(L10n.text("Date Modified")).frame(width: 120 * s, alignment: .leading)
                        Text(L10n.text("Size")).frame(width: 80 * s, alignment: .trailing)
                    }
                    .font(.system(size: 12 * s, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(visible) { e in
                                row(e)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: 300 * s)
                }
            }
            HStack {
                Text(isArchive ? L10n.text("Space or Esc closes.") : L10n.text("Double-click opens an item. Space or Esc closes."))
                    .font(.system(size: 12 * s)).foregroundStyle(.tertiary)
                Spacer()
                if !isArchive {
                    Button(L10n.text("Open Folder")) { app.active.navigate(to: folder); close() }
                        .buttonStyle(PathsButtonStyle(scale: s))
                }
                Button(L10n.text("Done")) { close() }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .background { Button("") { close() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0) }
                    .background { Button("") { close() }.keyboardShortcut(.space, modifiers: []).opacity(0).frame(width: 0, height: 0) }
            }
        }
        .font(.system(size: 13 * s))
        .padding(.horizontal, 26).padding(.top, 24).padding(.bottom, 20)
        .frame(width: 640 * s)
        .task(id: folder) { await load() }
    }

    private func row(_ e: PreviewEntry) -> some View {
        let on = selected == e.path
        return HStack(spacing: 10) {
            HStack(spacing: 7) {
                if isArchive {
                    Group {
                        if e.isDirectory {
                            Image(systemName: expanded.contains(e.path) ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9 * s, weight: .semibold))
                        } else { Color.clear }
                    }
                    .frame(width: 10 * s)
                }
                Image(nsImage: icon(e)).resizable().frame(width: 17 * s, height: 17 * s)
                Text(e.name).lineLimit(1).truncationMode(.middle)
            }
            .padding(.leading, CGFloat(e.depth) * 18 * s)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(e.date?.formatted(date: .abbreviated, time: .omitted) ?? "")
                .foregroundStyle(on ? Color.white.opacity(0.85) : Color.secondary)
                .frame(width: 120 * s, alignment: .leading)
            Text(e.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
                .frame(width: 80 * s, alignment: .trailing)
        }
        .font(.system(size: 12.5 * s))
        .foregroundStyle(on ? Color.white : Color.primary)
        .padding(.vertical, 5 * s)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.crossbelt : Color.clear))
        .contentShape(Rectangle())
        .help(e.path)
        .onTapGesture(count: 2) { activate(e) }
        .onTapGesture { selected = e.path }
    }
}
