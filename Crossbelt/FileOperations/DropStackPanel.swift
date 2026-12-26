import SwiftUI
import AppKit
import QuartzCore

/// Binds the upstream floating stack to the Crossbelt browser window.
struct DropStackWindowHost: NSViewRepresentable {
    let app: AppModel
    let isOpen: Bool

    final class Anchor: NSView {
        var windowChanged: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeCoordinator() -> DropStackWindowController { DropStackWindowController(app: app) }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        let controller = context.coordinator
        view.windowChanged = { [weak view, weak controller] in
            if let view { controller?.schedule(for: view) }
        }
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        context.coordinator.schedule(for: view)
    }

    static func dismantleNSView(_ view: Anchor, coordinator: DropStackWindowController) {
        view.windowChanged = nil
        coordinator.synchronize(in: nil)
    }
}

final class DropStackWindow: NSPanel {
    weak var app: AppModel?
    weak var fileScrollView: DropStackList.StackScrollView?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { app?.closeDropStack() }

    func commandContext(for app: AppModel) -> CommandContext {
        let selection = (firstResponder as? DropStackList.StackTable)?.commandSelection?() ?? []
        return CommandContext(app: app, dropStack: selection)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let app {
            if let history = CommandCatalog.command(for: event, scope: .menu),
               history.id == "undo" || history.id == "redo" {
                if !event.isARepeat { history.perform(in: commandContext(for: app)) }
                return
            }
            let command = CommandCatalog["focusActivePane"]
            if command.activeShortcuts.contains(where: { $0.matches(event) }),
               event.isARepeat || command.perform(in: commandContext(for: app)) {
                return
            }
        }
        super.sendEvent(event)
    }
}

final class DropStackWindowController {
    private weak var app: AppModel?
    private weak var owner: NSWindow?
    private(set) var panel: DropStackWindow?
    private var timer: Timer?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private let pasteboard = NSPasteboard(name: .drag)
    private var idleChange = 0
    private var handledChange: Int?
    private var dragEndedAt: ContinuousClock.Instant?

    static let margin: CGFloat = 32
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(app: AppModel) { self.app = app }

    func schedule(for view: DropStackWindowHost.Anchor) {
        DispatchQueue.main.async { [weak self, weak view] in
            if let view { self?.synchronize(in: view.window) }
        }
    }

    func synchronize(in owner: NSWindow?) {
        if self.owner !== owner {
            closePanel(animated: false)
            timer?.invalidate()
            timer = nil
            self.owner = owner
            if owner != nil { watchDrags() }
        }
        guard let owner, let app, app.dropStackOpen else {
            closePanel(animated: owner != nil)
            return
        }
        if panel == nil { show(in: owner, app: app) }
    }

