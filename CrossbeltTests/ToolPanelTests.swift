import AppKit
import Testing
@testable import Crossbelt

@Test @MainActor func pinnedToolPanelsIgnoreDismissalAndResetWhenClosed() throws {
    let app = AppModel()
    let owner = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 580, height: 440),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
    owner.isReleasedWhenClosed = false
    let stack = DropStackWindowController(app: app)
    let transfers = TransfersWindowController(app: app)
    defer {
        stack.synchronize(in: nil)
        transfers.synchronize(in: nil, toolbarHeight: 0)
        owner.close()
    }

    app.showDropStack(forDrag: true)
    stack.synchronize(in: owner)
    let stackWindow = try #require(stack.panel)
    app.toggleDropStackPin()
    app.finishDropStackDrag()
    stackWindow.cancelOperation(nil)
    #expect(app.dropStackOpen && app.dropStackPinned)
    app.closeDropStack(fromCloseButton: true)
    #expect(!app.dropStackOpen && !app.dropStackPinned)

    app.showTransfers = true
    transfers.synchronize(in: owner, toolbarHeight: 48)
    let transfersWindow = try #require(transfers.panel)
    #expect(!app.canFocusContent(of: app.active))
    app.transfersPinned = true
    #expect(app.canFocusContent(of: app.active))
    transfersWindow.cancelOperation(nil)
    app.closeTransfers()
    #expect(app.showTransfers && app.transfersPinned)
    app.closeTransfers(fromCloseButton: true)
    #expect(!app.showTransfers && !app.transfersPinned)
}

@Test @MainActor func toolPanelsReopenAtDefaultPositions() throws {
    let app = AppModel()
    let owner = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 580, height: 440),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
    owner.isReleasedWhenClosed = false
    let stack = DropStackWindowController(app: app)
    let transfers = TransfersWindowController(app: app)
    defer {
        stack.synchronize(in: nil)
        transfers.synchronize(in: nil, toolbarHeight: 0)
        owner.close()
    }

    app.showDropStack(forDrag: true)
    app.showTransfers = true
    stack.synchronize(in: owner)
    transfers.synchronize(in: owner, toolbarHeight: 48)
    let stackWindow = try #require(stack.panel)
    let transfersWindow = try #require(transfers.panel)
    let stackDefault = stackWindow.frame.origin
    let transfersDefault = transfersWindow.frame.origin
    for window in [stackWindow, transfersWindow] as [ToolPanel] {
        window.setFrameOrigin(NSPoint(x: owner.frame.maxX + 20, y: owner.frame.minY))
        #expect(window.frame.minX > owner.frame.maxX)
        #expect(window.parent === owner)
    }

    app.closeDropStack(fromCloseButton: true)
    stack.closePanel()
    app.closeTransfers(fromCloseButton: true)
    transfers.synchronize(in: owner, toolbarHeight: 48)
    app.showDropStack(forDrag: true)
    app.showTransfers = true
    stack.synchronize(in: owner)
    transfers.synchronize(in: owner, toolbarHeight: 48)
    #expect(stack.panel?.frame.origin == stackDefault)
    #expect(transfers.panel?.frame.origin == transfersDefault)
}
