import SwiftUI
import CryptoKit

nonisolated struct DuplicateFile: Identifiable, Sendable {
    let item: FileMutationItem
    let folder: String
    let date: Date
    var id: URL { item.url }
}

nonisolated struct DuplicateGroup: Identifiable, Sendable {
    let id = UUID()
    let size: Int64
    var files: [DuplicateFile]
    var reclaimable: Int64 { size * Int64(files.count - 1) }
}

nonisolated extension FolderAnalysis {
    @concurrent
    static func duplicates(in root: URL, scope: FolderScanScope) async throws -> [DuplicateGroup] {
        let entries = try scan(root, scope: scope, tolerateErrors: true)
        let bySize = Dictionary(grouping: entries.filter { $0.value.size > 0 }, by: { $0.value.size })
        var groups: [DuplicateGroup] = []
        for (size, entries) in bySize where entries.count > 1 {
            var matches: [Data: [DuplicateFile]] = [:]
            for (path, entry) in entries {
                try Task.checkCancellation()
                do {
                    let item = try FileMutationItem(exporting: entry.url)
                    let url = URL(fileURLWithPath: entry.url.path)
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                    guard values.isRegularFile == true, values.fileSize.map(Int64.init) == size,
                          values.contentModificationDate == entry.date else { continue }
                    let digest = try duplicateDigest(at: url)
                    try item.verify()
                    matches[digest, default: []].append(DuplicateFile(
                        item: item, folder: (path as NSString).deletingLastPathComponent, date: entry.date
                    ))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    continue
                }
            }
            for files in matches.values where files.count > 1 {
                groups.append(DuplicateGroup(size: size, files: files.sorted {
                    $0.id.path.localizedStandardCompare($1.id.path) == .orderedAscending
                }))
            }
        }
        return groups.sorted {
            if $0.reclaimable != $1.reclaimable { return $0.reclaimable > $1.reclaimable }
            return $0.files[0].id.path.localizedStandardCompare($1.files[0].id.path) == .orderedAscending
        }
    }

    private static func duplicateDigest(at url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        return Data(digest.finalize())
    }
}

@Observable
final class DuplicateSearch {
    private static var trashInProgress = false

    let pane: PaneModel
    let root: URL
    var scope = FolderScanScope()
    var loadedScope: FolderScanScope?
    var error: String?
    var groups: [DuplicateGroup] = []
    private var markOrder: [URL: Int] = [:]
    private var lastMark = 0
    var marked: Dictionary<URL, Int>.Keys { markOrder.keys }
    var isMovingToTrash = false
    var isScanning: Bool { loadedScope != scope }

    init(pane: PaneModel, root: URL) {
        self.pane = pane
        self.root = root
    }

    var markedSize: Int64 {
        groups.reduce(0) { total, group in
            total + group.size * Int64(group.files.filter { marked.contains($0.id) }.count)
        }
    }

    func mark(_ file: DuplicateFile, in group: DuplicateGroup) {
        guard !isScanning, !isMovingToTrash, markOrder[file.id] == nil else { return }
        if group.files.allSatisfy({ $0.id == file.id || markOrder[$0.id] != nil }) {
            let latest = group.files.max { (markOrder[$0.id] ?? 0) < (markOrder[$1.id] ?? 0) }
            guard let latest, markOrder.removeValue(forKey: latest.id) != nil else { return }
        }
        lastMark += 1
        markOrder[file.id] = lastMark
    }

    func keep(_ file: DuplicateFile) {
        guard !isScanning, !isMovingToTrash else { return }
        markOrder.removeValue(forKey: file.id)
    }

    func load(scope: FolderScanScope) async {
        loadedScope = nil
        error = nil
        markOrder.removeAll()
        lastMark = 0
        do {
            let results = try await FolderAnalysis.duplicates(in: root, scope: scope)
            guard !Task.isCancelled, self.scope == scope else { return }
            groups = results
        } catch {
            guard !Task.isCancelled, self.scope == scope else { return }
            groups = []
            self.error = error.localizedDescription
        }
        loadedScope = scope
    }

