import AppKit
import SwiftUI

/// The same Drop Stack content can live in the sidebar or in a floating window.
struct DropStackCard: View {
    let app: AppModel
    let maximumListHeight: CGFloat

    @Environment(\.appearsActive) private var appearsActive
    @AppStorage("textSize") private var textSize = 1
    @AppStorage(ThemedFolderIcon.preferenceKey) private var themedFolders = ThemedFolderIcon.enabledByDefault
    @AppStorage("folderColor") private var folderColor = "multi"
    @State private var dropTargeted = false
    @State private var focused = false

    private var scale: CGFloat { UIScale.value(textSize) }

    var body: some View {
        VStack(spacing: 5 * scale) {
            header
            stack
        }
    }

    private var header: some View {
        let context = CommandContext(app: app)
        let toggle = CommandCatalog["toggleDetachedDropStack"]
        let title = toggle.title(in: context)
        return HStack {
            if !app.dropStackDetached {
                Text(L10n.text("Drop Stack"))
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            Button { toggle.perform(in: context) } label: {
                if app.dropStackDetached {
                    Label(title, systemImage: "sidebar.left")
                } else {
                    Image(systemName: "arrow.up.right.square")
                }
            }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
        }
        .font(.system(size: 11.5 * scale))
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var stack: some View {
        let urls = app.dropStack
        let emphasized = focused && appearsActive
        let list = DropStackList(urls: urls, selection: app.dropStackSelection,
                                 scale: scale, themedFolders: themedFolders, tint: FolderTint(folderColor),
                                 selectionColor: AccentStore.shared.customColor,
                                 maximumHeight: maximumListHeight, focusRequest: app.dropStackFocusRequest,
                                 app: app, onFocusChange: { focused = $0 })

        return VStack(spacing: 8 * scale) {
            ZStack {
                if urls.isEmpty {
                    VStack(spacing: 4 * scale) {
                        Image(systemName: "square.3.layers.3d")
                            .font(.system(size: 16 * scale, weight: .light))
                        Text(L10n.text("Drag files here to collect them"))
                            .font(.system(size: 13 * scale))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12 * scale)
                } else {
                    Color.clear.frame(height: list.height)
                }
            }
            .overlay { list }
            .padding(.top, urls.isEmpty ? 0 : 6 * scale)

            if !urls.isEmpty {
                footer(count: urls.count)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6 * scale)
            }
        }
        .frame(maxHeight: app.dropStackDetached ? .infinity : nil, alignment: urls.isEmpty ? .center : .top)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(style: StrokeStyle(lineWidth: emphasized ? 2 : 1, dash: emphasized ? [] : [4, 3]))
                .foregroundStyle(emphasized || dropTargeted ? Color.crossbelt : Color.primary.opacity(0.3))
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            app.addToDropStack(urls)
            return urls.contains(where: \.isFileURL)
        } isTargeted: { dropTargeted = $0 }
        .onDisappear { focused = false }
    }

    private func footer(count: Int) -> some View {
        let fileCount = Text(L10n.count("%lld files", count)).foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                fileCount
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: 4 * scale) {
                fileCount
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 11.5 * scale))
    }

    private var actions: some View {
        HStack(spacing: 6) {
            let select = CommandCatalog["selectAll"]
            Button(select.title) { select.perform(in: CommandContext(app: app, dropStack: app.dropStack)) }
            Button(L10n.text("Clear")) { CommandCatalog["clearDropStack"].perform(in: CommandContext(app: app)) }
        }
        .buttonStyle(.plain)
    }
}

final class DropStackWindow: NSPanel {
    weak var app: AppModel?

    override func cancelOperation(_ sender: Any?) {
        app?.setDropStackDetached(false)
    }
}

/// Keeps one auxiliary window attached to the lifetime of its owning browser window.
struct DropStackWindowHost: NSViewRepresentable {
    let app: AppModel
    let detached: Bool

    final class Anchor: NSView {
        var windowChanged: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeCoordinator() -> Coordinator { Coordinator(app: app) }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        let coordinator = context.coordinator
        anchor.windowChanged = { [weak anchor, weak coordinator] in
            if let anchor { coordinator?.schedule(for: anchor) }
        }
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        context.coordinator.detached = detached
        context.coordinator.schedule(for: anchor)
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: Coordinator) {
        anchor.windowChanged = nil
        coordinator.detached = false
        coordinator.closePanel()
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        weak var app: AppModel?
        var detached = false
        private(set) var panel: DropStackWindow?

        init(app: AppModel) { self.app = app }

        func schedule(for anchor: Anchor) {
            DispatchQueue.main.async { [weak self, weak anchor] in
                if let anchor { self?.synchronize(in: anchor.window) }
            }
        }

        func synchronize(in owner: NSWindow?) {
            guard detached, let owner, let app else {
                closePanel(returningFocus: owner != nil)
                return
            }
            if panel?.parent === owner { return }
            closePanel()

            let size = NSSize(width: 300, height: 282)
            let visible = owner.screen?.visibleFrame ?? owner.frame
            let x = max(visible.minX, min(owner.frame.minX + 16, visible.maxX - size.width))
            let y = max(visible.minY + 28, owner.frame.maxY - 100 - size.height)
            let panel = DropStackWindow(contentRect: NSRect(origin: NSPoint(x: x, y: y), size: size),
                                        styleMask: [.titled, .closable, .resizable, .utilityWindow],
                                        backing: .buffered, defer: false)
            panel.title = L10n.text("Drop Stack")
            panel.app = app
            panel.delegate = self
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.contentMinSize = NSSize(width: 245, height: 162)
            panel.contentView = NSHostingView(rootView:
                GeometryReader { geometry in
                    DropStackCard(app: app, maximumListHeight: max(0, geometry.size.height - 70))
                }
                .padding(12)
            )

            self.panel = panel
            owner.addChildWindow(panel, ordered: .above)
            panel.makeKeyAndOrderFront(nil)
        }

        func closePanel(returningFocus: Bool = false) {
            guard let panel else { return }
            self.panel = nil
            let owner = panel.parent
            let returnFocus = returningFocus && panel.isKeyWindow && owner?.isVisible == true
            owner?.removeChildWindow(panel)
            panel.close()
            if returnFocus, let owner, let app {
                owner.makeKeyAndOrderFront(nil)
                _ = app.focusDropStack(from: app.active)
            }
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard sender === panel, let app else { return true }
            app.setDropStackDetached(false)
            return false
        }
    }
}
