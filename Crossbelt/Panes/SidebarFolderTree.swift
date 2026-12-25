import Foundation
import Observation

@Observable
final class SidebarFolderTree {
    static let visibilityKey = "showFolderTree"

    struct Row: Identifiable {
        let url: URL
        let depth: Int
        let isExpanded: Bool
        let isExpandable: Bool
        let needsListing: Bool

        var id: URL { url }
    }

    struct Snapshot: Equatable {
        let directory: URL
        let showHidden: Bool
        let folders: [URL]

        init(directory: URL, showHidden: Bool, items: [FileItem]) {
            self.directory = directory.standardizedFileURL
            self.showHidden = showHidden
            folders = items.compactMap { $0.expandable ? $0.url.standardizedFileURL : nil }
        }
    }

    private struct Request: Hashable {
        let directory: URL
        let showHidden: Bool
    }

    let root: URL
    private let defaults: UserDefaults
    private static let expansionKey = "folderTreeExpanded"
    private var expanded: Set<URL>
    private var children: [Request: [URL]] = [:]

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser, defaults: UserDefaults = .standard) {
        let root = root.standardizedFileURL
        self.root = root
        self.defaults = defaults
        if let paths = defaults.stringArray(forKey: Self.expansionKey) {
            expanded = Set(paths.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
                .filter { $0.pathComponents.starts(with: root.pathComponents) })
        } else {
            expanded = [root]
        }
    }

    func contains(_ url: URL) -> Bool {
        url.isFileURL && url.standardizedFileURL.pathComponents.starts(with: root.pathComponents)
    }

    func rows(showHidden: Bool) -> [Row] {
        var rows: [Row] = []
        func append(_ url: URL, depth: Int) {
            let folders = children[Request(directory: url, showHidden: showHidden)]
            let isExpanded = expanded.contains(url)
            rows.append(Row(url: url, depth: depth, isExpanded: isExpanded, isExpandable: folders?.isEmpty != true,
                            needsListing: isExpanded && folders == nil))
            if isExpanded, let folders {
                for child in folders { append(child, depth: depth + 1) }
            }
        }
        append(root, depth: 0)
        return rows
    }

    func toggle(_ url: URL) {
        let url = url.standardizedFileURL
        if expanded.remove(url) == nil { expanded.insert(url) }
        saveExpansion()
    }

    func reveal(_ directory: URL, showHidden: Bool) {
        guard contains(directory) else { return }
        var child = directory.standardizedFileURL
        var changed = false
        while child.path != root.path {
            let parent = child.deletingLastPathComponent()
            let request = Request(directory: parent, showHidden: showHidden)
            if let folders = children[request], !folders.contains(child) { children[request] = nil }
            if expanded.insert(parent).inserted { changed = true }
            child = parent
        }
        if changed { saveExpansion() }
    }

    func apply(_ snapshot: Snapshot) {
        guard contains(snapshot.directory) else { return }
        let request = Request(directory: snapshot.directory, showHidden: snapshot.showHidden)
        let folders = snapshot.folders.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        if folders != children[request] { children[request] = folders }
    }

    func loadChildren(of directory: URL, showHidden: Bool, fileSystems: FileSystems) async {
        let request = Request(directory: directory, showHidden: showHidden)
        guard children[request] == nil,
              let listing = await fileSystems.reads.read(directory, using: fileSystems, hidden: showHidden, priority: .utility),
              listing.error == nil, !Task.isCancelled, children[request] == nil else { return }
        apply(Snapshot(directory: directory, showHidden: showHidden, items: listing.items))
    }

    private func saveExpansion() {
        defaults.set(expanded.map(\.path).sorted(), forKey: Self.expansionKey)
    }
}
