import AppKit
import SwiftUI

enum FileContextMenu {
    static func make(app: AppModel, pane: PaneModel, items: [FileItem]) -> NSMenu {
        let menu = NSMenu()
        populate(menu, app: app, pane: pane, items: items)
        return menu
    }

    static func populate(_ menu: NSMenu, app: AppModel, pane: PaneModel, items: [FileItem]) {
        func allows(_ requirement: PaneCommandRequirement) -> Bool {
            requirement.allows(app, in: pane, items: items)
        }
        if items.isEmpty {
            for command in [CommandCatalog.newFolder, CommandCatalog.newFile] where allows(command.requirement) {
                menu.addItem(PaneMenuAction.item(command.title) { command.run(app) })
            }
            if allows(.destination(.createDirectory, local: true)) {
                menu.addItem(PaneMenuAction.item("New Project Folder…") { app.openProjectFolder() })
            }
            return
        }
        let urls = Set(items.map(\.url))
        let isLocal = allows(.localSelection)
        if allows(.open) { menu.addItem(PaneMenuAction.item("Open") { pane.open(urls) }) }
        let apps = isLocal ? app.openApps(for: urls) : []
        if !apps.isEmpty {
            let with = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for appURL in apps {
                let mi = PaneMenuAction.item(FileManager.default.displayName(atPath: appURL.path)) {
                    app.open(urls, with: appURL)
                }
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                icon.size = NSSize(width: 16, height: 16)
                mi.image = icon
                sub.addItem(mi)
            }
            with.submenu = sub
            menu.addItem(with)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if allows(.selection(.rename)) {
            menu.addItem(PaneMenuAction.item("Rename…") { app.beginRename(urls, in: pane) })
        }
        if allows(.transfer(move: false)) {
            menu.addItem(PaneMenuAction.item("Copy to Other Pane") { app.transfer(urls, move: false, from: pane) })
        }
        if allows(.transfer(move: true)) {
            menu.addItem(PaneMenuAction.item("Move to Other Pane") { app.transfer(urls, move: true, from: pane) })
        }
        if isLocal, app.isDropStackVisible() {
            menu.addItem(PaneMenuAction.item("Add to Drop Stack") { app.addToDropStack(urls.sorted { $0.path < $1.path }) })
        }
        if isLocal, allows(.selection(.write)) {
            menu.addItem(.separator())
            menu.addItem(tagsItem(urls, app: app, items: items))
        }
        if allows(.archiveOutput(.createFile)) {
            menu.addItem(.separator())
            menu.addItem(PaneMenuAction.item("Compress") { app.compress(urls) })
        }
        if allows(.archiveOutput(.createDirectory)), urls.contains(where: FileTools.isArchive) {
            menu.addItem(PaneMenuAction.item("Decompress") { app.decompress(urls) })
        }
        if isLocal, items.count == 1, let folder = items.first, folder.isDirectory {
            menu.addItem(PaneMenuAction.item("Archive Project…") { app.archiveFolder = folder.url })
        }
        if isLocal, urls.contains(where: FileTools.isImage) {
            menu.addItem(.separator())
            menu.addItem(PaneMenuAction.item("Rotate Left") { app.rotateImages(urls, degrees: 270) })
            menu.addItem(PaneMenuAction.item("Rotate Right") { app.rotateImages(urls, degrees: 90) })
            menu.addItem(PaneMenuAction.item("Convert…") {
                let images = urls.filter { FileTools.isImage($0) }
                app.convertURLs = images.isEmpty ? nil : images
            })
            let conv = NSMenuItem(title: "Convert Image", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            var formats = [("PNG", "png", "png"), ("JPEG", "jpeg", "jpg"), ("HEIC", "heic", "heic"), ("TIFF", "tiff", "tiff")]
            if FileTools.canWriteWebP { formats.append(("WebP", "webp", "webp")) }
            for (title, fmt, ext) in formats {
                sub.addItem(PaneMenuAction.item(title) { app.convertImages(urls, format: fmt, ext: ext) })
            }
            conv.submenu = sub
            menu.addItem(conv)
            menu.addItem(PaneMenuAction.item("Optimize…") { app.optimizeImages(urls) })
            menu.addItem(PaneMenuAction.item("Strip Metadata") { app.stripMetadata(urls) })
        }
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        menu.addItem(PaneMenuAction.item("Copy Path") {
            let paths = urls.map { $0.isFileURL ? $0.path : $0.absoluteString }.sorted().joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(paths, forType: .string)
        })
        if isLocal { addLocalActions(to: menu, app: app, pane: pane, items: items, urls: urls) }
        if pane.searchActive || pane.tagFilter != nil, urls.count == 1, let url = urls.first {
            menu.addItem(.separator())
            menu.addItem(PaneMenuAction.item("Show in Folder") {
                pane.filter = ""
                pane.navigate(to: url.deletingLastPathComponent(), selecting: url)
            })
        }
        let canTrash = allows(.selection(.trash))
        let canDelete = allows(.selection(.delete))
        if canTrash || canDelete { menu.addItem(.separator()) }
        if canTrash { menu.addItem(PaneMenuAction.item("Move to Trash") { app.trash(urls) }) }
        if canDelete { menu.addItem(PaneMenuAction.item("Delete Immediately…") { app.deleteImmediately(urls) }) }
    }

    private static func addLocalActions(to menu: NSMenu, app: AppModel, pane: PaneModel, items: [FileItem], urls: Set<URL>) {
        menu.addItem(PaneMenuAction.item("Touch") { app.touch(urls) })
        menu.addItem(PaneMenuAction.item("Get Info") { app.getInfo(urls) })
        if items.contains(where: \.isDirectory) {
            menu.addItem(PaneMenuAction.item(CommandCatalog.calculateFolderSizes.title) {
                pane.calculateFolderSizes(for: items)
            })
        }
        let shareItems = urls.sorted { $0.path < $1.path }
        let shareMenu = NSMenu()
        for name in [NSSharingService.Name.sendViaAirDrop, .composeEmail, .composeMessage] {
            guard let service = NSSharingService(named: name), service.canPerform(withItems: shareItems) else { continue }
            let mi = PaneMenuAction.item(service.menuItemTitle) { service.perform(withItems: shareItems) }
            let img = service.image.copy() as? NSImage
            img?.size = NSSize(width: 16, height: 16)
            mi.image = img
            shareMenu.addItem(mi)
        }
        if shareMenu.items.isEmpty == false {
            let shareItem = NSMenuItem(title: "Share", action: nil, keyEquivalent: "")
            shareItem.submenu = shareMenu
            menu.addItem(shareItem)
        }
        menu.addItem(PaneMenuAction.item("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) })
        menu.addItem(PaneMenuAction.item("Open in Terminal") {
            guard let first = urls.sorted(by: { $0.path < $1.path }).first else { return }
            let isDir = items.first { $0.url == first }?.isDirectory ?? false
            let folder = isDir ? first : first.deletingLastPathComponent()
            NSWorkspace.shared.open([folder],
                                    withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                    configuration: NSWorkspace.OpenConfiguration())
        })
        let folders = items.filter(\.isDirectory).map(\.url)
        if !folders.isEmpty {
            menu.addItem(.separator())
            menu.addItem(PaneMenuAction.item("Add to Favorites") {
                app.favorites.insert(folders, before: nil)
            })
        }
    }

    private static func tagsItem(_ urls: Set<URL>, app: AppModel, items: [FileItem]) -> NSMenuItem {
        let store = TagStore.shared
        let chosen = items.filter { urls.contains($0.url) }
        let top = NSMenuItem(title: "Tags", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for tag in store.all {
            let n = chosen.filter { f in f.tags.contains { store.matches($0, tag.name) } }.count
            let mi = PaneMenuAction.item(tag.name) { app.toggleTag(tag.name, on: urls) }
            mi.state = n == 0 ? .off : (n == chosen.count ? .on : .mixed)
            mi.attributedTitle = FinderTags.menuTitle(tag.name, color: tag.color)
            sub.addItem(mi)
        }
        sub.addItem(.separator())
        sub.addItem(PaneMenuAction.item("New Tag…") { app.newTag(for: urls) })
        if chosen.contains(where: { !$0.tags.isEmpty }) {
            sub.addItem(PaneMenuAction.item("Remove All Tags") { app.removeAllTags(urls) })
        }
        top.submenu = sub
        return top
    }
}
