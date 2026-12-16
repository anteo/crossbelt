import AppKit
import QuickLookUI
import SwiftUI

/// Routes keyboard input for scrollable pane content through the native responder chain.
struct PaneKeyboardResponder: NSViewRepresentable {
    let app: AppModel
    let pane: PaneModel
    let request: Int
    var fileCommandTarget: (any FilePaneCommandTarget)? = nil
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.focusRingType = .none
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.canTakeFocus = { app.canFocusContent(of: pane) }
        view.activatePane = { app.activate(pane) }
        view.handleTab = { app.handlePaneTab($0, from: pane) }
        view.handle = handle
        view.fileCommands.target = { fileCommandTarget }
        view.fileCommands.reloadPreview()
        if view.lastRequest != request || view.lastPaneRequest != pane.fileAreaFocusRequest {
            view.lastRequest = request
            view.lastPaneRequest = pane.fileAreaFocusRequest
            view.requestFocus()
        }
    }

    final class KeyView: NSView, PaneFocusTarget {
        var lastRequest: Int?
        var lastPaneRequest: Int?
        var canTakeFocus: (() -> Bool)?
        var activatePane: (() -> Void)?
        var handle: ((NSEvent) -> Bool)?
        var handleTab: ((NSEvent) -> Bool)?
        lazy var fileCommands: FilePaneCommands = {
            let commands = FilePaneCommands()
            commands.responder = self
            return commands
        }()

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { requestFocus() }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            activatePane?()
            return true
        }

        override func keyDown(with event: NSEvent) {
            if handleTab?(event) == true { return }
            if fileCommands.handleKey(event) { return }
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
               canTakeFocus?() == true, handle?(event) == true { return }
            super.keyDown(with: event)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window?.firstResponder === self, fileCommands.handleKey(event) { return true }
            return super.performKeyEquivalent(with: event)
        }

        override func selectAll(_ sender: Any?) {
            if !fileCommands.perform(.selectAll) { super.selectAll(sender) }
        }

        @objc func copy(_ sender: Any?) { fileCommands.perform(.copy) }
        @objc func paste(_ sender: Any?) { fileCommands.perform(.paste) }

        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                     returnType: NSPasteboard.PasteboardType?) -> Any? {
            if fileCommands.canSendSelection(as: sendType, returnType: returnType) { return self }
            return super.validRequestor(forSendType: sendType, returnType: returnType)
        }

        @objc func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
            fileCommands.writeSelection(to: pasteboard)
        }

        override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { fileCommands.canPreview }
        override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { fileCommands.beginPreview(in: panel) }
        override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { fileCommands.endPreview(in: panel) }
    }
}

@MainActor protocol PaneFocusTarget: AnyObject {
    var canTakeFocus: (() -> Bool)? { get }
}

extension PaneFocusTarget where Self: NSView {
    func requestFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, canTakeFocus?() == true else { return }
            window?.makeFirstResponder(self)
        }
    }
}

enum PaneNavigationKey: Equatable {
    case left, right, down, up, enter

    init?(_ event: NSEvent) {
        switch event.keyCode {
        case 123: self = .left
        case 124: self = .right
        case 125: self = .down
        case 126: self = .up
        case 36, 76: self = .enter
        default: return nil
        }
    }

    func gridOffset(columns: Int) -> Int? {
        switch self {
        case .left: return -1
        case .right: return 1
        case .down: return columns
        case .up: return -columns
        case .enter: return nil
        }
    }
}

/// Keeps the fixed end of a Shift selection separate from the moving cursor.
struct FileSelectionCursor {
    private(set) var position: URL?
    private var anchor: URL?

    mutating func reset(to position: URL? = nil) {
        self.position = position
        anchor = nil
    }

    mutating func toggle(_ url: URL, in selection: Set<URL>, ordered items: [FileItem]) -> Set<URL> {
        var result = selection
        if result.insert(url).inserted {
            reset(to: url)
        } else {
            result.remove(url)
            reset(to: items.first { result.contains($0.url) }?.url)
        }
        return result
    }

    mutating func move(in items: [FileItem], by offset: Int, extending: Bool, selection: Set<URL>) -> Set<URL>? {
        guard !items.isEmpty else { return nil }
        let current = selectedIndex(in: items, selection: selection)
        let next = current.map { min(max($0 + offset, 0), items.count - 1) }
            ?? (offset > 0 ? 0 : items.count - 1)

        guard extending else {
            reset(to: items[next].url)
            return [items[next].url]
        }
        return range(to: next, from: current, in: items, selection: selection)
    }

    mutating func extend(to url: URL, in selection: Set<URL>, ordered items: [FileItem]) -> Set<URL>? {
        guard let next = items.firstIndex(where: { $0.url == url }) else { return nil }
        let current = selectedIndex(in: items, selection: selection)
        return range(to: next, from: current, in: items, selection: selection)
    }

    private func selectedIndex(in items: [FileItem], selection: Set<URL>) -> Int? {
        items.firstIndex { $0.url == position && selection.contains($0.url) }
            ?? items.firstIndex { selection.contains($0.url) }
    }

    private mutating func range(to next: Int, from current: Int?, in items: [FileItem], selection: Set<URL>) -> Set<URL> {
        let start = items.firstIndex { $0.url == anchor && selection.contains($0.url) } ?? current ?? next
        anchor = items[start].url
        position = items[next].url
        return Set(items[min(start, next)...max(start, next)].map(\.url))
    }
}
