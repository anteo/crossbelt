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

@Test @MainActor func droppingFilesIntoAnOpenStackSelectsAndRevealsThem() async throws {
    let app = AppModel()
    let owner = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 580, height: 640),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
    owner.isReleasedWhenClosed = false
    let controller = DropStackWindowController(app: app)
    defer {
        controller.synchronize(in: nil)
        owner.close()
    }

    app.dropStack = (1...12).map { URL(filePath: "/test/\($0).txt") }
    app.dropStackSelection = [app.dropStack[0]]
    app.showDropStack(forDrag: true)
    controller.synchronize(in: owner)
    let window = try #require(controller.panel)
    try #require(await waitForPane { stackTable(in: window.contentView)?.numberOfRows == 12 })
    let table = try #require(stackTable(in: window.contentView))
    #expect(table.selectedRowIndexes == IndexSet(integer: 0))

    let added = [URL(filePath: "/test/13.txt"), URL(filePath: "/test/14.txt")]
    try #require(app.addToDropStack(added))
    try #require(await waitForPane {
        let visible = table.visibleRect
        return table.selectedRowIndexes == IndexSet(integersIn: 12...13) &&
            table.rect(ofRow: 12).minY >= visible.minY && table.rect(ofRow: 13).maxY <= visible.maxY + 1
    })
    #expect(app.dropStackSelection == Set(added))
    #expect(!app.dropStackOpenedForDrag)
    #expect(app.dropStackRevealRequest == nil)
    #expect(window.initialFirstResponder === table)
}

@MainActor private func stackTable(in view: NSView?) -> DropStackList.StackTable? {
    guard let view else { return nil }
    if let table = view as? DropStackList.StackTable { return table }
    return view.subviews.lazy.compactMap { stackTable(in: $0) }.first
}

@Test @MainActor func dropStackAndFileOperationsShareUndoOrder() async throws {
    let root = try temporaryDirectory().standardizedFileURL
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appending(path: "destination", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let app = AppModel()
    app.active.navigate(to: destination)
    try #require(await waitForPane { app.active.fileWriteDirectory == destination })
    let files = ["first", "second", "third"].map { root.appending(path: "\($0).txt") }
    try Data("move me".utf8).write(to: files[0])
    let movedFile = destination.appending(path: files[0].lastPathComponent)
    app.addToDropStack(files)
    app.dropStackSelection = [files[1]]
    let undo = CommandCatalog["undo"]
    let redo = CommandCatalog["redo"]
    let stack = CommandContext(app: app, dropStack: [])
    let removal = CommandContext(app: app, dropStack: [files[1]])
    let remove = CommandCatalog["removeFromDropStack"]
    let clear = CommandCatalog["clearDropStack"]

    #expect(remove.perform(in: removal))
    #expect(app.dropStack == [files[0], files[2]])
    let move = CommandCatalog["moveToPane"]
    let moveContext = CommandContext(app: app, dropStack: [files[0]])
    let removalTitle = try #require(app.undoSteps.last?.title)
    try #require(move.perform(in: moveContext))
    try #require(await waitForPane { FileManager.default.fileExists(atPath: movedFile.path) && app.undoSteps.count == 2 })
    let moveTitle = try #require(app.undoSteps.last?.title)
    #expect(moveTitle != removalTitle)
    #expect(!app.dropStackOpen)
    #expect(app.dropStack == [files[2]])
    #expect(!FileManager.default.fileExists(atPath: files[0].path))
    #expect(undo.perform(in: stack))
    try #require(await waitForPane { app.redoSteps.last?.title == moveTitle })
    #expect(FileManager.default.fileExists(atPath: files[0].path))
    #expect(!FileManager.default.fileExists(atPath: movedFile.path))
    #expect(app.dropStack == [files[0], files[2]])
    #expect(undo.perform(in: stack))
    #expect(app.dropStack == files)
    #expect(app.dropStackSelection == [files[1]])

    #expect(redo.perform(in: stack))
    #expect(app.dropStack == [files[0], files[2]])
    #expect(redo.perform(in: stack))
    try #require(await waitForPane { app.undoSteps.last?.title == moveTitle })
    #expect(FileManager.default.fileExists(atPath: movedFile.path))
    #expect(!FileManager.default.fileExists(atPath: files[0].path))
    #expect(app.dropStack == [files[2]])
    #expect(clear.perform(in: stack))
    #expect(app.dropStack.isEmpty)
    #expect(!app.dropStackOpen)
    #expect(undo.perform(in: stack))
    #expect(app.dropStack == [files[2]])
    #expect(redo.perform(in: stack))
    #expect(app.dropStack.isEmpty)
}

@Test(arguments: [false, true], [false, true]) @MainActor
func dropStackTransferClosesTheSourceWindow(move: Bool, betweenWindows: Bool) async throws {
    let root = try temporaryDirectory().standardizedFileURL
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "destination", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let source = root.appending(path: "file.txt")
    try Data("transfer me".utf8).write(to: source)
    let stack = AppModel()
    stack.addToDropStack([source])
    let receiver = betweenWindows ? AppModel() : stack
    if betweenWindows { receiver.showDropStack() }
    receiver.active.navigate(to: directory)
    try #require(await waitForPane { receiver.active.fileWriteDirectory == directory })
    let drop = CommandContext.Drop(urls: [source], directory: directory, pane: receiver.active, sourceStack: stack)
    let context = betweenWindows ? CommandContext(app: receiver, drop: drop) : CommandContext(app: stack, dropStack: [source])
    let command = CommandCatalog[move ? "moveToPane" : "copyToPane"]
    try #require(command.perform(in: context))
    try #require(await waitForPane { !stack.dropStackOpen })
    #expect(receiver.dropStackOpen == betweenWindows)
    #expect(FileManager.default.fileExists(atPath: directory.appending(path: "file.txt").path))
    #expect(FileManager.default.fileExists(atPath: source.path) == !move)
    #expect(stack.dropStack == (move ? [] : [source]))
}

@Test @MainActor func dropStackKeepsSkippedItemsAfterPartialMove() async throws {
    let root = try temporaryDirectory().standardizedFileURL
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "destination", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let moved = root.appending(path: "move.txt")
    let skipped = root.appending(path: "skip.txt")
    for file in [moved, skipped, directory.appending(path: skipped.lastPathComponent)] {
        try Data("test file".utf8).write(to: file)
    }
    let app = AppModel()
    app.active.navigate(to: directory)
    try #require(await waitForPane { app.active.fileWriteDirectory == directory })
    app.addToDropStack([moved, skipped])
    try #require(CommandCatalog["moveToPane"].perform(in: CommandContext(app: app, dropStack: [moved, skipped])))
    try #require(await waitForPane { app.transfers.pending != nil })
    let conflict = try #require(app.transfers.pending)
    app.transfers.answer(conflict, choice: .skip, applyToAll: false)
    try #require(await waitForPane { app.dropStack == [skipped] })
    #expect(app.dropStackOpen)
    #expect(FileManager.default.fileExists(atPath: skipped.path))
    #expect(!FileManager.default.fileExists(atPath: moved.path))
}
