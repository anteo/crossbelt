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
    var marquee: ((PaneMarqueeDrag?) -> Void)? = nil

    func makeNSView(context: Context) -> ItemView { ItemView() }

    func updateNSView(_ view: ItemView, context: Context) {
        view.select = select
        view.open = open
        view.dragURLs = dragURLs
        view.isCurrent = isCurrent
        view.makeMenu = makeMenu
        view.marquee = marquee
        if view.fileDrop == nil && fileDrop != nil { view.registerForDraggedTypes(PaneFilePasteboard.types) }
        if view.fileDrop != nil && fileDrop == nil { view.unregisterDraggedTypes() }
        view.fileDrop = fileDrop
    }

    final class ItemView: NSView, NSDraggingSource {
        private struct MarqueePress {
            let origin: CGPoint
            let isCurrent: () -> Bool
            var drawing = false
        }

        var select: ((NSEvent.ModifierFlags) -> Void)?
        var open: (() -> Void)?
        var dragURLs: (() -> [URL])?
        var fileDrop: FilePaneDrop?
        var isCurrent: () -> Bool = { true }
        var makeMenu: (() -> NSMenu)?
        var marquee: ((PaneMarqueeDrag?) -> Void)?
        private var press: NSEvent?
        private var marqueePress: MarqueePress?
        private let dragThreshold: CGFloat = 4

        override func mouseDown(with event: NSEvent) {
            press = nil
            if marqueePress?.drawing == true { marquee?(nil) }
            marqueePress = nil
            guard isCurrent() else { return }
            if event.modifierFlags.contains(.control), let menu = makeMenu?() {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            } else {
                press = event
                if marquee != nil { marqueePress = MarqueePress(origin: contentPoint(for: event), isCurrent: isCurrent) }
            }
        }

        override func mouseUp(with event: NSEvent) {
            guard let start = press else { return }
            press = nil
            let selection = marqueePress
            marqueePress = nil
            if let selection, selection.drawing {
                marquee?(selection.isCurrent() ? PaneMarqueeDrag(start: selection.origin, end: contentPoint(for: event),
                                                                 modifiers: start.modifierFlags, finished: true) : nil)
                return
            }
            let point = convert(event.locationInWindow, from: nil)
            guard isCurrent(), bounds.contains(point), distance(from: start, to: event) < dragThreshold else { return }
            let modifiers = start.modifierFlags.intersection([.command, .shift, .option, .control])
            // AppKit identifies a double-click on the second press. The first release selects immediately.
            if start.clickCount == 2 && modifiers.isEmpty { open?() }
            else { select?(modifiers) }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = press, marqueePress?.drawing == true || distance(from: start, to: event) >= dragThreshold else { return }
            if let selection = marqueePress, let marquee {
                guard selection.isCurrent() else {
                    press = nil
                    marqueePress = nil
                    marquee(nil)
                    return
                }
                marqueePress?.drawing = true
                marquee(PaneMarqueeDrag(start: selection.origin, end: contentPoint(for: event),
                                         modifiers: start.modifierFlags, finished: false))
                return
            }
            press = nil
            guard isCurrent(), let urls = dragURLs?(), !urls.isEmpty else { return }

            let point = convert(start.locationInWindow, from: nil)
            let frame = NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32)
            let image = NSImage(systemSymbolName: urls.count == 1 ? "doc" : "doc.on.doc", accessibilityDescription: nil)
            let items = urls.map { url in
                let item = NSDraggingItem(pasteboardWriter: PaneFilePasteboard.writer(url))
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

        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
            true
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            fileDrop?.operation(for: sender, trackingCursorIn: self) ?? []
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            FilePaneDragCursor.shared.stop(in: self)
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            FilePaneDragCursor.shared.stop(in: self)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let fileDrop else { return false }
            let operation = fileDrop.operation(for: sender)
            guard !operation.isEmpty else { return false }
            return fileDrop.receive(from: sender.draggingPasteboard, move: operation == .move)
        }

        private func distance(from start: NSEvent, to end: NSEvent) -> CGFloat {
            hypot(end.locationInWindow.x - start.locationInWindow.x,
                  end.locationInWindow.y - start.locationInWindow.y)
        }

        private func contentPoint(for event: NSEvent) -> CGPoint {
            let point = convert(event.locationInWindow, from: nil)
            return CGPoint(x: point.x - bounds.minX,
                           y: isFlipped ? point.y - bounds.minY : bounds.maxY - point.y)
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
