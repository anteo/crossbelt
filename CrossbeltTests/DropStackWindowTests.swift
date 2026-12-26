import AppKit
import SwiftUI
import Testing
@testable import Crossbelt

@Test @MainActor func dropStackDismissesCancelledDragsAndKeepsCollectedFiles() throws {
    let app = AppModel()
    let context = CommandContext(app: app)
    let command = CommandCatalog["toggleDropStack"]
    let first = URL(filePath: "/test/first.txt")
    let second = URL(filePath: "/test/second.txt")
    let remote = try #require(URL(string: "sftp://example.test/test.txt"))

    app.showDropStack(forDrag: true)
    #expect(app.dropStackOpen)
    #expect(app.dropStackOpenedForDrag)
    #expect(!app.addToDropStack([remote]))
    app.finishDropStackDrag()
    #expect(!app.dropStackOpen)

    app.showDropStack(forDrag: true)
    #expect(app.addToDropStack([second, first, second]))
    app.finishDropStackDrag()
    #expect(app.dropStackOpen)
    #expect(!app.dropStackOpenedForDrag)
    app.selectAllInDropStack()
    #expect(app.dropStack == [second, first])
    #expect(app.dropStackSelection == [second, first])

    #expect(command.perform(in: context))
    #expect(!app.dropStackOpen)
    #expect(command.perform(in: context))
    #expect(app.dropStackOpen)
    #expect(app.dropStack == [second, first])
    #expect(app.dropStackSelection == [second, first])

    app.showDropStack(forDrag: true)
    app.finishDropStackDrag()
    #expect(app.dropStackOpen)
    #expect(CommandCatalog["removeFromDropStack"].perform(in: CommandContext(app: app, dropStack: [first])))
    #expect(app.dropStack == [second])
    #expect(app.dropStackSelection == [second])
}

@Test @MainActor func floatingDropStackRestoresSelectionWhenReopened() async throws {
    let app = AppModel()
    let owner = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 580, height: 440),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
    owner.isReleasedWhenClosed = false
    let controller = DropStackWindowController(app: app)
    defer {
        controller.synchronize(in: nil)
        owner.close()
    }

    let files = ["first", "second"].map { URL(filePath: "/test/\($0).txt") }
    app.dropStack = files
    app.dropStackSelection = [files[1]]
    app.showDropStack()
    controller.synchronize(in: owner)

    let window = try #require(controller.panel)
    #expect(window.parent === owner)
    #expect(!window.styleMask.contains(.titled))
    #expect(!window.hidesOnDeactivate)
    try #require(await waitForPane { stackTable(in: window.contentView)?.numberOfRows == 2 })
    let table = try #require(stackTable(in: window.contentView))
    #expect(table.selectedRowIndexes == IndexSet(integer: 1))

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    window.cancelOperation(nil)
    #expect(!app.dropStackOpen)
    controller.closePanel()
    #expect(window.parent == nil)
    #expect(app.dropStack == files)
    #expect(app.dropStackSelection == [files[0]])
}

@MainActor private func stackTable(in view: NSView?) -> DropStackList.StackTable? {
    guard let view else { return nil }
    if let table = view as? DropStackList.StackTable { return table }
    return view.subviews.lazy.compactMap { stackTable(in: $0) }.first
}
