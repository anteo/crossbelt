import AppKit
import SwiftUI
import Testing
@testable import Crossbelt

@Test @MainActor func dropStackCanDetachWithTheSidebarHiddenAndDockWithTheSameFiles() throws {
    let defaults = UserDefaults.standard
    let hiddenKey = "hiddenSidebarSections"
    let previous = defaults.object(forKey: hiddenKey)
    defer { defaults.set(previous, forKey: hiddenKey) }
    defaults.set("Favorites,Drop Stack", forKey: hiddenKey)
    let app = AppModel()
    app.sidebarVisibility = .detailOnly
    let first = URL(filePath: "/test/first.txt")
    let second = URL(filePath: "/test/second.txt")
    let remote = try #require(URL(string: "sftp://example.test/test.txt"))
    let command = CommandCatalog["toggleDetachedDropStack"]
    let context = CommandContext(app: app)

    #expect(!app.isDropStackVisible())
    #expect(command.perform(in: context))
    #expect(app.dropStackDetached)
    #expect(app.isDropStackVisible())
    #expect(!app.isDockedDropStackVisible())

    app.addToDropStack([second, first, second, remote])
    app.selectAllInDropStack()
    #expect(app.dropStack == [second, first])
    #expect(app.dropStackSelection == [second, first])

    #expect(command.perform(in: context))
    #expect(!app.dropStackDetached)
    #expect(app.sidebarVisibility == .all)
    #expect(app.isDockedDropStackVisible())
    #expect(defaults.string(forKey: hiddenKey) == "Favorites")
    #expect(app.dropStack == [second, first])
    #expect(app.dropStackSelection == [second, first])

    #expect(CommandCatalog["removeFromDropStack"].perform(in: CommandContext(app: app, dropStack: [first])))
    #expect(app.dropStack == [second])
    #expect(app.dropStackSelection == [second])
}

@Test @MainActor func floatingDropStackRestoresSelectionAndWindowCloseRedocksIt() async throws {
    let defaults = UserDefaults.standard
    let hiddenKey = "hiddenSidebarSections"
    let previous = defaults.object(forKey: hiddenKey)
    defer { defaults.set(previous, forKey: hiddenKey) }
    let app = AppModel()
    let owner = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 580, height: 440),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
    owner.isReleasedWhenClosed = false
    let coordinator = DropStackWindowHost.Coordinator(app: app)
    defer {
        coordinator.closePanel()
        owner.close()
    }

    let files = ["first", "second"].map { URL(filePath: "/test/\($0).txt") }
    app.dropStack = files
    app.dropStackSelection = [files[1]]
    app.setDropStackDetached(true)
    coordinator.detached = app.dropStackDetached
    coordinator.synchronize(in: owner)

    let window = try #require(coordinator.panel)
    #expect(window.parent === owner)
    #expect(!window.hidesOnDeactivate)
    try #require(await waitForPane { stackTable(in: window.contentView)?.numberOfRows == 2 })
    let table = try #require(stackTable(in: window.contentView))
    #expect(table.selectedRowIndexes == IndexSet(integer: 1))

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(app.dropStackSelection == [files[0]])
    #expect(!coordinator.windowShouldClose(window))
    coordinator.detached = app.dropStackDetached
    coordinator.synchronize(in: owner)
    #expect(coordinator.panel == nil)
    #expect(window.parent == nil)
    #expect(app.isDockedDropStackVisible())
    #expect(app.dropStack == files)
    #expect(app.dropStackSelection == [files[0]])
}

@MainActor private func stackTable(in view: NSView?) -> DropStackList.StackTable? {
    guard let view else { return nil }
    if let table = view as? DropStackList.StackTable { return table }
    return view.subviews.lazy.compactMap { stackTable(in: $0) }.first
}
