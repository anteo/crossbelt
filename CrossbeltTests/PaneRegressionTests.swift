import AppKit
import Foundation
import Testing
@testable import Crossbelt

@MainActor
func waitForPane(_ condition: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(10))
    }
    return true
}

@Test @MainActor func sidebarFolderTreeRestoresExpandedBranchesAndRevealsNavigation() async throws {
    let suite = "CrossbeltTests.SidebarFolders.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory().standardizedFileURL
    defer { try? FileManager.default.removeItem(at: root) }
    let branch = root.appending(path: "Branch", directoryHint: .isDirectory)
    let leaf = branch.appending(path: "Leaf", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
    let systems = FileSystems()
    let tree = SidebarFolderTree(root: root, defaults: defaults)
    try #require(tree.rows(showHidden: false).first?.isExpanded == true)

    tree.reveal(leaf, showHidden: false)
    let restored = SidebarFolderTree(root: root, defaults: defaults)
    await restored.loadChildren(of: root, showHidden: false, fileSystems: systems)
    try #require(restored.rows(showHidden: false).first { $0.url == branch }?.isExpanded == true)
    await restored.loadChildren(of: branch, showHidden: false, fileSystems: systems)
    #expect(restored.rows(showHidden: false).map(\.url) == [root, branch, leaf])
    #expect(restored.rows(showHidden: false).map(\.depth) == [0, 1, 2])
    #expect(!restored.contains(URL(fileURLWithPath: root.path + "-other", isDirectory: true)))

    let pane = PaneModel(url: root, fileSystems: systems, sortDefaults: defaults)
    pane.showHidden = false
    pane.navigate(to: leaf)
    try #require(await waitForPane { pane.sidebarFolderSnapshot != nil })
    let snapshot = try #require(pane.sidebarFolderSnapshot)
    restored.apply(snapshot)
    #expect(restored.rows(showHidden: false).first { $0.url == leaf }?.isExpandable == false)
    restored.toggle(branch)
    #expect(restored.rows(showHidden: false).map(\.url) == [root, branch])

    let another = root.appending(path: "Another", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: another, withIntermediateDirectories: false)
    restored.reveal(another, showHidden: false)
    #expect(restored.rows(showHidden: false).first?.needsListing == true)
    await restored.loadChildren(of: root, showHidden: false, fileSystems: systems)
    #expect(restored.rows(showHidden: false).map(\.url) == [root, another, branch])
}

@Test @MainActor func sidebarFolderTreeUsesTheHiddenFileSettingAndOnlyListsFolders() async throws {
    let suite = "CrossbeltTests.SidebarHiddenFolders.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory().standardizedFileURL
    defer { try? FileManager.default.removeItem(at: root) }
    let visible = root.appending(path: "Visible", directoryHint: .isDirectory)
    let hidden = root.appending(path: ".Hidden", directoryHint: .isDirectory)
    for folder in [visible, hidden] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    try Data().write(to: root.appending(path: "File.txt"))
    let tree = SidebarFolderTree(root: root, defaults: defaults)
    let systems = FileSystems()

    await tree.loadChildren(of: root, showHidden: false, fileSystems: systems)
    #expect(tree.rows(showHidden: false).map(\.url) == [root, visible])
    await tree.loadChildren(of: root, showHidden: true, fileSystems: systems)
    #expect(Set(tree.rows(showHidden: true).map(\.url)) == [root, hidden, visible])
    #expect(tree.rows(showHidden: false).map(\.url) == [root, visible])
}

@Test @MainActor func paneRestoresTheViewAndSortOfEachLocalFolder() throws {
    let suite = "CrossbeltTests.FolderView.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appending(path: "First", directoryHint: .isDirectory)
    let second = root.appending(path: "Second", directoryHint: .isDirectory)
    for folder in [first, second] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    let pane = PaneModel(url: first, fileSystems: FileSystems(), sortDefaults: defaults)
    pane.viewMode = 2
    pane.sort(by: "modified", ascending: false)
    let firstSort = pane.currentSort
    pane.navigate(to: second)
    pane.viewMode = 1
    pane.sort(by: "size", ascending: true)
    let secondSort = pane.currentSort

    pane.goBack()
    #expect(pane.viewMode == 2)
    #expect(pane.currentSort == firstSort)
    #expect(defaults.string(forKey: "sortKey") == secondSort.column)
    pane.goForward()
    #expect(pane.viewMode == 1)
    #expect(pane.currentSort == secondSort)

    let reopened = PaneModel(url: first, fileSystems: FileSystems(), sortDefaults: defaults)
    #expect(reopened.viewMode == 2)
    #expect(reopened.currentSort == firstSort)
}

@Test @MainActor func restoredFolderTabKeepsValidColumnPathsAndClampsTheActiveColumn() async throws {
    let root = try temporaryDirectory().resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let child = root.appending(path: "First", directoryHint: .isDirectory)
    let grandchild = child.appending(path: "Second", directoryHint: .isDirectory)
    let sibling = root.appending(path: "Sibling", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: grandchild, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)
    let saved = try #require(AppModel.RestoredFolderTab(index: 1, path: root.path,
                                                       columnPaths: [child.path, grandchild.path, sibling.path], activeColumn: 3))
    #expect(saved.columns == [child, grandchild])
    let activeColumn = try #require(saved.activeColumn)
    #expect(activeColumn == 2)

    let suite = "CrossbeltTests.ColumnView.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let systems = FileSystems()
    let pane = PaneModel(url: saved.url, fileSystems: systems, sortDefaults: defaults)
    pane.restoreColumnView(folders: saved.columns, activeColumn: activeColumn)
    try #require(await waitForPane { !pane.isAwaitingFolder })
    #expect(pane.viewMode == 2)
    let listedChild = try #require(pane.items.first { $0.name == "First" }?.url)
    #expect(pane.columns.picked[0] == listedChild)
    let listing = try #require(try await systems.list(listedChild, hidden: false))
    pane.columns.applyListing(listing, for: .init(url: listedChild, showHidden: false), in: pane)
    let listedGrandchild = try #require(listing.items.first { $0.name == "Second" }?.url)
    #expect(pane.columns.picked[1] == listedGrandchild)
    #expect(pane.browsingDirectory == listedGrandchild)
}

@Test @MainActor func longUndoAndRedoAppearInTheOperationsListUntilCompletion() async throws {
    let app = AppModel()
    let undoGate = DispatchSemaphore(value: 0)
    let redoGate = DispatchSemaphore(value: 0)
    defer { undoGate.signal(); redoGate.signal() }
    let title = "Fixture"
    let undo: @Sendable () -> String? = { undoGate.wait(timeout: .now() + 8) == .success ? nil : "Timed out waiting to undo" }
    let redo: @Sendable () -> String? = { redoGate.wait(timeout: .now() + 8) == .success ? nil : "Timed out waiting to redo" }
    app.pushUndo(title, work: FileUndoWork(undo: undo, redo: redo))

    for (undoing, key, gate) in [(true, "Undoing %@", undoGate), (false, "Redoing %@", redoGate)] {
        app.performHistoryStep(undoing: undoing)
        try #require(await waitForPane { app.transfers.hasVisibleActive })
        let job = try #require(app.transfers.runningJobs.first)
        #expect(job.title == L10n.format(key, title))
        #expect(!job.canCancel)
        gate.signal()
        try #require(await waitForPane {
            let historyUpdated = undoing ? app.redoSteps.last?.title == title : app.undoSteps.last?.title == title
            return historyUpdated && app.transfers.runningJobs.isEmpty
        })
    }
}

@Test @MainActor func paneRecognizesDedicatedAndFnNavigationKeys() throws {
    let keys: [(character: Int, dedicated: UInt16, arrow: UInt16, key: PaneNavigationKey)] = [
        (NSHomeFunctionKey, 115, 123, .home),
        (NSEndFunctionKey, 119, 124, .end),
        (NSPageUpFunctionKey, 116, 126, .pageUp),
        (NSPageDownFunctionKey, 121, 125, .pageDown)
    ]
    for (character, dedicated, arrow, key) in keys {
        let text = String(try #require(UnicodeScalar(character)))
        let fnEvent = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0,
                                                   windowNumber: 0, context: nil, characters: text,
                                                   charactersIgnoringModifiers: text, isARepeat: false, keyCode: arrow))
        let dedicatedEvent = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                          windowNumber: 0, context: nil, characters: "",
                                                          charactersIgnoringModifiers: "", isARepeat: false, keyCode: dedicated))
        #expect(PaneNavigationKey(fnEvent) == key)
        #expect(PaneNavigationKey(dedicatedEvent) == key)
    }
}

@Test @MainActor func panePagesByVisibleRowsAndExtendsSelectionToEitherEnd() throws {
    let items = (0..<12).map { FileItem(reference: FileReference(URL(filePath: "/test/\($0)")), isDirectory: false) }
    let gridPage = try #require(PaneNavigationKey.pageDown.selectionMovement(columns: 3, pageRows: 2))
    let columnPage = try #require(PaneNavigationKey.pageUp.selectionMovement(columns: 1, pageRows: 2))
    #expect(gridPage.destination(from: 1, count: items.count) == 7)
    #expect(gridPage.destination(from: 9, count: items.count) == 11)
    #expect(columnPage.destination(from: 7, count: items.count) == 5)
    #expect(columnPage.destination(from: nil, count: 0) == nil)

    var cursor = FileSelectionCursor()
    cursor.reset(to: items[7].url)
    let end = try #require(PaneNavigationKey.end.selectionMovement(columns: 3, pageRows: 2))
    let extendedSelection = cursor.move(in: items, using: end, extending: true, selection: [items[7].url])
    let extended = try #require(extendedSelection)
    #expect(extended == Set(items[7...].map(\.url)))
    let home = try #require(PaneNavigationKey.home.selectionMovement(columns: 3, pageRows: 2))
    let reversed = cursor.move(in: items, using: home, extending: true, selection: extended)
    #expect(reversed == Set(items[...7].map(\.url)))
    #expect(cursor.position == items[0].url)
}

