import AppKit
import SwiftUI

final class ToolPanelAnchor: NSView {
    var windowChanged: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        synchronize()
    }

    func synchronize() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            windowChanged?(window)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

class ToolPanel: NSPanel {
    weak var app: AppModel?
    var onCancel: (() -> Void)?
    private var clickMonitors: [Any] = []

    init(content: NSView) {
        super.init(contentRect: content.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    static func hostingContainer(for content: some View) -> NSView {
        let hosting = NSHostingView(rootView: content)
        let size = hosting.fittingSize
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        let container = NSView(frame: hosting.frame)
        container.wantsLayer = true
        container.addSubview(hosting)
        return container
    }

    func monitorOutsideClicks(margin: CGFloat, except: @escaping (NSEvent) -> Bool = { _ in false },
                              dismiss: @escaping () -> Void) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            guard let self else { return event }
            if event.window === self {
                let point = convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
                if frame.insetBy(dx: margin, dy: margin).contains(point) { return event }
            }
            if !except(event) { dismiss() }
            return event
        }) { clickMonitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { _ in dismiss() }) {
            clickMonitors.append(global)
        }
    }

    func stopMonitoringOutsideClicks() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors.removeAll()
    }

    override func close() {
        stopMonitoringOutsideClicks()
        parent?.removeChildWindow(self)
        super.close()
    }

    func resizeKeepingTop(to height: CGFloat) {
        guard height > 0, abs(frame.height - height) > 0.5 else { return }
        var target = frame
        target.origin.y = target.maxY - height
        target.size.height = height
        setFrame(target, display: true)
    }
}

class ToolPanelController<Panel: ToolPanel> {
    private(set) weak var app: AppModel?
    private(set) weak var owner: NSWindow?
    private(set) var panel: Panel?

    init(app: AppModel) { self.app = app }

    func updateOwner(_ owner: NSWindow?) -> Bool {
        guard self.owner !== owner else { return false }
        self.owner = owner
        return true
    }

    func attach(_ panel: Panel, to owner: NSWindow, frame: NSRect) {
        self.panel = panel
        panel.setFrame(frame, display: false)
        owner.addChildWindow(panel, ordered: .above)
    }

    func takePanel(restoringFocus: Bool) -> Panel? {
        guard let panel else { return nil }
        self.panel = nil
        panel.stopMonitoringOutsideClicks()
        if restoringFocus, panel.isKeyWindow, let browser = panel.parent, browser.isVisible {
            browser.makeKeyAndOrderFront(nil)
            _ = app?.focusActivePane()
        }
        return panel
    }
}

/// A dedicated drag target leaves the buttons and file rows available for their own gestures.
struct ToolPanelDragHandle: NSViewRepresentable {
    final class Handle: NSView {
        private var pointerOffset: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let point = window.convertPoint(toScreen: event.locationInWindow)
            pointerOffset = NSPoint(x: point.x - window.frame.minX, y: point.y - window.frame.maxY)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let pointerOffset else { return }
            let point = NSEvent.mouseLocation
            window.setFrameOrigin(NSPoint(x: point.x - pointerOffset.x,
                                          y: point.y - pointerOffset.y - window.frame.height))
        }

        override func mouseUp(with event: NSEvent) { pointerOffset = nil }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

struct ToolPanelButton: View {
    let symbol: String
    let title: String
    let scale: CGFloat
    var selected = false
    let action: () -> Void

    static func pin(pinned: Bool, scale: CGFloat, action: @escaping () -> Void) -> Self {
        Self(symbol: pinned ? "pin.fill" : "pin", title: pinned ? L10n.text("Unpin Panel") : L10n.text("Pin Panel"),
             scale: scale, selected: pinned, action: action)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundStyle(selected ? Color.crossbelt : Color.secondary)
                .frame(width: 22 * scale, height: 22 * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }
}

/// Keeps the card at the top of the current window while AppKit catches up to its new height.
struct ToolPanelCardLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
