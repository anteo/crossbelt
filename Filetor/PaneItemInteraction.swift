import AppKit
import SwiftUI

/// Handles a pane item's clicks and file drags using the same mouse sequence.
struct PaneItemInteraction: NSViewRepresentable {
    let select: (NSEvent.ModifierFlags) -> Void
    let open: () -> Void
    var dragURLs: (() -> [URL])? = nil
    var fileDrop: FilePaneDrop? = nil
    var isCurrent: () -> Bool = { true }
    var makeMenu: (() -> NSMenu)? = nil

    func makeNSView(context: Context) -> ItemView { ItemView() }

    func updateNSView(_ view: ItemView, context: Context) {
        view.select = select
        view.open = open
        view.dragURLs = dragURLs
        view.isCurrent = isCurrent
        view.makeMenu = makeMenu
        if view.fileDrop == nil && fileDrop != nil { view.registerForDraggedTypes([.fileURL]) }
        if view.fileDrop != nil && fileDrop == nil { view.unregisterDraggedTypes() }
        view.fileDrop = fileDrop
    }

    final class ItemView: NSView, NSDraggingSource {
        var select: ((NSEvent.ModifierFlags) -> Void)?
        var open: (() -> Void)?
        var dragURLs: (() -> [URL])?
        var fileDrop: FilePaneDrop?
        var isCurrent: () -> Bool = { true }
        var makeMenu: (() -> NSMenu)?
        private var press: NSEvent?
        private let dragThreshold: CGFloat = 4

        override func mouseDown(with event: NSEvent) {
            press = nil
            guard isCurrent() else { return }
            if event.modifierFlags.contains(.control), let menu = makeMenu?() {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            } else {
                press = event
            }
        }

        override func mouseUp(with event: NSEvent) {
            guard let start = press else { return }
            press = nil
            let point = convert(event.locationInWindow, from: nil)
            guard isCurrent(), bounds.contains(point), distance(from: start, to: event) < dragThreshold else { return }
            let modifiers = start.modifierFlags.intersection([.command, .shift, .option, .control])
            // AppKit identifies a double-click on the second press. The first release selects immediately.
            if start.clickCount == 2 && modifiers.isEmpty { open?() }
            else { select?(modifiers) }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = press, distance(from: start, to: event) >= dragThreshold else { return }
            press = nil
            guard isCurrent(), let urls = dragURLs?(), !urls.isEmpty else { return }

            let point = convert(start.locationInWindow, from: nil)
            let frame = NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32)
            let image = NSImage(systemSymbolName: urls.count == 1 ? "doc" : "doc.on.doc", accessibilityDescription: nil)
            let items = urls.map { url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(frame, contents: image)
                return item
            }
            let session = beginDraggingSession(with: items, event: start, source: self)
            if items.count > 1 { session.draggingFormation = .stack }
        }

        override func menu(for event: NSEvent) -> NSMenu? { isCurrent() ? makeMenu?() : nil }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.copy, .move] : .copy
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            fileDrop?.operation(allowed: sender.draggingSourceOperationMask) ?? []
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let fileDrop else { return false }
            let operation = fileDrop.operation(allowed: sender.draggingSourceOperationMask)
            guard !operation.isEmpty else { return false }
            return fileDrop.receive(from: sender.draggingPasteboard, move: operation == .move)
        }

        private func distance(from start: NSEvent, to end: NSEvent) -> CGFloat {
            hypot(end.locationInWindow.x - start.locationInWindow.x,
                  end.locationInWindow.y - start.locationInWindow.y)
        }
    }
}

enum PaneMenuAction {
    static func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        let target = ActionTarget(action)
        let item = NSMenuItem(title: title, action: #selector(ActionTarget.invoke(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }

    private final class ActionTarget: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func invoke(_ sender: NSMenuItem) { action() }
    }
}