@Test @MainActor func reorderingTabsPreservesTheSelectedTab() {
    let fileSystems = FileSystems()
    let group = PaneGroup(fileSystems: fileSystems)
    group.newTab()
    group.newTab()
    let first = group.tabs[0]
    let second = group.tabs[1]
    let third = group.tabs[2]
    group.selected = 1

    #expect(group.moveTab(first.id, onto: third.id))
    #expect(group.tabs.map(\.id) == [second.id, third.id, first.id])
    #expect(group.current === second)

    #expect(group.moveTab(second.id, onto: first.id))
    #expect(group.tabs.map(\.id) == [third.id, first.id, second.id])
    #expect(group.current === second)

    let otherGroup = PaneGroup(fileSystems: fileSystems)
    #expect(!group.moveTab(otherGroup.current.id, onto: third.id))
    #expect(group.tabs.map(\.id) == [third.id, first.id, second.id])
    #expect(group.current === second)
}

@Test @MainActor func newTabCommandUsesTheRequestedPane() {
    let app = AppModel()
    app.dual = true
    app.activeIndex = 0
    let left = app.groups[0]
    let right = app.groups[1]
    let original = right.current

    #expect(CommandCatalog["newTab"].perform(in: CommandContext(app: app, sourcePane: original)))
    #expect(left.tabs.count == 1)
    #expect(right.tabs.count == 2)
    #expect(right.current !== original)
    #expect(right.current.currentURL == original.currentURL)
    #expect(app.active === right.current)
}

@Test(arguments: ["untitled.txt", "notes", "notes.md"])
@MainActor func newFileCanKeepOrChangeItsDefaultName(_ proposed: String) async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let app = AppModel()
    let pane = app.active
    pane.navigate(to: root)
    let loaded = try await waitForPane { !pane.isAwaitingFolder }
    try #require(loaded)

    let command = try #require(CommandCatalog.all.first { $0.id == "newFile" })
    #expect(command.canRun(in: CommandContext(app: app)))
    let menu = FileContextMenu.make(app: app, pane: pane, items: [])
    #expect(Array(menu.items.prefix(2).map(\.title)) == ["New Folder", "New File"])
    command.perform(in: CommandContext(app: app))

    let editing = try await waitForPane { app.renameRequest(in: pane) != nil }
    try #require(editing)
    let request = try #require(app.renameRequest(in: pane))
    let initial = root.appending(path: "untitled.txt")
    #expect(request.url == initial)
    #expect(pane.selection == [initial])
    #expect(try Data(contentsOf: initial).isEmpty)
    app.commitRename(request, name: proposed)

    let final = root.appending(path: proposed == "notes" ? "notes.txt" : proposed)
    let expectedHistory = final == initial ? "Undo New File" : "Undo Rename"
    let finished = try await waitForPane { app.undoTitle == expectedHistory }
    try #require(finished)
    #expect(try Data(contentsOf: final).isEmpty)
    #expect(app.renameRequest(in: pane) == nil)
    #expect(FileManager.default.fileExists(atPath: initial.path) == (final == initial))
}

@Suite @MainActor struct LinkCommandTests {
    private final class ContextMenuTable: PaneTableView {
        override var clickedRow: Int { 0 }
    }

    @Test func openingTheLeftFileMenuMovesKeyboardFocusFromTheRightPane() async throws {
        let app = AppModel()
        app.dual = true
        app.activeIndex = 1
        let left = app.groups[0].current
        let right = app.groups[1].current
        left.viewMode = 0
        let items = ["one", "two"].map { FileItem(reference: FileReference(URL(filePath: "/test/\($0)")), isDirectory: false) }
        let view = FileTableView(pane: left, app: app, navigationGeneration: left.navigationGeneration,
                                 fileMetadataRevision: left.fileMetadataRevision, metadataSources: [], scriptHelpers: "",
                                 items: items, selection: [], renameRequest: nil, folderToReveal: nil,
                                 selectionColor: nil, sort: left.currentSort, nameLeadingInset: 0, scale: 1,
                                 striped: false, compact: false, iconSize: 17, showExtensions: true,
                                 previews: false, themed: false, tint: FolderTint("multi"), loading: [])
        let coordinator = view.makeCoordinator()
        let frame = NSRect(x: 0, y: 0, width: 400, height: 180)
        let table = ContextMenuTable(frame: frame)
        let rightTable = PaneTableView(frame: frame)
        coordinator.items = items
        coordinator.table = table
        table.dataSource = coordinator
        table.delegate = coordinator
        table.allowsMultipleSelection = true
        table.addPaneColumn("name", title: "Name", width: 180, minWidth: 140)
        table.reloadData()
        table.selectRowIndexes([0, 1], byExtendingSelection: false)

        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSStackView(views: [table.makePaneScrollView(), rightTable.makePaneScrollView()])
        defer { window.close() }
        table.paneFocus.update(app: app, pane: left, view: table)
        rightTable.paneFocus.update(app: app, pane: right, view: rightTable)
        try #require(window.makeFirstResponder(rightTable))

        coordinator.menuNeedsUpdate(NSMenu())
        table.paneFocus.update(app: app, pane: left, view: table)

        #expect(app.active === left)
        #expect(left.selection == Set(items.map(\.url)))
        #expect(try await waitForPane { window.firstResponder === table })
    }

