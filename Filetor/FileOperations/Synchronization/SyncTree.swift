import Foundation

struct SyncTree {
    struct Folder {
        let path: String
        let existsOnLeft: Bool
        let existsOnRight: Bool
        var choices: Set<SyncAction> = []
        var actions: Set<SyncAction> = []
        var selectedAction: SyncAction? { actions.count == 1 ? actions.first : nil }
    }

    struct Item: Identifiable {
        enum Contents {
            case folder(Folder)
            case file(SyncRow)
        }

        enum ID: Hashable {
            case folder(String)
            case file(String)
        }

        let contents: Contents
        let depth: Int

        var id: ID {
            switch contents {
            case .folder(let folder): .folder(folder.path)
            case .file(let row): .file(row.id)
            }
        }
    }

    let items: [Item]

    init(session: SyncSession, collapsed: Set<String>) {
        guard session.scope.includesSubfolders else {
            items = session.rows.map { Item(contents: .file($0), depth: 0) }
            return
        }

        var folders: [String: Folder] = [:]
        var foldersByParent: [String: [String]] = [:]
        var filesByParent: [String: [SyncRow]] = [:]
        for row in session.rows {
            var parent = ""
            let choices = row.isUnreadableFolder ? [] : session.choices(for: row)
            for component in row.rel.split(separator: "/").dropLast() {
                let path = parent.isEmpty ? String(component) : parent + "/" + component
                if folders[path] == nil {
                    foldersByParent[parent, default: []].append(path)
                    folders[path] = Folder(path: path, existsOnLeft: session.leftFolders.contains(path),
                                           existsOnRight: session.rightFolders.contains(path))
                }
                if !row.isUnreadableFolder {
                    folders[path]?.choices.formUnion(choices)
                    folders[path]?.actions.insert(row.action)
                }
                parent = path
            }
            filesByParent[parent, default: []].append(row)
        }

        var visible: [Item] = []
        func appendChildren(of parent: String, depth: Int) {
            let paths = foldersByParent[parent, default: []].sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            for path in paths {
                guard let folder = folders[path] else { continue }
                visible.append(Item(contents: .folder(folder), depth: depth))
                if !collapsed.contains(path) { appendChildren(of: path, depth: depth + 1) }
            }
            for row in filesByParent[parent, default: []] {
                visible.append(Item(contents: .file(row), depth: depth))
            }
        }
        appendChildren(of: "", depth: 0)
        items = visible
    }
}
