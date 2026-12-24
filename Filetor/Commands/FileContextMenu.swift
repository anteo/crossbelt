import AppKit

enum FileContextMenu {
    static let hiddenCommandsKey = "hiddenFileContextCommands"
    static let orderKey = "fileContextMenuOrder"
    private static let separatorPrefix = "separator:"
    private static let builtInOrder = [
        "open", "openWith", "quickLook", "editWithTool", "separator:1",
        "archiveProject", "optimize", "separator:2",
        "rename", "copyToPane", "moveToPane", "addToDropStack", "createLink", "separator:3",
        "tags", "copyPath", "touch", "getInfo", "calculateFolderSizes",
        "share", "revealInFinder", "terminal", "favorites", "showInFolder", "separator:5",
        "trash", "deleteNow"
    ]
    private static let requiredCommands: Set<String> = ["open", "rename", "trash"]
    static let configurableCommands = Set(builtInOrder.filter { !isSeparator($0) }).subtracting(requiredCommands)

    static func isSeparator(_ id: String) -> Bool { id.hasPrefix(separatorPrefix) }

    static func newSeparatorID() -> String { separatorPrefix + UUID().uuidString }

    static func defaultOrder(tools: [ExternalTool]) -> [String] {
        var order = builtInOrder
        let insertion = order.firstIndex(of: "archiveProject") ?? order.endIndex
        order.insert(contentsOf: tools.map(\.commandID), at: insertion)
        return order
    }

    static func order(from value: String, tools: [ExternalTool]) -> [String] {
        let defaults = defaultOrder(tools: tools)
        guard !value.isEmpty else { return defaults }
        let commands = defaults.filter { !isSeparator($0) }
        let known = Set(commands)
        var seen = Set<String>()
        var order = value.split(separator: ",").map(String.init).filter {
            (known.contains($0) || isSeparator($0)) && seen.insert($0).inserted
        }
        // Insert new tools and commands before their next default neighbor. Removed separators stay removed.
        for (index, id) in commands.enumerated().reversed() where !seen.contains(id) {
            let next = index + 1
            let insertion = next < commands.count ? order.firstIndex(of: commands[next]) : nil
            order.insert(id, at: insertion ?? order.endIndex)
        }
        return order
    }

    static func title(for id: String) -> String {
        switch id {
        case "createLink": L10n.text("Create Link")
        case "tags": L10n.text("Tags")
        default: CommandCatalog[id].title
        }
    }

    static func hiddenCommands(from value: String) -> Set<String> {
        Set(value.split(separator: ",").map(String.init)).intersection(configurableCommands)
    }

    static func make(app: AppModel, pane: PaneModel, items: [FileItem], defaults: UserDefaults = .standard) -> NSMenu {
        let menu = NSMenu()
        populate(menu, app: app, pane: pane, items: items, defaults: defaults)
        return menu
    }

    static func populate(_ menu: NSMenu, app: AppModel, pane: PaneModel, items: [FileItem],
                         defaults: UserDefaults = .standard) {
        let context = CommandContext(app: app, sourcePane: pane, selection: items)
        if items.isEmpty {
            addGroup(actions(["newFolder", "newFile", "projectFolder"], in: context), to: menu)
            return
        }

        let hidden = hiddenCommands(from: defaults.string(forKey: hiddenCommandsKey) ?? "")
        let toolStore = pane.externalTools
        let tools = toolStore.items.filter(\.isConfigured)
        let toolsByID = Dictionary(tools.map { ($0.commandID, $0) }, uniquingKeysWith: { first, _ in first })
        let layout = order(from: defaults.string(forKey: orderKey) ?? "", tools: tools)

        func menuItem(for id: String) -> NSMenuItem? {
            if let tool = toolsByID[id] {
                guard tool.showsInContextMenu else { return nil }
                return action(CommandCatalog.externalTool(tool, store: toolStore), in: context)
            }
            switch id {
            case "openWith":
                return openWith(in: context, systemApplications: app.openApps(for: context.urls), toolStore: toolStore)
            case "createLink":
                return submenu(title(for: id), items: actions([
                    "makeAliasHere", "makeAliasInOtherPane", "makeSymlinkHere", "makeSymlinkInOtherPane"
                ], in: context))
            case "tags":
                guard PaneCommandRequirement.localSelection.allows(app, in: pane, items: items),
                      PaneCommandRequirement.selection(.write).allows(app, in: pane, items: items) else { return nil }
                return tags(in: context)
            case "share":
                return share(in: context)
            case "deleteNow" where pane.fileSystems.canDeleteWithoutTrash(context.urls):
                return nil
            default:
                return action(CommandCatalog[id], in: context)
            }
        }

        var needsSeparator = false
        for id in layout {
            if isSeparator(id) {
                needsSeparator = !menu.items.isEmpty
                continue
            }
            guard !hidden.contains(id), let item = menuItem(for: id) else { continue }
            if needsSeparator {
                menu.addItem(.separator())
                needsSeparator = false
            }
            menu.addItem(item)
        }
    }

