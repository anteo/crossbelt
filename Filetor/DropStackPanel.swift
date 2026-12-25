import SwiftUI
import AppKit
import QuartzCore

/// An invisible view that hands out its NSView, to find a place or the window on screen.
struct AnchorView: NSViewRepresentable {
    let onWindow: (NSView) -> Void

    final class Probe: NSView {
        var onWindow: ((NSView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { onWindow?(self) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: Probe, context: Context) { view.onWindow = onWindow }
}

private final class DropPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// The Drop Stack window: a small panel that grows out of its toolbar button, can be dragged anywhere
/// and goes back into the button when closed. It opens by itself while files are being dragged.
final class DropStackWindow {
    /// The button in the toolbar; nil or without a window when it was removed from the toolbar.
    weak var buttonView: NSView?

    private weak var app: AppModel?
    private weak var windowView: NSView?
    private var panel: DropPanel?
    private var openedByDrag = false
    private var countBeforeDrag = 0
    private var watcher: Task<Void, Never>?

    /// Clear space around the card, so that its shadow is not cut off.
    static let margin: CGFloat = 32

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func attach(_ app: AppModel, windowView: NSView) {
        self.app = app
        self.windowView = windowView
        watchDrags()
    }

    func toggle() {
        if panel == nil { show(byDrag: false) } else { close() }
    }

    private var buttonRect: NSRect? {
        guard let view = buttonView, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    func show(byDrag: Bool) {
        guard panel == nil, let app, let window = windowView?.window else { return }
        openedByDrag = byDrag
        countBeforeDrag = app.dropStack.count

        let view = DropStackPanelView(app: app,
                                      onClose: { [weak self] in self?.close() },
                                      onHeight: { [weak self] height in self?.resize(height) })
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.addSubview(hosting)

        let panel = DropPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = container
        panel.onCancel = { [weak self] in self?.close() }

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
        app.dropStackOpen = true
        panel.alphaValue = 0
        if let button, !reduceMotion {
            panel.setFrame(startFrame(button, size), display: false)
        } else {
            panel.setFrame(target, display: false)
        }
        window.addChildWindow(panel, ordered: .above)
        let still = reduceMotion

        if !reduceMotion { scale(container, from: 0.12, to: 1, opening: true) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = still ? 0.15 : 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.12)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        openedByDrag = false
        app?.dropStackOpen = false

        let size = panel.frame.size
        var end = panel.frame
        if let button = buttonRect, !reduceMotion {
            end = startFrame(button, size)
        }
        if !reduceMotion, let container = panel.contentView { scale(container, from: 1, to: 0.12, opening: false) }
        let still = reduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = still ? 0.12 : 0.24
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(end, display: true)
        }
        Task {
            try? await Task.sleep(for: .milliseconds(280))
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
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
        layer.add(animation, forKey: "dropStackScale")
    }

    /// Follows the number of files; the top edge stays where it is.
    private func resize(_ height: CGFloat) {
        guard let panel, height > 0, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    /// Opens the window when files are dragged over Filetor and closes it again if nothing was dropped into it.
    private func watchDrags() {
        guard watcher == nil else { return }
        watcher = Task { [weak self] in
            let board = NSPasteboard(name: .drag)
            var idle = board.changeCount
            var handled = idle
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                guard let self else { return }
                if NSEvent.pressedMouseButtons & 1 != 0 {
                    let change = board.changeCount
                    if change != idle, change != handled, self.panel == nil,
                       let window = self.windowView?.window, window.frame.contains(NSEvent.mouseLocation),
                       board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
                        handled = change
                        self.show(byDrag: true)
                    }
                } else {
                    idle = board.changeCount
                    if self.openedByDrag {
                        try? await Task.sleep(for: .milliseconds(300))
                        if self.openedByDrag, (self.app?.dropStack.count ?? 0) <= self.countBeforeDrag {
                            self.close()
                        } else {
                            self.openedByDrag = false
                        }
                    }
                }
            }
        }
    }
}

/// What the Drop Stack window shows.
struct DropStackPanelView: View {
    let app: AppModel
    let onClose: () -> Void
    let onHeight: (CGFloat) -> Void
    @AppStorage("textSize") private var textSize = 1
    @State private var targeted = false

    var body: some View {
        let s = UIScale.value(textSize)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Drop Stack")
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
                .help("Close (Esc)")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10 * s)
            // The header moves the window.
            .background(WindowDragArea())

            if app.dropStack.isEmpty {
                VStack(spacing: 12 * s) {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 32 * s, weight: .light))
                        .foregroundStyle(targeted ? Color.filetor : Color.primary.opacity(0.35))
                    Text("Drag files here to collect them")
                        .font(.system(size: 14 * s))
                        .foregroundStyle(Color.primary.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 24)
                .padding(.top, 28 * s)
                .padding(.bottom, 36 * s)
                .frame(maxWidth: .infinity)
            } else {
                DropStackList(urls: app.dropStack, scale: s) { removed in
                    app.dropStack.removeAll { removed.contains($0) }
                }
                .frame(height: DropStackList.rowHeight(s) * CGFloat(min(app.dropStack.count, 8)))
                HStack {
                    Text(app.dropStack.count == 1 ? "1 file" : "\(app.dropStack.count) files")
                        .foregroundStyle(Color.primary.opacity(0.5))
                    Spacer(minLength: 0)
                    Button("Clear") { app.dropStack.removeAll() }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.filetor)
                        .help("Remove all files from Drop Stack. The files stay where they are.")
                }
                .font(.system(size: 12 * s))
                .padding(.horizontal, 8)
                .padding(.top, 12 * s)
                .padding(.bottom, 2)
            }
        }
        .padding(12)
        .frame(width: 320 * s)
        .background {
            // A wide soft shadow plus a faint close one, like a macOS popover.
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.14), radius: 16, y: 8)
                .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        }
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(targeted ? Color.filetor : Color.primary.opacity(0.08)))
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            app.addToDropStack(urls)
            return true
        } isTargeted: { targeted = $0 }
        .fixedSize(horizontal: false, vertical: true)
        .padding(DropStackWindow.margin)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The Drop Stack button in the toolbar: opens the window, takes dropped files and counts them.
struct DropStackButton: View {
    let app: AppModel
    let showLabel: Bool
    let width: CGFloat
    @AppStorage("textSize") private var textSize = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targeted = false

    var body: some View {
        let s = UIScale.value(textSize)
        let count = app.dropStack.count
        Button { app.dropStackWindow.toggle() } label: {
            VStack(spacing: 3) {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 16 * s, weight: .light))
                    .foregroundStyle(app.dropStackOpen || targeted ? AnyShapeStyle(Color.filetor) : AnyShapeStyle(Color.primary.opacity(0.6)))
                    .frame(width: 42 * s, height: 30 * s)
                    .overlay(alignment: .topTrailing) {
                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: 10 * s, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 16 * s, minHeight: 16 * s)
                                .background(Capsule().fill(Color.filetor))
                                .id(count)
                                .transition(reduceMotion ? .opacity : .scale(scale: 0.4))
                        }
                    }
                    .animation(.spring(response: 0.3, dampingFraction: 0.55), value: count)
                if showLabel {
                    Text("Drop Stack").font(.system(size: 10.5 * s)).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
                }
            }
            .frame(width: width)
            .background(AnchorView { app.dropStackWindow.buttonView = $0 })
        }
        .buttonStyle(ToolButtonStyle())
        .help("Drop Stack: collect files from several folders")
        .dropDestination(for: URL.self) { urls, _ in
            app.addToDropStack(urls)
            return true
        } isTargeted: { targeted = $0 }
    }
}