    @Test(arguments: ["makeAliasHere", "makeAliasInOtherPane", "makeSymlinkHere", "makeSymlinkInOtherPane"], [0, 1])
    func linkCommandsCreateAndSelectTheRequestedLink(_ id: String, _ sourceIndex: Int) async throws {
        let root = try temporaryDirectory()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let directories = ["left", "right"].map { root.appending(path: $0, directoryHint: .isDirectory) }
        for directory in directories { try fm.createDirectory(at: directory, withIntermediateDirectories: false) }
        let source = directories[sourceIndex].appending(path: "report.txt")
        try Data([1]).write(to: source)

        let app = AppModel()
        app.dual = true
        app.activeIndex = sourceIndex
        let panes = app.groups.map(\.current)
        for (pane, directory) in zip(panes, directories) { pane.navigate(to: directory) }
        let loaded = try await waitForPane { panes.allSatisfy { !$0.isAwaitingFolder } }
        try #require(loaded)
        let sourcePane = panes[sourceIndex]
        sourcePane.selection = [source]
        let isAlias = id.hasPrefix("makeAlias")
        let inOtherPane = id.hasSuffix("InOtherPane")
        let destinationIndex = inOtherPane ? 1 - sourceIndex : sourceIndex
        let destination = panes[destinationIndex]
        app.activeIndex = destinationIndex
        let initialDestinationFocus = destination.contentFocusRequest
        let folder = directories[destinationIndex]
        let stem = inOtherPane ? "report" : (isAlias ? "report alias" : "report link")
        let preferred = folder.appending(path: "\(stem).txt")
        let hasCollision = sourceIndex == 1
        let missing = folder.appending(path: "missing.txt")
        if hasCollision { try fm.createSymbolicLink(at: preferred, withDestinationURL: missing) }
        let expected = hasCollision ? folder.appending(path: "\(stem) 2.txt") : preferred

        let command = CommandCatalog[id]
        let context = CommandContext(app: app, sourcePane: sourcePane, selection: [FileItem(url: source)])
        try #require(command.perform(in: context))
        let created = try await waitForPane { app.undoTitle != nil || app.alert != nil }
        try #require(created)
        #expect(app.alert == nil)
        let watch = try #require(destination.directoryWatches.first)
        let watcher = Task { await destination.watchDirectory(watch) }
        defer { watcher.cancel() }

        let listed = try await waitForPane { destination.items.contains { $0.reference.sameLocation(as: expected) } }
        try #require(listed)
        let link = try #require(destination.items.first { $0.reference.sameLocation(as: expected) })
        #expect(destination.selection == [link.url])
        #expect(app.renameRequest(in: destination) == nil)
        #expect(app.active === destination)
        #expect(destination.contentFocusRequest == initialDestinationFocus + (inOtherPane ? 1 : 0))
        if inOtherPane { #expect(sourcePane.selection == [source]) }
        let properties = try expected.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
        #expect(properties.isSymbolicLink == !isAlias)
        if isAlias { #expect(properties.isAliasFile == true) }
        let linkTarget = try #require(link.localLinkDestination)
        #expect(linkTarget.resolvingSymlinksInPath() == source.resolvingSymlinksInPath())
        if hasCollision { #expect(try fm.destinationOfSymbolicLink(atPath: preferred.path) == missing.path) }
    }
}

@Suite @MainActor struct FileAccessColumnTests {
    @Test func enablingAccessColumnsLoadsLocalValuesAndDetectsPermissionChanges() async throws {
        let defaults = UserDefaults.standard
        let keys = ["fileColumns", "tagsColumnAdded", "sortKey"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        defaults.removeObject(forKey: "fileColumns")
        defaults.set(true, forKey: "tagsColumnAdded")
        defaults.set("name", forKey: "sortKey")
        #expect(FileTableView.Coordinator.visibleColumns().isDisjoint(with: FileAccessMetadata.columns))

        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "report.txt")
        try Data().write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let provider = LocalFileSystem()
        let reference = FileReference(directory)
        let hidden = try #require(try await provider.list(reference, hidden: false, unlessUnchanged: nil))
        #expect(hidden.items.first?.access == nil)

        let app = AppModel()
        for id in FileAccessMetadata.columns {
            #expect(CommandCatalog["fileColumn"].perform(in: CommandContext(app: app, text: id)))
        }
        #expect(FileAccessMetadata.columns.isSubset(of: Set(defaults.stringArray(forKey: "fileColumns") ?? [])))
        #expect(FileAccessMetadata.columns.isSubset(of: FileTableView.Coordinator.visibleColumns()))
        let listed = try #require(try await provider.list(reference, hidden: false, unlessUnchanged: hidden.signature))
        let access = try #require(listed.items.first?.access)

        let ls = Process()
        ls.executableURL = URL(filePath: "/bin/ls")
        ls.arguments = ["-ld", file.path]
        let output = Pipe()
        ls.standardOutput = output
        try ls.run()
        let fields = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(whereSeparator: \.isWhitespace)
        ls.waitUntilExit()
        try #require(ls.terminationStatus == 0 && fields.count >= 4)
        #expect(access.permissionsText == "\(fields[0].dropFirst().prefix(9)) (640)")
        #expect(access.owner == String(fields[2]))
        #expect(access.group == String(fields[3]))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let changed = try #require(try await provider.list(reference, hidden: false, unlessUnchanged: listed.signature))
        #expect(changed.items.first?.access?.permissionsText == "rw------- (600)")
    }

    @Test func accessColumnsSortByTheirValues() {
        let first = FileItem(reference: FileReference(URL(filePath: "/first")), isDirectory: false,
                             access: FileAccessMetadata(mode: 0o4750, owner: "anna", group: "staff"))
        let second = FileItem(reference: FileReference(URL(filePath: "/second")), isDirectory: false,
                              access: FileAccessMetadata(mode: 0o644, owner: "boris", group: "admin"))
        #expect(first.access?.permissionsText == "rwsr-x--- (4750)")
        for (key, earliest) in [("permissions", second), ("owner", first), ("group", second)] {
            let order = FileTableView.Coordinator.comparator(for: key, ascending: true)
            #expect([first, second].sorted(using: [order]).first == earliest)
        }
    }
}

@Test @MainActor func marqueeSelectsItemsIntersectingAnUpwardDrag() {
    let first = URL(fileURLWithPath: "/first")
    let second = URL(fileURLWithPath: "/second")
    let third = URL(fileURLWithPath: "/third")
    let frames = [
        first: [CGRect(x: 0, y: 0, width: 100, height: 24)],
        second: [CGRect(x: 0, y: 24, width: 100, height: 24)],
        third: [CGRect(x: 0, y: 48, width: 100, height: 24)]
    ]
    let start = CGPoint(x: 50, y: 100)
    let expanded = PaneMarqueeDrag(start: start, end: CGPoint(x: 50, y: 30), modifiers: [], finished: false)
    let contracted = PaneMarqueeDrag(start: start, end: CGPoint(x: 50, y: 60), modifiers: [], finished: false)
    let released = PaneMarqueeDrag(start: start, end: contracted.end, modifiers: [], finished: true)

    #expect(expanded.selection(in: frames, startingWith: [first]) == [second, third])
    #expect(contracted.selection(in: frames, startingWith: [first]) == [third])
    #expect(released.selection(in: frames, startingWith: [first]) == [third])
}

@Test @MainActor func marqueeUsesTheExistingSelectionForCommandAndShift() {
    let first = URL(fileURLWithPath: "/first")
    let second = URL(fileURLWithPath: "/second")
    let third = URL(fileURLWithPath: "/third")
    let frames = [
        first: [CGRect(x: 0, y: 0, width: 48, height: 48)],
        second: [CGRect(x: 56, y: 0, width: 48, height: 48)],
        third: [CGRect(x: 112, y: 0, width: 48, height: 48)]
    ]
    let start = CGPoint(x: 50, y: 60)
    let end = CGPoint(x: 130, y: 20)
    let toggle = PaneMarqueeDrag(start: start, end: end, modifiers: .command, finished: true)
    let extend = PaneMarqueeDrag(start: start, end: end, modifiers: .shift, finished: true)

    #expect(toggle.selection(in: frames, startingWith: [first, second]) == [first, third])
    #expect(extend.selection(in: frames, startingWith: [first, second]) == [first, second, third])
}

@Test @MainActor func marqueeSelectsAnIconOrNameWithoutFillingTheGap() {
    let file = URL(fileURLWithPath: "/photo.jpg")
    let frames = [file: [CGRect(x: 24, y: 0, width: 40, height: 40), CGRect(x: 8, y: 44, width: 72, height: 16)]]

    let icon = PaneMarqueeDrag(start: CGPoint(x: 0, y: 10), end: CGPoint(x: 30, y: 20), modifiers: [], finished: true)
    let gap = PaneMarqueeDrag(start: CGPoint(x: 0, y: 41), end: CGPoint(x: 88, y: 43), modifiers: [], finished: true)
    let name = PaneMarqueeDrag(start: CGPoint(x: 0, y: 48), end: CGPoint(x: 16, y: 58), modifiers: [], finished: true)

    #expect(icon.selection(in: frames, startingWith: []) == [file])
    #expect(gap.selection(in: frames, startingWith: []).isEmpty)
    #expect(name.selection(in: frames, startingWith: []) == [file])
}

@Test @MainActor func aBackgroundDragEndsTheMarqueeInsteadOfClickingOrDraggingAFile() throws {
    let frame = NSRect(x: 0, y: 0, width: 200, height: 200)
    let view = PaneItemInteraction.ItemView(frame: frame)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer { window.close() }

    func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 0, clickCount: 1, pressure: 1))
    }

    var updates: [PaneMarqueeDrag] = []
    var clicks = 0
    var fileDrags = 0
    view.marquee = { if let update = $0 { updates.append(update) } }
    view.select = { _ in clicks += 1 }
    view.dragURLs = { fileDrags += 1; return [] }

    let start = CGPoint(x: 20, y: 30)
    let end = CGPoint(x: 100, y: 110)
    view.mouseDown(with: try event(.leftMouseDown, at: start))
    view.mouseUp(with: try event(.leftMouseUp, at: start))
    #expect(clicks == 1)
    #expect(updates.isEmpty)

    view.mouseDown(with: try event(.leftMouseDown, at: start))
    view.mouseDragged(with: try event(.leftMouseDragged, at: end))
    view.mouseUp(with: try event(.leftMouseUp, at: end))
    #expect(updates.map(\.finished) == [false, true])
    let last = try #require(updates.last)
    #expect(last.rect.width == 80)
    #expect(last.rect.height == 80)
    #expect(clicks == 1)
    #expect(fileDrags == 0)
}

@MainActor
private final class PaneBackgroundRows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var count = 2

    func numberOfRows(in tableView: NSTableView) -> Int { count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        NSTableCellView()
    }
}

@Test @MainActor func fileListKeepsKeyboardSelectionVisibleDuringRepeatedArrows() throws {
    let app = AppModel()
    let pane = app.active
    pane.viewMode = 0
    let items = (0..<565).map {
        FileItem(reference: FileReference(URL(filePath: "/test/photo-\($0).jpg")), isDirectory: false)
    }
    let view = FileTableView(pane: pane, app: app, navigationGeneration: pane.navigationGeneration,
                             fileMetadataRevision: pane.fileMetadataRevision, metadataSources: [], scriptHelpers: "",
                             items: items, selection: [], renameRequest: nil, folderToReveal: nil,
                             selectionColor: nil, sort: pane.currentSort, nameLeadingInset: 0, scale: 1,
                             striped: true, compact: false, iconSize: 17, showExtensions: true,
                             previews: false, themed: false, tint: FolderTint("multi"), loading: [])
    let coordinator = view.makeCoordinator()
    coordinator.items = items
    let frame = NSRect(x: 0, y: 0, width: 360, height: 170)
    let table = QLTableView(frame: frame)
    coordinator.table = table
    table.qlSource = coordinator
    table.dataSource = coordinator
    table.delegate = coordinator
    table.configurePaneRows()
    table.updatePaneRows(height: 25, striped: true)
    table.addPaneColumn("name", title: "Name", width: 300, minWidth: 140)

    let scroll = table.makePaneScrollView()
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = scroll
    defer { window.close() }
    table.reloadData()
    scroll.layoutSubtreeIfNeeded()
    table.selectRowIndexes([0], byExtendingSelection: false)
    let header = try #require(table.headerView)

    func key(_ keyCode: UInt16, character: String, modifiers: NSEvent.ModifierFlags = [], repeated: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: character,
                                     charactersIgnoringModifiers: character, isARepeat: repeated, keyCode: keyCode))
    }

    func move(with event: NSEvent, to row: Int) {
        table.keyDown(with: event)
        #expect(table.selectedRow == row)
        #expect(pane.selection == [items[row].url])
        let frame = table.rect(ofRow: row)
        #expect(frame.minY >= table.visibleRect.minY - 1)
        #expect(frame.minY >= table.convert(header.bounds, from: header).maxY - 1)
        #expect(frame.maxY <= table.visibleRect.maxY + 1)
    }

    let down = try key(125, character: "\u{F701}", repeated: true)
    let up = try key(126, character: "\u{F700}", repeated: true)
    let home = try key(115, character: "\u{F729}")
    for row in 1...35 { move(with: down, to: row) }
    move(with: home, to: 0)
    move(with: up, to: 0)
    for row in 1...35 { move(with: down, to: row) }
    for row in (0..<35).reversed() { move(with: up, to: row) }

    let fnDown = try key(125, character: "\u{F72D}", modifiers: .function)
    let fnUp = try key(126, character: "\u{F72C}", modifiers: .function)
    let fnRight = try key(124, character: "\u{F72B}", modifiers: .function)
    let fnLeft = try key(123, character: "\u{F729}", modifiers: .function)
    table.keyDown(with: fnDown)
    #expect(table.selectedRow > 1)
    move(with: fnUp, to: 0)
    move(with: fnRight, to: items.count - 1)
    move(with: fnLeft, to: 0)
}

