import AppKit
import Foundation
import Testing
@testable import Crossbelt

@Test @MainActor func flatViewListsNestedFilesAndRestoresTheFolderMode() async throws {
    let suite = "CrossbeltTests.FlatView.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory().resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    for path in ["Design/Review", "Sample.app/Contents", ".Hidden"] {
        try FileManager.default.createDirectory(at: root.appending(path: path), withIntermediateDirectories: true)
    }
    for path in ["Notes.txt", "Design/Review/Draft.md", "Sample.app/Contents/private.txt", ".Hidden/secret.txt"] {
        try Data().write(to: root.appending(path: path))
    }

    let pane = PaneModel(url: root, fileSystems: FileSystems(), sortDefaults: defaults)
    pane.showHidden = false
    pane.viewMode = PaneModel.flatViewMode

    let allNames: Set<String> = ["Draft.md", "Notes.txt", "Sample.app"]
    try #require(await waitForPane { !pane.searching && Set(pane.visibleFiles().map(\.name)) == allNames })
    let draft = try #require(pane.visibleFiles().first { $0.name == "Draft.md" })
    #expect(draft.folder == "Design/Review")
    #expect(pane.fileWriteDirectory.map { FileReference($0).sameLocation(as: root) } == true)

    pane.filter = "Draft"
    try #require(await waitForPane { !pane.searching && pane.visibleFiles().map(\.name) == ["Draft.md"] })
    pane.clearSearch()
    try #require(await waitForPane { !pane.searching && Set(pane.visibleFiles().map(\.name)) == allNames })

    pane.viewMode = 0
    try #require(await waitForPane { pane.visibleFiles().contains { $0.name == "Design" } })
    #expect(!pane.searchActive)
    #expect(!pane.visibleFiles().contains { $0.name == "Draft.md" })

    pane.viewMode = PaneModel.flatViewMode
    let restored = PaneModel(url: root, fileSystems: FileSystems(), sortDefaults: defaults)
    #expect(restored.isFlatView)
    try #require(await waitForPane { !restored.searching && Set(restored.visibleFiles().map(\.name)) == allNames })
}

@Test @MainActor func flatViewCommandListsRemoteFilesWithoutDownloadingThem() async throws {
    let provider = MemoryProvider("flat-view")
    let rootFile = await provider.seed("Draft.txt", data: Data())
    await provider.seed("Archive")
    let nestedFile = await provider.seed("Archive/Draft.md", data: Data())
    let app = AppModel(fileSystems: FileSystems(additional: [provider]))
    let pane = app.active
    pane.navigate(to: provider.root)

    #expect(CommandCatalog.viewModes.map(\.id) == ["asIcons", "asList", "asColumns", "asFlat", "asGallery"])
    try #require(CommandCatalog["asFlat"].perform(in: CommandContext(app: app)))
    #expect(pane.isFlatView)
    try #require(await waitForPane { !pane.searching && Set(pane.visibleFiles().map(\.url)) == [rootFile, nestedFile] })
    #expect(pane.visibleFiles().first { $0.url == nestedFile }?.folder == "Archive")
    #expect(await provider.exportCount == 0)

    pane.applySearch(SavedSearch(nameContains: "Draft", recursive: false))
    #expect(!pane.isFlatView)
    try #require(await waitForPane { !pane.searching && pane.visibleFiles().map(\.url) == [rootFile] })
}

@Test @MainActor func flatViewUsesTheFileTableColumnMenuAndSorting() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "CrossbeltTests.FlatViewColumns.\(UUID().uuidString)"
    let sortDefaults = try #require(UserDefaults(suiteName: suite))
    defer { sortDefaults.removePersistentDomain(forName: suite) }
    let defaults = UserDefaults.standard
    let keys = ["fileColumns", "tagsColumnAdded"]
    let previous = keys.map { defaults.object(forKey: $0) }
    defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
    defaults.set([String](), forKey: "fileColumns")
    defaults.set(true, forKey: "tagsColumnAdded")

    let app = AppModel()
    let pane = PaneModel(url: root, sortDefaults: sortDefaults)
    pane.viewMode = PaneModel.flatViewMode

    let view = FileTableView(pane: pane, app: app, navigationGeneration: pane.navigationGeneration,
                             fileMetadataRevision: pane.fileMetadataRevision, metadataSources: [], scriptHelpers: "",
                             items: [], selection: [], renameRequest: nil, folderToReveal: nil,
                             selectionColor: nil, sort: pane.currentSort, nameLeadingInset: 0, scale: 1,
                             striped: false, compact: false, iconSize: 17, showExtensions: true,
                             previews: false, themed: false, tint: FolderTint("multi"), loading: [], showFolder: true)
    let coordinator = view.makeCoordinator()
    let table = PaneTableView(frame: NSRect(x: 0, y: 0, width: 400, height: 180))
    let menu = NSMenu()
    coordinator.table = table
    coordinator.headerMenu = menu

    table.addPaneColumn("size", title: "Size", width: 90, minWidth: 60)
    let sizeColumn = try #require(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("size")))
    sizeColumn.isHidden = true

    coordinator.menuNeedsUpdate(menu)
    let sizeItem = try #require(menu.items.first { ($0.representedObject as? String) == "size" })
    let toggle = try #require(sizeItem.action)
    #expect(NSApp.sendAction(toggle, to: sizeItem.target, from: sizeItem))
    #expect(!sizeColumn.isHidden)

    let oldSort = table.sortDescriptors
    table.sortDescriptors = [NSSortDescriptor(key: "size", ascending: false)]
    coordinator.tableView(table, sortDescriptorsDidChange: oldSort)
    #expect(pane.currentSort == SearchSort(column: "size", ascending: false))

    pane.viewMode = 1
    coordinator.menuNeedsUpdate(menu)
    #expect(menu.items.isEmpty)
}
