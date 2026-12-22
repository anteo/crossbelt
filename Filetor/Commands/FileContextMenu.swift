import AppKit

enum FileContextMenu {
    static func make(app: AppModel, pane: PaneModel, items: [FileItem]) -> NSMenu {
        let menu = NSMenu()
        populate(menu, app: app, pane: pane, items: items)
        return menu
    }

    static func populate(_ menu: NSMenu, app: AppModel, pane: PaneModel, items: [FileItem]) {
        let context = CommandContext(app: app, sourcePane: pane, selection: items)
        if items.isEmpty {
            addGroup(actions(["newFolder", "newFile", "projectFolder"], in: context), to: menu)
            return
        }

        let applicationMenu = openWith(in: context, systemApplications: app.openApps(for: context.urls), toolStore: .shared)
        addGroup(actions(["open"], in: context)
                 + [applicationMenu].compactMap { $0 }
                 + actions(["quickLook", "editWithTool"], in: context), to: menu)
        let tools = CommandCatalog.externalTools.compactMap { action($0, in: context) }
        addGroup(tools, to: menu)
        let linkActions = actions(["makeAliasHere", "makeAliasInOtherPane", "makeSymlinkHere", "makeSymlinkInOtherPane"], in: context)
        let links = submenu(L10n.text("Create Link"), items: linkActions)
        addGroup(actions(["rename", "copyToPane", "moveToPane", "addToDropStack"], in: context)
                 + [links].compactMap { $0 }, to: menu)

        addGroup(actions(["archiveProject"], in: context), to: menu)
        addGroup(actions(["optimize"], in: context), to: menu)

        let canTag = PaneCommandRequirement.localSelection.allows(app, in: pane, items: items)
            && PaneCommandRequirement.selection(.write).allows(app, in: pane, items: items)
        let tagMenu = canTag ? tags(in: context) : nil
        addGroup([tagMenu].compactMap { $0 }
                 + actions(["copyPath", "touch", "getInfo", "calculateFolderSizes"], in: context)
                 + [share(in: context)].compactMap { $0 }
                 + actions(["revealInFinder", "terminal", "favorites", "showInFolder"], in: context), to: menu)
        let removal = pane.fileSystems.canDeleteWithoutTrash(context.urls)
            ? actions(["trash"], in: context) : actions(["trash", "deleteNow"], in: context)
        addGroup(removal, to: menu)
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
            tool.kind == .application && tool.isConfigured ? tool.application : nil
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