    func moveMarkedToTrash(using app: AppModel) {
        guard !isScanning, !isMovingToTrash, !marked.isEmpty else { return }
        // Two windows may show overlapping groups and choose different copies to keep.
        guard !Self.trashInProgress else {
            app.alert = L10n.text("Another duplicate removal is in progress.")
            return
        }
        var plan: [URL: DuplicateRemoval] = [:]
        for group in groups {
            let keepers = group.files.filter { !marked.contains($0.id) }.map(\.item)
            guard !keepers.isEmpty else { continue }
            for file in group.files where marked.contains(file.id) {
                plan[file.id] = DuplicateRemoval(item: file.item, keepers: keepers)
            }
        }
        guard !plan.isEmpty else { return }
        let removals = plan
        Self.trashInProgress = true
        isMovingToTrash = true
        app.enqueueTrash(Set(removals.keys), in: pane, verifiedItem: { url in
            guard let removal = removals[url] else { throw CocoaError(.fileReadNoSuchFile) }
            return try removal.verify()
        }, completion: { [weak self] removed in
            DuplicateSearch.trashInProgress = false
            guard let self else { return }
            for url in removed { self.markOrder.removeValue(forKey: url) }
            self.groups = self.groups.compactMap { group in
                var remaining = group
                remaining.files.removeAll { removed.contains($0.id) }
                return remaining.files.count > 1 ? remaining : nil
            }
            self.groups.sort { $0.reclaimable > $1.reclaimable }
            self.isMovingToTrash = false
        })
    }
}

private nonisolated struct DuplicateRemoval: Sendable {
    let item: FileMutationItem
    let keepers: [FileMutationItem]

    func verify() throws -> FileMutationItem {
        guard keepers.contains(where: { (try? $0.verify()) != nil }) else {
            throw NSError(domain: "Crossbelt.DuplicateSearch", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L10n.text("No unchanged copy remains in this group.")
            ])
        }
        try item.verify()
        return item
    }
}

extension AppModel {
    func findDuplicates() {
        guard let root = active.fileDirectory, root.isFileURL else { return }
        duplicateSearch = DuplicateSearch(pane: active, root: root)
    }
}

struct DuplicateSearchPanel: View {
    let app: AppModel
    @Bindable var search: DuplicateSearch
    @Environment(\.closePanel) private var close
    @AppStorage("textSize") private var textSize = 1
    @State private var confirmsTrash = false
    private var scale: CGFloat { UIScale.value(textSize) }

