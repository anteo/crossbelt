import SwiftUI

@Observable
final class RecentFolderHistory {
    static let shared = RecentFolderHistory()

    private let key = "recentFolders"
    private(set) var paths: [String]

    private init() {
        paths = (UserDefaults.standard.string(forKey: key) ?? "").split(separator: "\n").map(String.init)
    }

    func record(_ url: URL) {
        let path = url.standardizedFileURL.path
        paths = [path] + Array(paths.lazy.filter { $0 != path }.prefix(4))
        UserDefaults.standard.set(paths.joined(separator: "\n"), forKey: key)
    }
}

extension CommandCatalog {
    struct DynamicGroup: Identifiable {
        let title: String
        let menu: CommandMenuLocation
        let commands: [AppCommand]
        var id: String { title }
    }

    private static let folderPrefix = "folder:"

    static func dynamicGroups(in app: AppModel) -> [DynamicGroup] {
        var seen = Set<String>()
        let favorites = app.favorites.urls.map { folder($0, title: app.favorites.place(for: $0).name) }
            .filter { seen.insert($0.id).inserted }
        let recent = RecentFolderHistory.shared.paths.map { folder(URL(filePath: $0, directoryHint: .isDirectory)) }
            .filter { seen.insert($0.id).inserted }

        let retained = ShortcutPreferences.shared.overrides.keys.sorted().compactMap { id -> AppCommand? in
            guard id.hasPrefix(folderPrefix), seen.insert(id).inserted,
                  let url = URL(string: String(id.dropFirst(folderPrefix.count))),
                  url.isFileURL || SavedConnection.favoriteID(url).flatMap(app.connections.item) != nil,
                  ShortcutPreferences.shared.overrides[id]?.isEmpty == false else { return nil }
            return folder(url)
        }
        return [
            DynamicGroup(title: L10n.text("Favorites"), menu: .go, commands: favorites),
            DynamicGroup(title: L10n.text("Connections"), menu: .go, commands: app.connections.items.map(connection)),
            DynamicGroup(title: L10n.text("Recent Folders"), menu: .go, commands: recent),
            DynamicGroup(title: L10n.text("Folder Shortcuts"), menu: .go, commands: retained),
            DynamicGroup(title: L10n.text("Saved Searches"), menu: .go, commands: SavedSearchStore.shared.items.map(savedSearch)),
            DynamicGroup(title: L10n.text("External Tools"), menu: .tools, commands: externalTools),
            DynamicGroup(title: L10n.text("Toggle Tag"), menu: .edit, commands: TagStore.shared.all.map(tag))
        ].filter { !$0.commands.isEmpty }
    }

    static var externalTools: [AppCommand] { ExternalToolStore.shared.items.map { externalTool($0) } }

    static func externalTool(_ tool: ExternalTool, store: ExternalToolStore? = nil) -> AppCommand {
        let id = tool.id
        let store = store ?? ExternalToolStore.shared
        return AppCommand(id: tool.commandID, title: tool.name, section: .tools, menu: .tools,
                          toolbar: .init(tool.commandID, tool.kind.symbol),
                          isEnabled: { store.item(id)?.canRun(in: $0) == true },
                          shortcutDetail: tool.kind.title,
                          shortcutOpensInApplication: tool.kind == .application,
                          run: { context in store.item(id)?.run(in: context) })
    }

    static func folder(_ url: URL, title: String? = nil) -> AppCommand {
        if let id = SavedConnection.favoriteID(url) {
            return AppCommand(id: folderPrefix + url.absoluteString, title: title ?? url.lastPathComponent,
                              section: .navigation, menu: .go,
                              isEnabled: { $0.app.connections.item(id) != nil && $0.app.connectionSessions.opening == nil
                                  && !$0.app.connectionSessions.isEjectingConnection(id) },
                              run: { $0.app.openFavorite(url, in: $0.pane) })
        }
        let folderURL = URL(filePath: url.standardizedFileURL.path, directoryHint: .isDirectory)
        let name = title ?? (folderURL.lastPathComponent.isEmpty ? "/" : folderURL.lastPathComponent)
        return AppCommand(id: folderPrefix + folderURL.absoluteString, title: name, section: .navigation, menu: .go,
                          isEnabled: { $0.pane.fileSystems.allows(.list, at: folderURL) },
                          shortcutDetail: (folderURL.path as NSString).abbreviatingWithTildeInPath, run: {
            $0.pane.navigate(to: folderURL)
        })
    }

    static func connection(_ profile: SavedConnection) -> AppCommand {
        AppCommand(id: "connection:" + profile.id.uuidString, title: profile.title, section: .navigation, menu: .go,
                   isEnabled: { $0.app.connectionSessions.opening == nil && $0.app.connections.item(profile.id) != nil
                       && !$0.app.connectionSessions.isEjectingConnection(profile.id) },
                   shortcutDetail: profile.kind.title, run: { context in
            guard let saved = context.app.connections.item(profile.id) else { return }
            context.app.openConnection(saved, in: context.pane)
        })
    }

    static func tag(_ tag: TagInfo) -> AppCommand {
        let id = TagStore.shared.shortcutID(for: tag.name)
        return AppCommand(id: "tag:" + id, title: tag.name, section: .files, menu: .edit,
                          requirement: .selection(.write), run: { $0.app.toggleTag(tag.name, on: $0.urls) })
    }

    static func savedSearch(_ search: SavedSearch) -> AppCommand {
        let id = search.id
        let store = SavedSearchStore.shared
        let scope = search.usesCurrentFolder == true ? L10n.text("This Folder")
            : search.searchesWholeMac ? L10n.text("This Mac") : (search.folder as NSString).abbreviatingWithTildeInPath
        return AppCommand(id: "savedSearch:" + id.uuidString, title: search.name, section: .navigation, menu: .go,
                          isEnabled: { _ in store.item(id) != nil }, shortcutDetail: scope, run: { context in
            guard let current = store.item(id) else { return }
            if !context.pane.isFolderLocation || context.pane.savedSearchID != id {
                context.pane.showSaved(current)
            }
        })
    }
}
