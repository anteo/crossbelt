import Foundation

struct FileContextMenuLayout: Codable, Equatable {
    struct Group: Codable, Equatable {
        var title: String?
        var items: [String] = []
        var hidden: Bool? = nil
    }

    static let orderKey = "fileContextMenuOrder"
    static let createLink = "createLink"
    private static let separatorPrefix = "separator:"
    private static let groupPrefix = "group:"
    private static let linkCommands = [
        "makeAliasHere", "makeAliasInOtherPane", "makeSymlinkHere", "makeSymlinkInOtherPane"
    ]
    private static let rootOrder = [
        "open", "openWith", "showPackageContents", "quickLook", "editWithTool", "separator:1",
        "archiveProject", "optimize", "separator:2",
        "rename", "newFolderWithSelection", "copyToPane", "moveToPane", "addToDropStack", createLink, "separator:3",
        "tags", "copyPath", "touch", "getInfo", "calculateFolderSizes",
        "share", "revealInFinder", "terminal", "favorites",
        "showInFolder", "containingFolderInNewTab", "containingFolderInNewWindow", "separator:5",
        "trash", "deleteNow"
    ]
    static let configurableCommands = Set(rootOrder.filter { !isSeparator($0) } + linkCommands)
        .subtracting(["open"])

    var root: [String]
    var groups: [String: Group]

    static func isSeparator(_ id: String) -> Bool { id.hasPrefix(separatorPrefix) }
    static func newSeparatorID() -> String { separatorPrefix + UUID().uuidString }

    static func standard(tools: [ExternalTool]) -> Self {
        var root = rootOrder
        let insertion = root.firstIndex(of: "archiveProject") ?? root.endIndex
        root.insert(contentsOf: tools.map(\.commandID), at: insertion)
        return Self(root: root, groups: [createLink: Group(title: nil, items: linkCommands)])
    }

    static func load(_ value: String, tools: [ExternalTool]) -> Self {
        let standard = standard(tools: tools)
        guard !value.isEmpty else { return standard }
        var layout: Self
        if value.hasPrefix("{") {
            guard let decoded = try? JSONDecoder().decode(Self.self, from: Data(value.utf8)) else { return standard }
            layout = decoded
        } else {
            layout = standard
            layout.root = value.split(separator: ",").map(String.init)
        }

        let rootCommands = standard.root.filter { !isSeparator($0) }
        let known = Set(rootCommands + linkCommands)
        let customGroups: Set<String> = Set(layout.groups.compactMap { id, group in
            id.hasPrefix(groupPrefix) && group.title?.isEmpty == false ? id : nil
        })
        let allowedRoot = known.union(customGroups)
        var seen = Set<String>()
        layout.root = layout.root.filter { (allowedRoot.contains($0) || isSeparator($0)) && seen.insert($0).inserted }
        layout.groups = layout.groups.filter { layout.root.contains($0.key) && (customGroups.contains($0.key) || $0.key == createLink) }
        let childCommands = known.subtracting([createLink])
        for id in layout.root {
            guard var group = layout.groups[id] else { continue }
            group.items = group.items.filter {
                (childCommands.contains($0) || isSeparator($0)) && seen.insert($0).inserted
            }
            layout.groups[id] = group
        }

        // Add new commands in their default section and keep separators in the user's chosen order.
        func insertMissing(_ defaults: [String], into entries: [String]) -> [String] {
            var entries = entries
            for (index, id) in defaults.enumerated().reversed() where !seen.contains(id) {
                let next = defaults.dropFirst(index + 1).first(where: entries.contains)
                let insertion = next.flatMap { entries.firstIndex(of: $0) } ?? entries.endIndex
                entries.insert(id, at: insertion)
            }
            return entries
        }

        layout.root = insertMissing(rootCommands, into: layout.root)
        let links = layout.groups[createLink]?.items ?? []
        layout.groups[createLink] = Group(title: nil, items: insertMissing(linkCommands, into: links))
        return layout
    }

    subscript(group id: String?) -> [String] {
        get { id.flatMap { groups[$0]?.items } ?? root }
        set {
            if let id { groups[id]?.items = newValue }
            else { root = newValue }
        }
    }

    func group(containing id: String) -> String? {
        groups.first { $0.value.items.contains(id) }?.key
    }

    func canMoveIntoGroup(_ id: String) -> Bool { groups[id] == nil && id != Self.createLink }

    mutating func move(_ id: String, into group: String?, onto target: String? = nil) -> Bool {
        if let group, groups[group] == nil || !canMoveIntoGroup(id) { return false }
        let source = self.group(containing: id)
        var sourceItems = self[group: source]
        guard let index = sourceItems.firstIndex(of: id) else { return false }
        if id == target { return source == group }
        var destination = self[group: group]
        let insertion = target.flatMap { destination.firstIndex(of: $0) } ?? destination.endIndex
        if source == group {
            destination.remove(at: index)
        } else {
            sourceItems.remove(at: index)
            self[group: source] = sourceItems
        }
        destination.insert(id, at: min(insertion, destination.endIndex))
        self[group: group] = destination
        return true
    }

    mutating func addGroup(title: String) -> String {
        let id = Self.groupPrefix + UUID().uuidString
        groups[id] = Group(title: title)
        root.insert(id, at: 0)
        return id
    }

    mutating func removeGroup(_ id: String) {
        guard id != Self.createLink, let index = root.firstIndex(of: id),
              let group = groups.removeValue(forKey: id) else { return }
        root.replaceSubrange(index...index, with: group.items)
    }
}