    private var folderHeader: some View {
        HStack(spacing: 9 * scale) {
            Image(systemName: "folder.fill")
                .font(.system(size: 21 * scale))
                .foregroundStyle(Color.crossbelt)
                .accessibilityHidden(true)
            FilePathText(url: search.root, lines: 1)
            Spacer(minLength: 4 * scale)
            Toggle(L10n.text("Subfolders"), isOn: $search.scope.includesSubfolders)
            Toggle(L10n.text("Hidden files"), isOn: $search.scope.includesHidden)
        }
        .padding(9 * scale)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7 * scale))
        .disabled(search.isMovingToTrash)
    }

    private func columns(_ file: some View, _ folder: some View,
                         _ modified: some View, _ action: some View) -> some View {
        HStack(spacing: 10 * scale) {
            file.frame(maxWidth: .infinity, alignment: .leading)
            folder.frame(maxWidth: .infinity, alignment: .leading)
            modified.frame(width: 105 * scale, alignment: .trailing)
            action.frame(width: 66 * scale)
        }
        .lineLimit(1)
        .padding(.horizontal, 9 * scale)
    }

    private func row(_ file: DuplicateFile, group: DuplicateGroup) -> some View {
        columns(
            Text(file.id.lastPathComponent).truncationMode(.middle).help(file.id.lastPathComponent),
            Text(file.folder.isEmpty ? "—" : file.folder).truncationMode(.middle)
                .foregroundStyle(.secondary).help(file.id.deletingLastPathComponent().path),
            Text(file.date.formatted(.dateTime.day().month(.abbreviated).year())).foregroundStyle(.secondary),
            action(for: file, in: group)
        )
        .padding(.vertical, 3 * scale)
        .contextMenu {
            Button(L10n.text("Show in Folder")) {
                search.pane.navigate(to: file.id.deletingLastPathComponent(), selecting: file.id)
                app.activate(search.pane)
                close()
            }
        }
    }

    private func action(for file: DuplicateFile, in group: DuplicateGroup) -> some View {
        let isMarked = search.marked.contains(file.id)
        let title = L10n.text(isMarked ? "Keep Copy" : "Mark for Trash")
        return Button {
            if isMarked { search.keep(file) }
            else { search.mark(file, in: group) }
        } label: {
            Image(systemName: isMarked ? "trash" : "minus")
                .frame(width: 27 * scale, height: 23 * scale)
                .foregroundStyle(isMarked ? Color.red : Color.primary)
                .background(isMarked ? Color.red.opacity(0.18) : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 4 * scale))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isMarked ? .isSelected : [])
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var results: some View {
        ScrollView {
            if search.isScanning {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L10n.text("Scanning…")) }
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24 * scale)
            } else if search.groups.isEmpty {
                Text(search.error ?? L10n.format("No duplicate files found in %@.", search.root.lastPathComponent))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24 * scale)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(search.groups) { group in
                        Text(L10n.format("%@ · %@ · %@ copies", group.files[0].id.lastPathComponent,
                                         size(group.size), String(group.files.count)))
                            .fontWeight(.semibold)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(9 * scale)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.04))
                        ForEach(group.files) { file in
                            row(file, group: group)
                            Divider()
                        }
                    }
                }
                .disabled(search.isMovingToTrash)
            }
        }
        .frame(height: 320 * scale)
    }

    var body: some View {
        let scope = search.scope
        VStack(alignment: .leading, spacing: 12 * scale) {
            Text(L10n.text("Find Duplicates")).font(.system(size: 22 * scale))
            folderHeader
            columns(Text(L10n.text("Name")), Text(L10n.text("Folder")),
                    Text(L10n.text("Modified")), Text(L10n.text("Action")))
                .font(.system(size: 11 * scale, weight: .medium))
                .foregroundStyle(.secondary)
            Divider()
            results
            HStack(spacing: 12 * scale) {
                if !search.isScanning && search.error == nil {
                    VStack(alignment: .leading, spacing: 3 * scale) {
                        Text(L10n.format("Duplicate groups: %lld", Int64(search.groups.count)))
                        Text(L10n.format("Marked: %lld · Up to %@ to free", Int64(search.marked.count), size(search.markedSize)))
                    }
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.text("Done")) { close() }
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Move to Trash")) { confirmsTrash = true }
                    .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
                    .disabled(search.marked.isEmpty || search.isScanning || search.isMovingToTrash)
            }
        }
        .font(.system(size: 13 * scale))
        .padding(24 * scale)
        .frame(width: 820 * scale)
        .task(id: scope) {
            if search.loadedScope != scope { await search.load(scope: scope) }
        }
        .disabled(confirmsTrash)
        .floatingPanel(isPresented: $confirmsTrash) {
            CrossbeltDialog(title: L10n.text("Move marked copies to Trash?"), confirmTitle: L10n.text("Move to Trash"),
                          kind: .destructive, confirm: {
                confirmsTrash = false
                search.moveMarkedToTrash(using: app)
            }) {
                Text(L10n.format("Files to move to Trash: %@", String(search.marked.count)))
            }
        }
    }
}