@Test @MainActor func closedQuickLookDoesNotResolveSelectedFiles() {
    let commands = FilePaneCommands()
    var targetLookups = 0
    commands.target = {
        targetLookups += 1
        return nil
    }
    commands.reloadPreview()
    #expect(targetLookups == 0)
}

@Test @MainActor func fileTableUpdatesMetadataWithoutReloadingIcons() throws {
    let folder = FileItem(reference: FileReference(URL(filePath: "/test/folder")), isDirectory: true)
    let file = FileItem(reference: FileReference(URL(filePath: "/test/file.png")), isDirectory: false)
    var sizedFolder = folder
    sizedFolder.size = 1024
    sizedFolder.sizeCalculated = true
    var changedFile = file
    changedFile.tags = ["New"]
    changedFile.size = 2048

    let updates = try #require(FileTableView.Coordinator.columnUpdates(
        from: [folder, file], to: [sizedFolder, changedFile], oldLoading: [], loading: [], previews: false
    ))
    #expect(updates == ["size": IndexSet([0, 1]), "tags": IndexSet(integer: 1)])

    let previews = try #require(FileTableView.Coordinator.columnUpdates(
        from: [folder, file], to: [sizedFolder, changedFile], oldLoading: [], loading: [], previews: true
    ))
    #expect(previews["name"] == IndexSet(integer: 1))

    #expect(FileTableView.Coordinator.columnUpdates(
        from: [folder, file], to: [file, folder], oldLoading: [], loading: [], previews: false
    ) == nil)
}

