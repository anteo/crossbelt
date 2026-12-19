import AppKit
import QuickLookUI
import SwiftUI

/// Routes keyboard input for scrollable pane content through the native responder chain.
struct PaneKeyboardResponder: NSViewRepresentable {
    let app: AppModel
    let pane: PaneModel
    var fileCommandTarget: (any FilePaneCommandTarget)? = nil
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.focusRingType = .none
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.handle = handle
        let generation = pane.navigationGeneration
        let mode = pane.viewMode
        view.fileCommands.target = {
            guard pane.isCurrentFileView(generation, mode: mode) else { return nil }
            return fileCommandTarget
        }
        view.fileCommands.registerPreview(for: pane)
        view.fileCommands.reloadPreview()
        view.paneFocus.update(app: app, pane: pane, view: view)
    }

    final class KeyView: NSView, PaneContentResponder {
        let paneFocus = PaneFocus()
        var handle: ((NSEvent) -> Bool)?
        lazy var fileCommands: FilePaneCommands = {
            let commands = FilePaneCommands()
            commands.responder = self
            return commands
        }()

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { paneFocus.request(in: self) }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            paneFocus.activate()
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            fileCommands.clearQuickFind()
            return true
        }

        override func keyDown(with event: NSEvent) {
            if paneFocus.handleShortcut(event) { return }
            if fileCommands.handleKey(event) { return }
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
               paneFocus.canTakeFocus, handle?(event) == true { return }
            super.keyDown(with: event)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window?.firstResponder === self,
               paneFocus.handleShortcut(event) || fileCommands.handleKey(event) { return true }
            return super.performKeyEquivalent(with: event)
        }

        override func selectAll(_ sender: Any?) {
            if !fileCommands.perform("selectAll") { super.selectAll(sender) }
        }

        @objc func copy(_ sender: Any?) { fileCommands.perform("copyToClipboard") }
        @objc func paste(_ sender: Any?) { fileCommands.perform("paste") }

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

@MainActor protocol PaneContentResponder: AnyObject {
    var paneFocus: PaneFocus { get }
}

@MainActor
final class PaneFocus {
    private(set) weak var app: AppModel?
    private weak var pane: PaneModel?
    private var lastRequest: Int?

    var canTakeFocus: Bool {
        guard let app, let pane else { return false }
        return app.canFocusContent(of: pane)
    }

    func update(app: AppModel, pane: PaneModel, view: NSView) {
        let request = pane.contentFocusRequest
        let shouldFocus = self.app !== app || self.pane !== pane || lastRequest != request
        self.app = app
        self.pane = pane
        lastRequest = request
        if shouldFocus { self.request(in: view) }
    }

    func activate() {
        if let app, let pane { app.activate(pane) }
    }

    func handleShortcut(_ event: NSEvent, isEditing: Bool = false) -> Bool {
        guard let app, let pane else { return false }
        return app.handlePaneFocusShortcut(event, from: pane, isEditing: isEditing)
    }

    func request(in view: NSView) {
        guard let pane else { return }
        let request = pane.contentFocusRequest
        let location = pane.location
        let viewMode = pane.viewMode
        DispatchQueue.main.async { [weak self, weak view, weak pane, weak location] in
            guard let self, let view, let pane, let location, self.pane === pane, self.canTakeFocus,
                  pane.contentFocusRequest == request, pane.location === location, pane.viewMode == viewMode else { return }
            view.window?.makeFirstResponder(view)
        }
    }
}

enum PaneNavigationKey: Equatable {
    case left, right, down, up, home, end, pageUp, pageDown, enter

    init?(_ event: NSEvent) {
        // Fn+arrow can deliver a navigation character even when the key code identifies an arrow.
        let character = Int(event.charactersIgnoringModifiers?.unicodeScalars.first?.value ?? 0)
        switch (character, event.keyCode) {
        case (NSHomeFunctionKey, _), (_, 115): self = .home
        case (NSEndFunctionKey, _), (_, 119): self = .end
        case (NSPageUpFunctionKey, _), (_, 116): self = .pageUp
        case (NSPageDownFunctionKey, _), (_, 121): self = .pageDown
        case (_, 123): self = .left
        case (_, 124): self = .right
        case (_, 125): self = .down
        case (_, 126): self = .up
        case (_, 36), (_, 76): self = .enter
        default: return nil
        }
    }

    func selectionMovement(columns: Int, pageRows: Int) -> Movement? {
        switch self {
        case .left: return .offset(-1)
        case .right: return .offset(1)
        case .down: return .offset(columns)
        case .up: return .offset(-columns)
        case .home: return .first
        case .end: return .last
        case .pageUp: return .page(-pageRows * columns)
        case .pageDown: return .page(pageRows * columns)
        case .enter: return nil
        }
    }

    enum Movement {
        case offset(Int), page(Int), first, last

        func destination(from current: Int?, count: Int) -> Int? {
            guard count > 0 else { return nil }
            let last = count - 1
            let target: Int
            switch self {
            case .offset(let offset):
                target = current.map { $0 + offset } ?? (offset > 0 ? 0 : last)
            case .page(let offset):
                target = current.map { $0 + offset } ?? max(0, offset - 1)
            case .first:
                target = 0
            case .last:
                target = last
            }
            return min(max(target, 0), last)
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

    mutating func move(in items: [FileItem], using movement: PaneNavigationKey.Movement,
                       extending: Bool, selection: Set<URL>) -> Set<URL>? {
        let current = selectedIndex(in: items, selection: selection)
        guard let next = movement.destination(from: current, count: items.count) else { return nil }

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