    private static func actions(_ ids: [String], in context: CommandContext) -> [NSMenuItem] {
        ids.compactMap { action(CommandCatalog[$0], in: context) }
    }

    private static func action(_ command: AppCommand, in context: CommandContext, title: String? = nil) -> NSMenuItem? {
        guard command.canRun(in: context) else { return nil }
        let item = PaneMenuAction.item(title ?? command.title(in: context)) { command.perform(in: context) }
        if let binding = command.menuBinding {
            item.keyEquivalent = binding.keyString
            item.keyEquivalentModifierMask = binding.menuModifiers
        }
        return item
    }

    private static func addGroup(_ items: [NSMenuItem], to menu: NSMenu) {
        guard !items.isEmpty else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        for item in items { menu.addItem(item) }
    }

    private static func submenu(_ title: String, items: [NSMenuItem]) -> NSMenuItem? {
        guard !items.isEmpty else { return nil }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for item in items { menu.addItem(item) }
        parent.submenu = menu
        return parent
    }

    static func openWith(in context: CommandContext, systemApplications: [URL],
                         toolStore: ExternalToolStore) -> NSMenuItem? {
        let command = CommandCatalog["openWith"]
        func applicationItems(_ applications: [URL]) -> [NSMenuItem] {
            var seen = Set<URL>()
            return applications.compactMap { url in
                guard seen.insert(url.resolvingSymlinksInPath()).inserted else { return nil }
                var chosen = context
                chosen.targetURL = url
                let displayName = FileManager.default.displayName(atPath: url.path)
                let title = displayName.lowercased().hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName
                guard let item = action(command, in: chosen, title: title) else { return nil }
                item.image = applicationIcon(at: url)
                return item
            }
        }
        if let menu = submenu(command.title, items: applicationItems(systemApplications)) { return menu }
        let configuredApplications = toolStore.items.compactMap { tool in
            tool.kind == .application && tool.isConfigured && tool.showsInContextMenu ? tool.application : nil
        }
        return submenu(command.title, items: applicationItems(configuredApplications))
    }

    private static func applicationIcon(at url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    private static func share(in context: CommandContext) -> NSMenuItem? {
        let command = CommandCatalog["share"]
        guard command.canRun(in: context) else { return nil }
        let urls = context.urls.sorted { $0.path < $1.path }
        let items = CommandCatalog.sharingServices.compactMap { name -> NSMenuItem? in
            guard let service = NSSharingService(named: name), service.canPerform(withItems: urls) else { return nil }
            var chosen = context
            chosen.text = name.rawValue
            guard let item = action(command, in: chosen, title: service.menuItemTitle) else { return nil }
            let icon = service.image.copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            item.image = icon
            return item
        }
        return submenu(command.title, items: items)
    }

    private static func tags(in context: CommandContext) -> NSMenuItem {
        let store = TagStore.shared
        let items = store.all.compactMap { tag -> NSMenuItem? in
            guard let item = action(CommandCatalog.tag(tag), in: context) else { return nil }
            let count = context.items.filter { file in file.tags.contains { store.matches($0, tag.name) } }.count
            item.state = count == 0 ? .off : (count == context.items.count ? .on : .mixed)
            item.attributedTitle = FinderTags.menuTitle(tag.name, color: tag.color)
            return item
        }
        let parent = NSMenuItem(title: L10n.text("Tags"), action: nil, keyEquivalent: "")
        let menu = NSMenu()
        addGroup(items, to: menu)
        addGroup(actions(["newTag"], in: context), to: menu)
        if context.items.contains(where: { !$0.tags.isEmpty }) {
            addGroup(actions(["removeTags"], in: context), to: menu)
        }
        parent.submenu = menu
        return parent
    }
}