@Test @MainActor func fileTableShowsMetadataAsItArrivesAndIgnoresItAfterNavigation() async throws {
    let root = try temporaryDirectory()
    let resume = root.appending(path: "resume")
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appending(path: "destination", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let app = AppModel()
    let pane = app.active
    pane.navigate(to: root)
    var items: [FileItem] = []
    for name in ["first.txt", "second.txt", "cached.txt"] {
        let url = root.appending(path: name)
        try Data().write(to: url)
        items.append(try await pane.fileSystems.item(at: url))
    }
    var source = MetadataSourceDefinition()
    source.name = "Streaming test source"
    source.extensions = "txt"
    let field = MetadataSourceDefinition.Field(key: "label", name: "Label")
    source.fields = [field]
    source.script = #"""
    extract() {
        if [[ "${1:t}" == second.txt ]]; then
            for attempt in {1..250}; do
                [[ -f "${1:h}/resume" ]] && break
                /bin/sleep 0.02
            done
            [[ -f "${1:h}/resume" ]] || return 1
        fi
        crossbelt_meta_set label "${1:t:r} ready"
    }
    crossbelt_meta_each extract
    """#
    let cached = try #require(items.last)
    let warmed = await pane.fileSystems.fileMetadata(for: [cached], using: source, helpers: "")
    #expect(warmed[cached.url]?["label"]?.display == "cached ready")
    let filler = (0..<24).map { index in
        FileItem(reference: FileReference(root.appending(path: "folder-\(index)")), isDirectory: true)
    }
    let rows = Array(items.dropLast()) + filler + [cached]
    let view = FileTableView(pane: pane, app: app, navigationGeneration: pane.navigationGeneration,
                             fileMetadataRevision: pane.fileMetadataRevision, metadataSources: [source], scriptHelpers: "",
                             items: rows, selection: [], renameRequest: nil, folderToReveal: nil,
                             selectionColor: nil, sort: pane.currentSort, nameLeadingInset: 0, scale: 1,
                             striped: false, compact: false, iconSize: 17, showExtensions: true,
                             previews: false, themed: false, tint: FolderTint("multi"), loading: [])
    let coordinator = view.makeCoordinator()
    coordinator.items = rows
    let frame = NSRect(x: 0, y: 0, width: 400, height: 180)
    let table = PaneTableView(frame: frame)
    coordinator.table = table
    table.dataSource = coordinator
    table.delegate = coordinator
    coordinator.updateMetadataColumns(in: table)
    coordinator.updateMetadataSortAvailability(in: table)
    #expect(table.tableColumns.first?.sortDescriptorPrototype?.key == source.columnID(for: field))
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = table.makePaneScrollView()
    defer {
        coordinator.cancelMetadata()
        window.close()
    }
    table.reloadData()
    window.contentView?.layoutSubtreeIfNeeded()
    let cachedRow = rows.count - 1
    table.scrollRowToVisible(cachedRow)
    let cachedCell = try #require(table.view(atColumn: 0, row: cachedRow, makeIfNecessary: true) as? NSTableCellView)
    #expect(table.visibleRect.intersects(table.rect(ofRow: cachedRow)))
    #expect(cachedCell.textField?.stringValue == "cached ready")

    table.scrollRowToVisible(0)
    let first = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView)
    let second = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSTableCellView)
    coordinator.updateVisibleMetadata()
    try #require(try await waitForPane { first.textField?.stringValue == "first ready" })
    #expect(second.textField?.stringValue == "—")
    try #require(try await waitForPane { pane.showsMetadataReading })
    #expect(!pane.readingMetadataSort)

    // Let the old request complete before SwiftUI replaces the visible rows.
    pane.navigate(to: destination)
    #expect(!pane.showsMetadataReading)
    try Data().write(to: resume)
    let results = await pane.fileSystems.fileMetadata(for: items, using: source, helpers: "")
    #expect(results[items[1].url]?["label"]?.display == "second ready")
    try await Task.sleep(for: .milliseconds(100))
    #expect(second.textField?.stringValue == "—")
}

@Test @MainActor func metadataStatusWaitsAndStaysVisibleUntilBothReadsFinish() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let systems = FileSystems()
    let pane = PaneModel(url: root, fileSystems: systems)
    var source = MetadataSourceDefinition()
    source.name = "Metadata status fixture"
    source.extensions = "txt"
    source.fields = [.init(key: "label", name: "Label")]
    source.script = #"""
    extract_status_fixture() {
        local gate="${1:r}.resume"
        : > "${1:r}.started"
        for attempt in {1..300}; do
            [[ -f "$gate" ]] && break
            /bin/sleep 0.02
        done
        [[ -f "$gate" ]] || return 1
        crossbelt_meta_set label ready
    }
    crossbelt_meta_each extract_status_fixture
    """#
    let firstURL = root.appending(path: "first.txt")
    let secondURL = root.appending(path: "second.txt")
    for url in [firstURL, secondURL] { try Data().write(to: url) }
    let first = try await systems.item(at: firstURL)
    let second = try await systems.item(at: secondURL)
    let requestedAt = ContinuousClock.now
    let firstRead = Task { await pane.readFileMetadata(for: [first], using: source, helpers: "", priority: .visible) { _ in } }
    let secondRead = Task { await pane.readFileMetadata(for: [second], using: source, helpers: "", priority: .visible) { _ in } }
    defer { firstRead.cancel(); secondRead.cancel() }

    try #require(try await waitForPane {
        ["first.started", "second.started"].allSatisfy { FileManager.default.fileExists(atPath: root.appending(path: $0).path) }
    })
    try #require(try await waitForPane { pane.showsMetadataReading })
    #expect(ContinuousClock.now - requestedAt >= .milliseconds(150))

    try Data().write(to: root.appending(path: "first.resume"))
    await firstRead.value
    #expect(pane.showsMetadataReading)
    try Data().write(to: root.appending(path: "second.resume"))
    await secondRead.value
    #expect(!pane.showsMetadataReading)
}

@Test @MainActor func metadataSortReordersWhileReadingAndCanBeStoppedAndResumed() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "CrossbeltTests.MetadataSort.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MetadataSourceStore(defaults: defaults)
    var source = MetadataSourceDefinition()
    source.name = "Sort fixture"
    source.extensions = "txt"
    let field = MetadataSourceDefinition.Field(key: "rating", name: "Rating", type: .integer)
    source.fields = [field]
    source.script = #"""
    extract_sort_fixture() {
        case "${1:t}" in
            a.txt) crossbelt_meta_set rating 10 ;;
            b.txt) crossbelt_meta_set rating 2 ;;
            z.txt)
                for attempt in {1..300}; do
                    [[ -f "${1:h}/resume" ]] && break
                    /bin/sleep 0.02
                done
                [[ -f "${1:h}/resume" ]] || return 1
                crossbelt_meta_set rating 1 ;;
        esac
    }
    crossbelt_meta_each extract_sort_fixture
    """#
    store.save(source)

    let names = ["a.txt", "b.txt", "z.txt"] + (0..<562).map { "missing-\($0).txt" }
    for name in names { try Data().write(to: root.appending(path: name)) }
    let pane = PaneModel(url: root, fileSystems: FileSystems(), metadataSources: store,
                         externalTools: ExternalToolStore(defaults: defaults), sortDefaults: defaults)
    try #require(try await waitForPane { pane.items.count == names.count })
    let selected = try #require(pane.items.first { $0.name == "a.txt" }).url
    pane.selection = [selected]
    let column = source.columnID(for: field)
    pane.sort(by: column, ascending: true)
    let request = try #require(pane.metadataSortRequest)
    #expect(Set(request.files.map(\.name)) == Set(names))
    // Keep the delayed file after the first two results regardless of directory enumeration order.
    let files = request.files.sorted { $0.name < $1.name }
    let task = Task { await pane.readMetadataSort(.init(scope: request.scope, files: files, attempt: request.attempt)) }
    defer { task.cancel() }
    try #require(try await waitForPane { pane.visibleFiles().prefix(2).map(\.name) == ["b.txt", "a.txt"] })
    #expect(pane.readingMetadataSort)
    #expect(pane.selection == [selected])

    pane.stopMetadataSort()
    await task.value
    #expect(!pane.readingMetadataSort)
    #expect(pane.metadataSortRequest == nil)
    #expect(pane.visibleFiles().prefix(2).map(\.name) == ["b.txt", "a.txt"])

    pane.sort(by: column, ascending: false)
    let resumed = try #require(pane.metadataSortRequest)
    #expect(pane.currentSort.ascending)
    try Data().write(to: root.appending(path: "resume"))
    await pane.readMetadataSort(resumed)
    #expect(pane.visibleFiles().prefix(3).map(\.name) == ["z.txt", "b.txt", "a.txt"])
    let ordered = pane.visibleFiles()
    let nextSelection = try #require(ordered.first).url
    pane.selection = [nextSelection]
    let sameOrder = pane.visibleFiles()
    #expect(ordered.withUnsafeBufferPointer { previous in
        sameOrder.withUnsafeBufferPointer { $0.baseAddress == previous.baseAddress }
    })
    pane.sort(by: column, ascending: false)
    #expect(pane.visibleFiles().prefix(3).map(\.name) == ["a.txt", "b.txt", "z.txt"])
    #expect(pane.selection == [nextSelection])
}

@Test @MainActor func metadataSortComparesTimeZoneOffsetsAndFractionsByInstant() throws {
    let local = try #require(FileMetadataSortKey(FileMetadataValue("Local", value: .localDateTime("2026-03-14T10:00:00.5")),
                                                 type: .localDateTime))
    let offset = try #require(FileMetadataSortKey(FileMetadataValue("Offset", value: .dateTime("2026-03-14T13:00:00+03:00")),
                                                  type: .dateTime))
    let earlier = try #require(FileMetadataSortKey(FileMetadataValue("UTC", value: .dateTime("2026-03-14T09:30:00Z")),
                                                   type: .dateTime))
    #expect(local.compare(to: offset) == .orderedDescending)
    #expect(offset.compare(to: earlier) == .orderedDescending)
}

@Test @MainActor func metadataSortIgnoresAReadThatFinishesAfterNavigation() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let old = root.appending(path: "old", directoryHint: .isDirectory)
    let new = root.appending(path: "new", directoryHint: .isDirectory)
    for folder in [old, new] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["a.txt", "b.txt"] { try Data().write(to: folder.appending(path: name)) }
    }
    let entered = old.appending(path: "entered")
    let resume = old.appending(path: "resume")
    let suite = "CrossbeltTests.MetadataSortNavigation.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MetadataSourceStore(defaults: defaults)
    var source = MetadataSourceDefinition()
    source.name = "Sort navigation fixture"
    source.extensions = "txt"
    let field = MetadataSourceDefinition.Field(key: "rating", name: "Rating", type: .integer)
    source.fields = [field]
    source.script = #"""
    extract_sort_fixture() {
        if [[ "${1:h:t}" == old ]]; then
            : > "${1:h}/entered"
            for attempt in {1..300}; do
                [[ -f "${1:h}/resume" ]] && break
                /bin/sleep 0.02
            done
            [[ -f "${1:h}/resume" ]] || return 1
        fi
        if [[ "${1:t}" == a.txt ]]; then crossbelt_meta_set rating 20
        else crossbelt_meta_set rating 10
        fi
    }
    crossbelt_meta_each extract_sort_fixture
    """#
    store.save(source)
    let pane = PaneModel(url: old, fileSystems: FileSystems(), metadataSources: store,
                         externalTools: ExternalToolStore(defaults: defaults), sortDefaults: defaults)
    try #require(try await waitForPane { pane.items.count == 2 })
    pane.sort(by: source.columnID(for: field), ascending: true)
    let request = try #require(pane.metadataSortRequest)
    let readingOld = Task { await pane.readMetadataSort(request) }
    defer { readingOld.cancel() }
    try #require(try await waitForPane { FileManager.default.fileExists(atPath: entered.path) })

    pane.navigate(to: new)
    try #require(try await waitForPane { pane.items.count == 2 && pane.currentURL == new })
    try Data().write(to: resume)
    await readingOld.value
    #expect(pane.visibleFiles().map(\.name) == ["a.txt", "b.txt"])

    let current = try #require(pane.metadataSortRequest)
    await pane.readMetadataSort(current)
    #expect(pane.visibleFiles().map(\.name) == ["b.txt", "a.txt"])
    let destination = new.resolvingSymlinksInPath()
    #expect(pane.visibleFiles().allSatisfy {
        $0.url.deletingLastPathComponent().resolvingSymlinksInPath().path == destination.path
    })

    for scheme in ["sftp", "s3"] {
        let url = try #require(URL(string: "\(scheme)://metadata-sort-test/"))
        let remote = PaneModel(url: url, fileSystems: FileSystems(), metadataSources: store, sortDefaults: defaults)
        #expect(!remote.supportsMetadataSort)
        #expect(remote.currentSort.column == "name")
        #expect(remote.metadataSortRequest == nil)
    }
}

@Test @MainActor func folderLinkIconReusesTheDestinationUntilTheLinkChanges() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let folder = root.appending(path: "folder", directoryHint: .isDirectory)
    let file = root.appending(path: "file")
    let link = root.appending(path: "Projects")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data().write(to: file)
    try fm.createSymbolicLink(at: link, withDestinationURL: folder)

    let original = FileItem(reference: FileReference(link), isDirectory: false, isLink: true)
    #expect(ThemedFolderIcon.cachedLinkDestinationIsFolder(for: original) == nil)
    let destinationIsFolder = await ThemedFolderIcon.resolveLinkDestination(for: original)
    #expect(destinationIsFolder)
    #expect(ThemedFolderIcon.cachedLinkDestinationIsFolder(for: original) == true)

    try fm.removeItem(at: link)
    try fm.createSymbolicLink(at: link, withDestinationURL: file)
    let replacement = FileItem(reference: FileReference(link), isDirectory: false, isLink: true, modified: .now)
    #expect(ThemedFolderIcon.cachedLinkDestinationIsFolder(for: replacement) == nil)
    let newDestinationIsFolder = await ThemedFolderIcon.resolveLinkDestination(for: replacement)
    #expect(!newDestinationIsFolder)
    #expect(ThemedFolderIcon.cachedLinkDestinationIsFolder(for: replacement) == false)
}

@Test @MainActor func paneBackgroundStillAlternatesBelowRowsAfterReloads() throws {
    let frame = NSRect(x: 0, y: 0, width: 260, height: 230)
    let rows = PaneBackgroundRows()
    let table = PaneTableView(frame: frame)
    table.configurePaneRows()
    table.addPaneColumn("name", title: "Name", width: 240, minWidth: 140)
    table.dataSource = rows
    table.delegate = rows

    let scroll = table.makePaneScrollView()
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = scroll
    defer { window.close() }

    func rowColors() throws -> [NSColor] {
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        return try (0..<6).map { row in
            let y = (CGFloat(row) + 0.5) * table.rowHeight
            let sample = table.convert(NSRect(x: 10, y: y, width: 1, height: 1), to: clip)
            let image = try #require(clip.bitmapImageRepForCachingDisplay(in: sample))
            clip.cacheDisplay(in: sample, to: image)
            return try #require(image.colorAt(x: 0, y: 0))
        }
    }

    table.updatePaneRows(height: 24, striped: true)
    table.reloadData()
    let initial = try rowColors()
    #expect(initial[0] != initial[1])
    #expect(initial == [initial[0], initial[1], initial[0], initial[1], initial[0], initial[1]])

    for count in [3, 0] {
        rows.count = count
        table.reloadData()
        #expect(try rowColors() == initial)
    }

    table.updatePaneRows(height: 30, striped: true)
    #expect(try rowColors() == initial)
    table.updatePaneRows(height: 30, striped: false)
    let plain = try rowColors()
    #expect(plain.allSatisfy { $0 == plain[0] })
}

@Test @MainActor func acceptingANewFolderNameClosesTheRowEditorAndRefreshesBothPanes() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let app = AppModel()
    let pane = app.active
    let other = try #require(app.groups.map(\.current).first { $0 !== pane })
    pane.viewMode = 0
    pane.navigate(to: root)
    other.navigate(to: root)
    let bothPanesLoaded = try await waitForPane { !pane.isAwaitingFolder && !other.isAwaitingFolder }
    try #require(bothPanesLoaded)
    app.newFolder()

    let editorRequested = try await waitForPane { app.renameRequest(in: pane) != nil }
    try #require(editorRequested)
    let request = try #require(app.renameRequest(in: pane))
    let item = FileItem(url: request.url)
    let view = FileTableView(pane: pane, app: app, navigationGeneration: pane.navigationGeneration,
                             fileMetadataRevision: pane.fileMetadataRevision, metadataSources: [], scriptHelpers: "",
                             items: [item], selection: [request.url], renameRequest: request, folderToReveal: nil,
                             selectionColor: nil, sort: pane.currentSort, nameLeadingInset: 0, scale: 1,
                             striped: false, compact: false, iconSize: 17, showExtensions: true,
                             previews: false, themed: false, tint: FolderTint("multi"), loading: [])
    let coordinator = view.makeCoordinator()
    coordinator.items = [item]
    let frame = NSRect(x: 0, y: 0, width: 400, height: 180)
    let table = PaneTableView(frame: frame)
    table.dataSource = coordinator
    table.delegate = coordinator
    table.addPaneColumn("name", title: "Name", width: 380, minWidth: 140)
    coordinator.table = table
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = table.makePaneScrollView()
    defer {
        coordinator.cancelInlineRename()
        window.close()
    }
    window.contentView?.layoutSubtreeIfNeeded()
    table.reloadData()
    coordinator.beginInlineRename(request)

    let cell = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? NSTableCellView)
    let field = try #require(cell.textField)
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.string = "666"
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))

    #expect(field.currentEditor() == nil)
    #expect(!coordinator.renaming)
    #expect(!pane.isRenaming)
    #expect(app.renameRequest(in: pane) == nil)
    let renamed = try await waitForPane { app.undoTitle == "Undo Rename" }
    try #require(renamed)
    let leftWatch = try #require(pane.directoryWatches.first)
    let rightWatch = try #require(other.directoryWatches.first)
    let left = Task { await pane.watchDirectory(leftWatch) }
    let right = Task { await other.watchDirectory(rightWatch) }
    defer { left.cancel(); right.cancel() }
    let bothPanesRefreshed = try await waitForPane { pane.items.map(\.name) == ["666"] && other.items.map(\.name) == ["666"] }
    try #require(bothPanesRefreshed)
    let renamedFolder = try #require(pane.items.first?.url)
    #expect(pane.selection == [renamedFolder])
    #expect(pane.folderToReveal == renamedFolder)
    #expect(other.selection.isEmpty)
}

@Test @MainActor func dropDestinationsFollowTheWorkingColumnAndAnExplicitFolder() throws {
    let app = AppModel()
    let pane = app.active
    let root = pane.currentURL
    let currentColumn = root.appending(path: "current", directoryHint: .isDirectory)
    let otherColumn = root.appending(path: "other", directoryHint: .isDirectory)
    let folder = otherColumn.appending(path: "folder", directoryHint: .isDirectory)
    let file = currentColumn.appending(path: "file", directoryHint: .notDirectory)

    pane.viewMode = 2
    pane.columns.chain = [currentColumn]
    pane.columns.activeColumn = 1
    let blank = try #require(FilePaneDrop(app: app, pane: pane))
    let onFile = try #require(FilePaneDrop(app: app, pane: pane,
                                          item: FileItem(reference: FileReference(file), isDirectory: false)))
    let onColumn = try #require(FilePaneDrop(app: app, pane: pane, column: otherColumn))
    let onFolder = try #require(FilePaneDrop(app: app, pane: pane,
                                            item: FileItem(reference: FileReference(folder), isDirectory: true),
                                            column: otherColumn, isCurrent: { pane.columns.activeColumn == 1 }))

    #expect(blank.directory == currentColumn)
    #expect(onFile.directory == blank.directory)
    #expect(onColumn.directory == otherColumn)
    #expect(onFolder.directory == folder)
    #expect(onFolder.isCurrent())

    pane.columns.activeColumn = 0
    #expect(!blank.isCurrent())
    #expect(!onFile.isCurrent())
    #expect(!onFolder.isCurrent())
}

@Test @MainActor func clonePaneOpensTheCurrentFolderInTheOtherPane() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let leftFolder = root.appending(path: "Left", directoryHint: .isDirectory)
    let rightFolder = root.appending(path: "Right", directoryHint: .isDirectory)
    for folder in [leftFolder, rightFolder] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    let app = AppModel()
    let left = app.groups[0].current
    let right = app.groups[1].current
    app.dual = false
    app.activate(left)
    left.navigate(to: leftFolder)
    let command = CommandCatalog["clonePane"]

    #expect(command.perform(in: CommandContext(app: app, sourcePane: left)))
    #expect(app.dual)
    #expect(right.currentURL == leftFolder)
    #expect(app.active === left)

    right.navigate(to: rightFolder)
    app.activate(right)
    #expect(command.perform(in: CommandContext(app: app, sourcePane: right)))
    #expect(left.currentURL == rightFolder)
    #expect(app.active === right)
}

@Test @MainActor func tagResultsHaveNoImplicitWriteDestination() throws {
    let remote = MemoryProvider("tag-destination")
    let app = AppModel(fileSystems: FileSystems(additional: [remote]))
    app.dual = true
    let pane = app.active
    pane.navigate(to: remote.root)
    pane.tagFilter = "Work"
    let localResult = FileItem(reference: FileReference(try temporaryDirectory()), isDirectory: true)
    defer { try? FileManager.default.removeItem(at: localResult.url) }
    let items = [localResult]

    #expect(pane.fileDirectory == remote.root)
    #expect(pane.fileWriteDirectory == nil)
    #expect(!PaneCommandRequirement.duplicate.allows(app, in: pane, items: items))
    #expect(!PaneCommandRequirement.destination(.createDirectory).allows(app, in: pane, items: items))
    #expect(FilePaneDrop(app: app, pane: pane) == nil)
    #expect(FilePaneDrop(app: app, pane: pane, item: localResult)?.directory == localResult.url)

    let other = app.groups[1].current
    #expect(app.transferDestination(from: other) == nil)
    #expect(app.transferDestination(from: pane) == other.currentURL)
    app.duplicate([localResult.url])
    app.transferIntoActivePane([localResult.url], move: false)
    #expect(app.transfers.jobs.isEmpty)
}

@Test @MainActor func paneTransfersRejectItemsThatCannotBeStaged() async throws {
    let source = MemoryProvider("transfer-source")
    let destination = MemoryProvider("transfer-destination")
    let link = await source.seed("link", data: Data(), isLink: true)
    let package = await source.seed("bundle.app", isPackage: true)
    let file = await source.seed("plain.txt", data: Data([1]))
    let systems = FileSystems(additional: [source, destination])
    let app = AppModel(fileSystems: systems)
    app.dual = true
    let pane = app.active
    pane.navigate(to: source.root)
    app.groups[1].current.navigate(to: destination.root)
    let loaded = try await waitForPane { pane.visibleFiles().count == 3 }
    try #require(loaded)

    for url in [link, package, file] {
        let item = try #require(pane.visibleFiles().first { $0.url == url })
        #expect(PaneCommandRequirement.transfer(move: false).allows(app, in: pane, items: [item]) == (url == file))
    }
    app.dropTransfer([link, package], into: destination.root, move: false)
    #expect(app.transfers.jobs.isEmpty)
    for url in [link, package] {
        await #expect(throws: CocoaError.self) { try await systems.transfer(url, into: destination.root, move: false) }
    }
}

@Test @MainActor func sidebarLocationsMatchTheProviderAsWellAsThePath() async {
    let remote = MemoryProvider("sidebar-places")
    let folder = await remote.seed("tmp")
    let pane = PaneModel(url: folder, fileSystems: FileSystems(additional: [remote]))
    #expect(pane.isShowingFolder(folder))
    #expect(!pane.isShowingFolder(URL(filePath: "/tmp", directoryHint: .isDirectory)))
}

@Test @MainActor func searchRequestsToolbarFocusForLocalAndRemotePanes() {
    let remote = MemoryProvider("pane-filter")
    let app = AppModel(fileSystems: FileSystems(additional: [remote]))
    let initialFocus = app.filterFocusRequest
    app.activateSearch()
    #expect(app.filterFocusRequest == initialFocus + 1)

    app.active.navigate(to: remote.root)
    #expect(!app.active.supportsLocalSearchOptions)
    #expect(app.active.supportsRemoteSearch)
    app.activateSearch()
    #expect(app.filterFocusRequest == initialFocus + 2)
}

@Test @MainActor func refocusingSearchWithUnchangedTextKeepsInterpretedResults() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: root.appending(path: "photo.png"))

    let app = AppModel()
    let pane = app.active
    pane.navigate(to: root)
    let loaded = try await waitForPane { !pane.isAwaitingFolder }
    try #require(loaded)
    pane.filter = "все фото"
    pane.applyInterpretedSearch(SavedSearch(groups: ["images"]), in: root)
    let finished = try await waitForPane { !pane.searching }
    try #require(finished)
    let generation = pane.navigationGeneration

    app.activateSearch()
    let editorText = pane.filter
    pane.filter = editorText

    #expect(pane.currentSearch.groups == ["images"])
    #expect(pane.currentSearch.textTerm.isEmpty)
    #expect(pane.visibleFiles().map(\.name) == ["photo.png"])
    #expect(pane.navigationGeneration == generation)

    pane.filter = "photo"
    #expect(pane.currentSearch.groups.isEmpty)
    #expect(pane.currentSearch.textTerm == "photo")
}

@Test @MainActor func conditionOnlySearchHistoryUsesSuggestedNameAndCanReplay() async throws {
    let suite = "CrossbeltTests.SearchHistoryReplay.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    let day: TimeInterval = 86_400
    for (name, size, date) in [("match.txt", 8, timestamp), ("small.txt", 1, timestamp),
                               ("older.txt", 8, timestamp.addingTimeInterval(-2 * day))] {
        let url = root.appending(path: name)
        try Data(repeating: 65, count: size).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    let query = SavedSearch(folder: root.path, recursive: false,
                            modifiedAfter: timestamp.addingTimeInterval(-day),
                            modifiedBefore: timestamp.addingTimeInterval(day), minBytes: 4, maxBytes: 10)
    #expect(query.suggestedName == query.chips.joined(separator: ", "))
    SearchHistory.record(query, kind: .files, defaults: defaults)
    SearchHistory.record(SavedSearch(folder: root.path), kind: .files, defaults: defaults)
    let entries = SearchHistory.suggestions(includeAI: false, defaults: defaults)
    #expect(entries.count == 1)
    let entry = try #require(entries.first)
    #expect(entry.text == query.suggestedName)
    let restored = try #require(entry.query)
    #expect(restored == query)

    let pane = PaneModel(url: root, fileSystems: FileSystems())
    pane.applySearch(restored)
    try #require(await waitForPane { !pane.searching })
    #expect(pane.visibleFiles().map(\.name) == ["match.txt"])

    var named = query
    named.nameContains = "match"
    SearchHistory.record(named, kind: .files, defaults: defaults)
    let textOnly = SavedSearch(folder: root.path, nameContains: "match")
    SearchHistory.record(textOnly, kind: .files, defaults: defaults)
    SearchHistory.record(query, kind: .ai, prompt: "Files from November", defaults: defaults)
    let all = SearchHistory.suggestions(includeAI: true, defaults: defaults)
    #expect(all.contains { $0.kind == .files && $0.text == named.suggestedName && $0.query == named })
    #expect(all.contains { $0.kind == .files && $0.text == textOnly.suggestedName && $0.query == textOnly })
    #expect(all.contains { $0.kind == .ai && $0.text == "Files from November" })
}

@Test @MainActor func conditionOnlySearchHistoryKeepsAndRemovesDistinctQueriesWithTheSameName() throws {
    let suite = "CrossbeltTests.SearchHistoryIdentity.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let sourceID = UUID()
    let fieldID = UUID()
    let condition = MetadataSearchCondition(sourceID: sourceID, fieldID: fieldID, part: .value,
                                           label: "Photo · Camera", comparison: .contains, text: "IXUS")
    let first = SavedSearch(folder: "/Pictures/First", metadataConditions: [condition])
    let second = SavedSearch(folder: "/Pictures/Second", metadataConditions: [condition])
    let anotherCondition = MetadataSearchCondition(sourceID: UUID(), fieldID: fieldID, part: .value,
                                                  label: condition.label, comparison: .contains, text: "IXUS")
    let third = SavedSearch(folder: first.folder, metadataConditions: [anotherCondition])
    for query in [first, second, third] { SearchHistory.record(query, kind: .files, defaults: defaults) }

    var repeated = first
    repeated.id = UUID()
    repeated.metadataFilters[0].id = UUID()
    SearchHistory.record(repeated, kind: .files, defaults: defaults)
    let entries = SearchHistory.suggestions(includeAI: false, defaults: defaults)
    #expect(entries.count == 3)
    #expect(Set(entries.map(\.text)) == [first.suggestedName])
    let toRemove = try #require(entries.first { $0.query?.id == repeated.id })
    SearchHistory.remove(toRemove, defaults: defaults)
    let remaining = SearchHistory.suggestions(includeAI: false, defaults: defaults)
    #expect(Set(remaining.compactMap(\.query)) == [second, third])
}

@Test @MainActor func liveAndSavedSearchUseTheSameKindAndScope() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let child = root.appending(path: "Album", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
    try Data().write(to: root.appending(path: "first.png"))
    try Data().write(to: child.appending(path: "second.tiff"))
    try Data().write(to: child.appending(path: "third.txt"))

    let app = AppModel()
    let pane = app.active
    let originalScope = pane.searchSubfolders
    defer { pane.searchSubfolders = originalScope }
    pane.navigate(to: root)
    let loaded = try await waitForPane { !pane.isAwaitingFolder }
    try #require(loaded)

    var query = SavedSearch(name: "Pictures", folder: root.path, groups: ["images"], recursive: true)
    pane.applySearch(query)
    pane.selectFirstSearchResult()
    let liveSearchFinished = try await waitForPane { !pane.searching }
    try #require(liveSearchFinished)
    let liveNames = Set(pane.visibleFiles().map(\.name))
    #expect(liveNames == ["first.png", "second.tiff"])
    let selectedResult = try #require(pane.selectedFiles().first)
    #expect(pane.selection == [selectedResult.url])
    #expect(pane.displayedSearch?.scopeDescription(relativeTo: root) == L10n.text("+ subfolders"))

    pane.showSaved(query)
    let savedSearchFinished = try await waitForPane { !pane.tagSearching }
    try #require(savedSearchFinished)
    #expect(Set(pane.visibleFiles().map(\.name)) == liveNames)

    query.recursive = false
    pane.applySearch(query)
    let folderSearchFinished = try await waitForPane { !pane.searching }
    try #require(folderSearchFinished)
    #expect(pane.visibleFiles().map(\.name) == ["first.png"])

    let context = CommandContext(app: app, sourcePane: pane)
    let exitedSearch = CommandCatalog["enclosing"].perform(in: context)
    #expect(exitedSearch)
    #expect(pane.currentURL == root)
    #expect(pane.currentSearch.isEmpty)

    pane.filter = "first"
    #expect(pane.fileContent == .folder)
    #expect(pane.displayedSearch?.chips == ["\(L10n.text("Name")): first"])
    #expect(pane.displayedSearch?.scopeDescription(relativeTo: root) == nil)
    pane.searchSubfolders = true
    let clearedSearch = CommandCatalog["clearSearch"].perform(in: context)
    #expect(clearedSearch)
    #expect(pane.currentSearch.isEmpty)
    #expect(!pane.searchSubfolders)
}

@Test @MainActor func largeFilesSearchIsSeededOnceForExistingUsers() throws {
    let suite = "LargeFilesSearchTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shortcuts = ShortcutPreferences(defaults: defaults)
    let existing = SavedSearch(name: "Pictures", groups: ["images"])
    let firstStore = SavedSearchStore(defaults: defaults, shortcuts: shortcuts)
    firstStore.save(existing)
    firstStore.addLargeFilesSearchOnce()

    let restored = SavedSearchStore(defaults: defaults, shortcuts: shortcuts)
    restored.addLargeFilesSearchOnce()
    #expect(restored.items.count == 2)
    #expect(restored.items.first == existing)
    var preset = try #require(restored.items.last)
    #expect(preset.name == L10n.text("Large Files"))
    #expect(preset.usesCurrentFolder == true)
    #expect(preset.includesSubfolders)
    #expect(preset.groups == ["files"])
    #expect(preset.sort == SearchSort(column: "size", ascending: false))

    preset.name = "My large files"
    restored.save(preset)
    restored.remove(preset.id)
    let afterRemoval = SavedSearchStore(defaults: defaults, shortcuts: shortcuts)
    afterRemoval.addLargeFilesSearchOnce()
    #expect(afterRemoval.items == [existing])
}

@Test @MainActor func largeFilesSearchRanksAcrossTheCurrentFolder() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let first = root.appending(path: "First", directoryHint: .isDirectory)
    let second = root.appending(path: "Second", directoryHint: .isDirectory)
    let nested = second.appending(path: "Nested", directoryHint: .isDirectory)
    try fm.createDirectory(at: first, withIntermediateDirectories: false)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    for index in 0...SavedSearch.folderResultLimit {
        try Data().write(to: first.appending(path: "\(index).dat"))
    }
    let enumerator = try #require(fm.enumerator(at: first, includingPropertiesForKeys: FileItem.keys,
                                                options: [.skipsHiddenFiles, .skipsPackageDescendants]))
    let last = try #require(enumerator.allObjects.last as? URL)
    try Data(repeating: 1, count: 2_048).write(to: last)
    try Data(repeating: 1, count: 512).write(to: nested.appending(path: "nested.dat"))
    try Data().write(to: second.appending(path: "small.dat"))

    let pane = PaneModel(url: first)
    let defaultSort = pane.currentSort
    let search = SavedSearch(name: "Large Files", groups: ["files"], recursive: true,
                             usesCurrentFolder: true, sort: SearchSort(column: "size", ascending: false))
    pane.showSaved(search)
    let firstFinished = try await waitForPane { !pane.tagSearching }
    try #require(firstFinished)
    let results = pane.visibleFiles()
    #expect(results.count == SavedSearch.folderResultLimit)
    #expect(results.first?.name == last.lastPathComponent)
    #expect(results.first?.size == 2_048)

    pane.navigate(to: second)
    pane.showSaved(search)
    let secondFinished = try await waitForPane { !pane.tagSearching }
    try #require(secondFinished)
    #expect(pane.visibleFiles().map(\.name) == ["nested.dat", "small.dat"])
    pane.clearTag()
    #expect(pane.currentSort == defaultSort)
}

@Test @MainActor func quickFileFindPrefersPrefixesAndFallsBackToNameFragments() {
    let root = URL(filePath: "/tmp", directoryHint: .isDirectory)
    let names = ["Trip photos", "Phở Recipes", "Phone Notes"]
    let files = names.map { name in
        FileItem(reference: FileReference(root.appending(path: name)), isDirectory: false)
    }

    let prefix = QuickFileFind(text: "pho", items: files, typedAt: 0)
    #expect(prefix.matches == [files[1].url, files[2].url])
    let fragment = QuickFileFind(text: "notes", items: files, typedAt: 0)
    #expect(fragment.matches == [files[2].url])
}

@Test @MainActor func searchContentsUsesTheTextInsteadOfTheFilename() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let child = root.appending(path: "child", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
    let term = "search-needle"
    let boundaryMatch = String(repeating: " ", count: 64 * 1024 - 4) + term.uppercased()
    try Data(boundaryMatch.utf8).write(to: root.appending(path: "first.txt"))
    try Data("Different content".utf8).write(to: root.appending(path: "\(term).txt"))
    try Data(term.utf8).write(to: child.appending(path: "second.txt"))

    var query = SavedSearch(folder: root.path, nameContains: term, searchContents: true, recursive: false)
    let decoded = try JSONDecoder().decode(SavedSearch.self, from: JSONEncoder().encode(query))
    #expect(decoded.matchesContents)

    var names = Set<String>()
    for await batch in decoded.results(showHidden: false) {
        names.formUnion(batch.items.map(\.name))
    }
    #expect(names == ["first.txt"])

    query.recursive = true
    names.removeAll()
    for await batch in query.results(showHidden: false) {
        names.formUnion(batch.items.map(\.name))
    }
    #expect(names == ["first.txt", "second.txt"])
}

@Test @MainActor func anExistingPaneCanOpenANewProviderWithItsOwnIdentity() async throws {
    let remote = MemoryProvider("connected-provider")
    let entry = await remote.seed("document", data: Data([1]))
    let systems = FileSystems()
    let app = AppModel(fileSystems: systems)
    let pane = app.active
    let previous = pane.currentURL

    #expect(!systems.handles(remote.root))
    try #require(app.openFileSystem(remote, in: pane))
    let loaded = try await waitForPane { pane.visibleFiles().contains { $0.url == entry } }
    #expect(loaded)
    #expect(pane.currentURL == remote.root)
    pane.goBack()
    #expect(pane.currentURL == previous)

    #expect(systems.unregister(remote.root))
    #expect(!systems.handles(remote.root))
    #expect(!app.openFileSystem(MemoryProvider("connected-provider"), in: pane))
    pane.goForward()
    #expect(pane.currentURL == previous)
}

@Test @MainActor func goingUpFromAContainerReturnsToItsBackingFile() async throws {
    let remote = MemoryProvider("container-storage")
    let folder = await remote.seed("documents")
    let archiveFile = await remote.seed("documents/archive", data: Data([1]))
    let container = MemoryProvider("opened-container", permissions: [.list, .read, .copy])
    let systems = FileSystems(additional: [remote])
    let app = AppModel(fileSystems: systems)
    let pane = app.active

    try #require(app.openFileSystem(container, backedBy: archiveFile, in: pane))
    #expect(pane.canGoUp)
    pane.goUp()
    #expect(pane.currentURL == folder)
    let revealed = try await waitForPane { pane.selection == [archiveFile] }
    #expect(revealed)
    pane.navigate(to: remote.root)
    #expect(!pane.canGoUp)
}

@Test @MainActor func closingAProviderLeavesItsTabsAndClearsTheirProviderHistory() throws {
    let remote = MemoryProvider("closing-provider")
    let app = AppModel(fileSystems: FileSystems())
    let anotherWindow = AppModel(fileSystems: app.fileSystems)
    let separateRegistry = AppModel(fileSystems: FileSystems(additional: [MemoryProvider("closing-provider")]))
    let pane = app.active
    let previous = pane.currentURL
    try #require(app.openFileSystem(remote, in: pane))
    pane.goBack()
    #expect(pane.canGoForward)
    pane.goForward()
    app.activeGroup.newTab()
    let otherTab = app.active
    #expect(otherTab.currentURL == remote.root)
    anotherWindow.active.navigate(to: remote.root)
    separateRegistry.active.navigate(to: remote.root)
    #expect(anotherWindow.active.currentURL == remote.root)
    #expect(separateRegistry.active.currentURL == remote.root)

    #expect(app.closeFileSystem(at: remote.root))
    #expect(!app.fileSystems.handles(remote.root))
    #expect(pane.currentURL == previous)
    #expect(FileReference(otherTab.currentURL).sameLocation(as: previous))
    #expect(!pane.canGoForward)
    #expect(!otherTab.canGoBack)
    #expect(anotherWindow.active.currentURL.isFileURL)
    #expect(!anotherWindow.active.canGoForward)
    #expect(separateRegistry.active.currentURL == remote.root)
}

@Test @MainActor func manuallyCalculatedSizesAppearInTheActiveColumnAndAreClearedOnReload() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let parent = root.appending(path: "parent", directoryHint: .isDirectory)
    let selectedFolder = parent.appending(path: "selected", directoryHint: .isDirectory)
    let other = parent.appending(path: "other", directoryHint: .isDirectory)
    try fm.createDirectory(at: selectedFolder, withIntermediateDirectories: true)
    try fm.createDirectory(at: other, withIntermediateDirectories: true)
    let payload = selectedFolder.appending(path: "payload")
    try Data(repeating: 1, count: 13).write(to: payload)
    try Data(repeating: 2, count: 5).write(to: other.appending(path: "payload"))
    try Data([3]).write(to: parent.appending(path: "plain"))

    let pane = PaneModel(url: root)
    let rootLoaded = try await waitForPane { pane.items.contains { $0.name == "parent" } }
    try #require(rootLoaded)
    let parentRow = try #require(pane.items.first { $0.name == "parent" })
    pane.viewMode = 2
    pane.columns.chain = [parentRow.url]
    pane.columns.activeColumn = 1
    let watch = try #require(pane.directoryWatches.first { $0.slot == .column })
    let watcher = Task { await pane.watchDirectory(watch) }
    defer { watcher.cancel() }
    let columnLoaded = try await waitForPane { pane.visibleFiles().count == 3 }
    try #require(columnLoaded)

    let selectedRow = try #require(pane.visibleFiles().first { $0.name == "selected" })
    let plain = try #require(pane.visibleFiles().first { $0.name == "plain" })
    pane.selection = [selectedRow.url, plain.url]
    pane.calculateFolderSizes(for: pane.selectedFiles())
    let calculated = try await waitForPane {
        pane.selectedFiles().contains { $0.url == selectedRow.url && $0.sizeCalculated }
    }
    try #require(calculated)
    let sized = try #require(pane.selectedFiles().first { $0.url == selectedRow.url })
    #expect(sized.size == 13)
    #expect(pane.visibleFiles().first { $0.name == "other" }?.sizeCalculated == false)
    #expect(pane.selectedFiles().first { $0.url == plain.url }?.size == 1)

    try Data(repeating: 1, count: 27).write(to: payload)
    pane.reloadCurrentLocation()
    #expect(pane.selectedFiles().first { $0.url == selectedRow.url }?.sizeCalculated == false)
    #expect(pane.selection == [selectedRow.url, plain.url])
    pane.calculateFolderSizes(for: pane.selectedFiles())
    let recalculated = try await waitForPane {
        pane.selectedFiles().contains { $0.url == selectedRow.url && $0.sizeCalculated && $0.size == 27 }
    }
    #expect(recalculated)
}

@Test @MainActor func calculateFolderSizesUsesRemoteListingsInTheSizeColumn() async throws {
    let remote = MemoryProvider("folder-sizes", permissions: [.list])
    let folder = await remote.seed("folder")
    let other = await remote.seed("other")
    await remote.seed("folder/nested")
    await remote.seed("folder/document", data: Data(repeating: 1, count: 13))
    await remote.seed("folder/nested/.hidden", data: Data(repeating: 1, count: 7))
    await remote.seed("folder/link", data: Data(repeating: 1, count: 30), isLink: true)
    await remote.seed("other/document", data: Data(repeating: 1, count: 5))
    let app = AppModel(fileSystems: FileSystems(additional: [remote]))
    let pane = app.active
    pane.navigate(to: remote.root)
    let loaded = try await waitForPane { pane.visibleFiles().contains { $0.url == folder } }
    try #require(loaded)
    let row = try #require(pane.visibleFiles().first { $0.url == folder })

    let context = CommandContext(app: app, sourcePane: pane, selection: [row])
    #expect(CommandCatalog["calculateFolderSizes"].perform(in: context))

    let published = try await waitForPane {
        pane.visibleFiles().contains { $0.url == folder && $0.sizeCalculated }
    }
    try #require(published)
    let sized = try #require(pane.visibleFiles().first { $0.url == folder })
    #expect(sized.size == 20)
    #expect(pane.visibleFiles().first { $0.url == other }?.sizeCalculated == false)
    let exports = await remote.exportCount
    #expect(exports == 0)
}