    private var buttonRect: NSRect? {
        guard let view = app?.dropStackToolbarAnchor, let window = view.window, window === owner else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    private func show(in window: NSWindow, app: AppModel) {
        let view = DropStackPanelView(app: app,
                                      onClose: { [weak app] in app?.closeDropStack() },
                                      onHeight: { [weak self] height in
                                          DispatchQueue.main.async { [weak self] in self?.resize(height) }
                                      })
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.addSubview(hosting)

        let panel = DropStackWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.acceptsMouseMovedEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = container
        panel.app = app
        panel.title = L10n.text("Drop Stack")

        // Under the button and its label; at the top right when the button is not in the toolbar.
        let m = Self.margin
        let button = buttonRect
        let cardWidth = size.width - 2 * m
        var x = window.frame.maxX - cardWidth - 16
        var top = window.frame.maxY - 80
        if let button {
            x = min(max(button.midX - cardWidth / 2, window.frame.minX + 8), window.frame.maxX - cardWidth - 8)
            top = button.minY - 6
        }
        let target = NSRect(x: x - m, y: top + m - size.height, width: size.width, height: size.height)

        self.panel = panel
        monitorOutsideClicks(for: panel)
        panel.alphaValue = 0
        if let button, !reduceMotion {
            panel.setFrame(startFrame(button, size), display: false)
        } else {
            panel.setFrame(target, display: false)
        }
        window.addChildWindow(panel, ordered: .above)
        if !app.dropStackOpenedForDrag { panel.makeKeyAndOrderFront(nil) }
        let still = reduceMotion

        if !reduceMotion { scale(container, from: 0.12, to: 1, opening: true) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = still ? 0.15 : 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.12)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    func closePanel(animated: Bool = false, restoringFocus: Bool = true) {
        guard let panel else { return }
        if let app, !app.dropStack.isEmpty, let scroll = panel.fileScrollView {
            app.dropStackScrollOffset = scroll.verticalOffset
        }
        self.panel = nil
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        localClickMonitor = nil
        globalClickMonitor = nil
        let browser = panel.parent
        let returnFocus = restoringFocus && panel.isKeyWindow && browser?.isVisible == true
        if returnFocus {
            browser?.makeKeyAndOrderFront(nil)
            _ = app?.focusActivePane()
        }
        guard animated else {
            browser?.removeChildWindow(panel)
            panel.close()
            return
        }

        let size = panel.frame.size
        let end = buttonRect.map { startFrame($0, size) } ?? panel.frame
        if !reduceMotion, let container = panel.contentView { scale(container, from: 1, to: 0.12, opening: false) }
        let still = reduceMotion
        // Remove the hit target immediately, while letting the closing animation finish.
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = still ? 0.12 : 0.24
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            if !still { panel.animator().setFrame(end, display: true) }
        } completionHandler: {
            panel.parent?.removeChildWindow(panel)
            panel.close()
        }
    }

    private func monitorOutsideClicks(for panel: DropStackWindow) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak panel] event in
            guard let self, let panel, self.panel === panel else { return event }
            if let window = event.window {
                let point = window.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
                let card = panel.frame.insetBy(dx: Self.margin, dy: Self.margin)
                if window === panel, card.contains(point) { return event }
                // Let the toolbar toggle handle its own click.
                if window === owner, buttonRect?.contains(point) == true { return event }
            }
            dismissFromOutside()
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self, weak panel] _ in
            guard let self, let panel, self.panel === panel else { return }
            dismissFromOutside()
        }
    }

    private func dismissFromOutside() {
        guard let app, app.dropStackOpen, !app.dropStackOpenedForDrag else { return }
        app.closeDropStack()
        closePanel(animated: true, restoringFocus: false)
    }

    /// Where the window starts and ends its way: the top of the card on the icon of the button.
    private func startFrame(_ button: NSRect, _ size: NSSize) -> NSRect {
        NSRect(x: button.midX - size.width / 2, y: button.maxY - 16 + Self.margin - size.height,
               width: size.width, height: size.height)
    }

    /// Scales the content around the middle of its top edge, the side that faces the button.
    private func scale(_ view: NSView, from: CGFloat, to: CGFloat, opening: Bool) {
        guard let layer = view.layer else { return }
        let dx = (0.5 - layer.anchorPoint.x) * view.bounds.width
        let dy = (1 - layer.anchorPoint.y) * view.bounds.height
        func transform(_ k: CGFloat) -> CATransform3D {
            var t = CATransform3DMakeTranslation(dx, dy, 0)
            t = CATransform3DScale(t, k, k, 1)
            return CATransform3DTranslate(t, -dx, -dy, 0)
        }
        let animation: CABasicAnimation
        if opening {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.damping = 22
            spring.stiffness = 320
            spring.duration = spring.settlingDuration
            animation = spring
        } else {
            animation = CABasicAnimation(keyPath: "transform")
            animation.duration = 0.24
            animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
        }
        animation.fromValue = NSValue(caTransform3D: transform(from))
        animation.toValue = NSValue(caTransform3D: transform(to))

        // Flatten the row layers before scaling so fractional pixels cannot open seams between them.
        let animationKey = "dropStackScale"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.rasterizationScale = view.window?.backingScaleFactor ?? 1
        layer.shouldRasterize = true
        if opening {
            CATransaction.setCompletionBlock { [weak layer] in
                guard let layer, layer.animation(forKey: animationKey) == nil else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.shouldRasterize = false
                CATransaction.commit()
            }
        }
        layer.add(animation, forKey: animationKey)
        CATransaction.commit()
    }

    /// Follows the number of files; the top edge stays where it is.
    private func resize(_ height: CGFloat) {
        guard let panel, height > 0, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    /// Track the file drag pasteboard as in Filetor, including drags entering from Finder.
    private func watchDrags() {
        idleChange = pasteboard.changeCount
        handledChange = nil
        dragEndedAt = nil
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                if let self { self.checkDrag() } else { timer.invalidate() }
            }
        }
        timer.tolerance = 0.03
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func checkDrag() {
        guard let window = owner, window.isVisible, let app else { return }
        let change = pasteboard.changeCount
        if NSEvent.pressedMouseButtons & 1 == 0 {
            idleChange = change
            if app.dropStackOpenedForDrag {
                if let ended = dragEndedAt, ContinuousClock.now - ended >= .milliseconds(300) {
                    app.finishDropStackDrag()
                    synchronize(in: window)
                } else if dragEndedAt == nil {
                    dragEndedAt = .now
                }
            }
            return
        }

        dragEndedAt = nil
        let pointer = NSEvent.mouseLocation
        guard !app.dropStackOpen, change != idleChange, change != handledChange,
              window.frame.contains(pointer),
              NSApp.orderedWindows.first(where: { $0.isVisible && $0.frame.contains(pointer) }) === window,
              pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return }
        handledChange = change
        app.showDropStack(forDrag: true)
        synchronize(in: window)
    }
}

