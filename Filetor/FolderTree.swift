import SwiftUI
import Observation

/// The subfolders of the folder a pane shows now, for the sidebar's folder tree.
struct FolderList: Equatable {
    var parent: URL
    var folders: [URL]
}

/// Data for the sidebar's folder tree: which folders are open and the subfolders read so far.
@Observable
final class FolderTree {
    struct Row: Identifiable {
        let url: URL
        let level: Int
        let open: Bool
        let expandable: Bool
        var id: URL { url }
    }

    let root = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    private(set) var expanded: Set<URL> = []
    /// Subfolders read so far, sorted by name. A folder that is not in here has not been read yet.
    private(set) var children: [URL: [URL]] = [:]
    @ObservationIgnored private var loading: Set<URL> = []

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: "folderTreeExpanded") {
            expanded = Set(saved.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL })
        } else {
            expanded = [root]
        }
    }

    /// The rows to show, from the home folder down through the open folders.
    func rows() -> [Row] {
        var out: [Row] = []
        func add(_ url: URL, _ level: Int) {
            let open = expanded.contains(url)
            let kids = children[url]
            out.append(Row(url: url, level: level, open: open, expandable: kids?.isEmpty != true))
            if open, let kids { for k in kids { add(k, level + 1) } }
        }
        add(root, 0)
        return out
    }

    func toggle(_ url: URL, showHidden: Bool) {
        if expanded.contains(url) {
            expanded.remove(url)
        } else {
            expanded.insert(url)
            load(url, showHidden: showHidden)
        }
        save()
    }

    /// Opens the folders above `url`, so that it shows in the tree. A folder outside the home folder is not in the tree.
    func reveal(_ url: URL, showHidden: Bool) {
        let target = url.standardizedFileURL
        guard target.path == root.path || target.path.hasPrefix(root.path + "/") else { return }
        var open: [URL] = []
        var parent = target.deletingLastPathComponent().standardizedFileURL
        while parent.path.hasPrefix(root.path) {
            open.append(parent)
            if parent.path == root.path { break }
            parent = parent.deletingLastPathComponent().standardizedFileURL
        }
        for u in open {
            expanded.insert(u)
            if children[u] == nil { load(u, showHidden: showHidden) }
        }
        if target.path == root.path, children[target] == nil { load(target, showHidden: showHidden) }
        save()
    }

    /// Reads every open folder that has not been read yet, so an open folder never shows empty.
    func loadOpen(showHidden: Bool) {
        for u in expanded where children[u] == nil { load(u, showHidden: showHidden) }
    }

    /// The subfolders of the folder a pane has just read, so the tree needs no read of its own for it.
    func setChildren(_ list: FolderList) {
        children[list.parent.standardizedFileURL] = list.folders
            .map(\.standardizedFileURL)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Forgets what was read (after "Show hidden files" changed) and reads the open folders again.
    func reloadAll(showHidden: Bool) {
        children = [:]
        for u in expanded { load(u, showHidden: showHidden) }
    }

    /// Reads one folder's subfolders off the main thread: on a network disk this can take a while.
    private func load(_ url: URL, showHidden: Bool) {
        guard !loading.contains(url) else { return }
        loading.insert(url)
        Task { [weak self] in
            let folders = await Task.detached(priority: .userInitiated) { Self.readFolders(url, showHidden: showHidden) }.value
            guard let self else { return }
            self.loading.remove(url)
            self.children[url] = folders ?? []
        }
    }

    nonisolated private static func readFolders(_ dir: URL, showHidden: Bool) -> [URL]? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: showHidden ? [] : [.skipsHiddenFiles]
        ) else { return nil }
        return urls
            .filter {
                let v = try? $0.resourceValues(forKeys: Set(keys))
                return (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
            }
            .map(\.standardizedFileURL)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func save() {
        UserDefaults.standard.set(expanded.map(\.path).sorted(), forKey: "folderTreeExpanded")
    }
}
