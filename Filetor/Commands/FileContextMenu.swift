import AppKit

enum FileContextMenu {
    static let hiddenCommandsKey = "hiddenFileContextCommands"

    static func title(for id: String) -> String {
        switch id {
        case FileContextMenuLayout.createLink: L10n.text("Create Link")
        case "tags": L10n.text("Tags")
        default: CommandCatalog[id].title
        }
    }

    static func hiddenCommands(from value: String) -> Set<String> {
        Set(value.split(separator: ",").map(String.init)).intersection(FileContextMenuLayout.configurableCommands)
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
        let layout = FileContextMenuLayout.load(defaults.string(forKey: FileContextMenuLayout.orderKey) ?? "", tools: tools)
        let trashGroupVisible = layout.group(containing: "trash").map {
            !hidden.contains($0) && layout.groups[$0]?.hidden != true
        } ?? true
        let showsTrash = !hidden.contains("trash") && trashGroupVisible

        func menuItem(for id: String) -> NSMenuItem? {
            guard !hidden.contains(id) else { return nil }
            if let tool = toolsByID[id] {
                guard tool.showsInContextMenu else { return nil }
                return action(CommandCatalog.externalTool(tool, store: toolStore), in: context)
            }
            switch id {
            case "openWith":
                return openWith(in: context, systemApplications: app.openApps(for: context.urls), toolStore: toolStore)
            case "tags":
                guard PaneCommandRequirement.localSelection.allows(app, in: pane, items: items),
                      PaneCommandRequirement.selection(.write).allows(app, in: pane, items: items) else { return nil }
                return tags(in: context)
            case "share":
                return share(in: context)
            case "deleteNow" where showsTrash && pane.fileSystems.canDeleteWithoutTrash(context.urls):
                return nil
            default:
                return action(CommandCatalog[id], in: context)
            }
        }

        let entries = menuItems(layout.root) { id in
            guard !hidden.contains(id) else { return nil }
            if let group = layout.groups[id] {
                guard group.hidden != true else { return nil }
                return submenu(group.title ?? title(for: id), items: menuItems(group.items, item: menuItem))
            }
            return menuItem(for: id)
        }
        for entry in entries { menu.addItem(entry) }
    }

    private static func menuItems(_ ids: [String], item: (String) -> NSMenuItem?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        var needsSeparator = false
        for id in ids {
            if FileContextMenuLayout.isSeparator(id) {
                needsSeparator = !items.isEmpty
                continue
            }
            guard let entry = item(id) else { continue }
            if needsSeparator {
                items.append(.separator())
                needsSeparator = false
            }
            items.append(entry)
        }
        return items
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