/// What the Drop Stack window shows.
private struct DropStackPanelView: View {
    let app: AppModel
    let onClose: () -> Void
    let onHeight: (CGFloat) -> Void
    @AppStorage("textSize") private var textSize = 1
    @AppStorage(ThemedFolderIcon.preferenceKey) private var themedFolders = ThemedFolderIcon.enabledByDefault
    @AppStorage("folderColor") private var folderColor = "multi"
    @State private var targeted = false

    var body: some View {
        DropStackCardLayout { card }
    }

    private var card: some View {
        let s = UIScale.value(textSize)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.text("Drop Stack"))
                    .font(.system(size: 14 * s, weight: .semibold))
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12 * s, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.4))
                        .frame(width: 20 * s, height: 20 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Close"))
                .help(L10n.text("Close"))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10 * s)
            // The header moves the window.
            .background(WindowDragArea())

            if app.dropStack.isEmpty {
                VStack(spacing: 12 * s) {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 32 * s, weight: .light))
                        .foregroundStyle(targeted ? Color.crossbelt : Color.primary.opacity(0.35))
                    Text(L10n.text("Drag files here to collect them"))
                        .font(.system(size: 14 * s))
                        .foregroundStyle(Color.primary.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 36)
                .padding(.top, 28 * s)
                .padding(.bottom, 36 * s)
                .frame(maxWidth: .infinity)
            } else {
                let list = DropStackList(urls: app.dropStack, selection: app.dropStackSelection,
                                         scale: s, themedFolders: themedFolders, tint: FolderTint(folderColor),
                                         selectionColor: AccentStore.shared.customColor,
                                         focusRequest: app.dropStackFocusRequest,
                                         revealRequest: app.dropStackRevealRequest, app: app)
                list.frame(maxWidth: .infinity).frame(height: list.height)
                HStack {
                    Text(L10n.count("%lld files", app.dropStack.count))
                        .foregroundStyle(Color.primary.opacity(0.5))
                    Spacer(minLength: 0)
                    Button(L10n.text("Clear")) { CommandCatalog["clearDropStack"].perform(in: CommandContext(app: app)) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.crossbelt)
                }
                .font(.system(size: 12 * s))
                .padding(.horizontal, 20)
                .padding(.top, 12 * s)
                .padding(.bottom, 2)
            }
        }
        .padding(.vertical, 12)
        .frame(width: 320 * s)
        .background {
            // A wide soft shadow plus a faint close one, like a macOS popover.
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.14), radius: 16, y: 8)
                .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        }
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(targeted ? Color.crossbelt : Color.primary.opacity(0.08)))
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            app.addToDropStack(urls)
        } isTargeted: { targeted = $0 }
        .fixedSize(horizontal: false, vertical: true)
        .padding(DropStackWindowController.margin)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
    }
}

/// Keeps the card at the top of the current window while AppKit catches up to its new height.
private struct DropStackCardLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
