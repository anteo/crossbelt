import AppKit
import SwiftUI

struct TransfersWindowHost: NSViewRepresentable {
    let app: AppModel
    let isOpen: Bool
    @AppStorage("textSize") private var textSize = 1

    func makeCoordinator() -> TransfersWindowController { TransfersWindowController(app: app) }

    func makeNSView(context: Context) -> ToolPanelAnchor { ToolPanelAnchor() }

    func updateNSView(_ view: ToolPanelAnchor, context: Context) {
        let controller = context.coordinator
        let toolbarHeight = CustomToolbar.height(scale: UIScale.value(textSize), showLabels: app.toolbarModel.showLabels)
        view.windowChanged = { [weak controller] in controller?.synchronize(in: $0, toolbarHeight: toolbarHeight) }
        view.synchronize()
    }

    static func dismantleNSView(_ view: ToolPanelAnchor, coordinator: TransfersWindowController) {
        view.windowChanged = nil
        coordinator.synchronize(in: nil, toolbarHeight: 0)
    }
}

final class TransfersWindowController: ToolPanelController<ToolPanel> {
    private static let margin: CGFloat = 24

    func synchronize(in owner: NSWindow?, toolbarHeight: CGFloat) {
        if updateOwner(owner) { takePanel(restoringFocus: false)?.close() }
        guard let owner, let app, app.showTransfers else {
            takePanel(restoringFocus: true)?.close()
            return
        }
        guard panel == nil else { return }
        show(in: owner, toolbarHeight: toolbarHeight, app: app)
    }

    private func show(in owner: NSWindow, toolbarHeight: CGFloat, app: AppModel) {
        let margin = Self.margin
        let maxHeight = max(100, owner.frame.height - toolbarHeight - 18)
        let view = ToolPanelCardLayout {
            TransferList(app: app)
                .frame(maxHeight: maxHeight)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(margin)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                    DispatchQueue.main.async { [weak self] in self?.panel?.resizeKeepingTop(to: height) }
                }
        }
        let container = ToolPanel.hostingContainer(for: view)
        let size = container.frame.size
        let panel = ToolPanel(content: container)
        panel.app = app
        panel.title = L10n.text("Transfers")
        panel.onCancel = { [weak app] in app?.closeTransfers() }
        panel.monitorOutsideClicks(margin: margin, except: { [weak app] event in
            guard let anchor = app?.transfersToolbarAnchor, let window = anchor.window, event.window === window else { return false }
            return anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil))
        }, dismiss: { [weak self, weak panel, weak app] in
            guard let self, let panel, self.panel === panel, let app, !app.transfersPinned else { return }
            app.closeTransfers()
            takePanel(restoringFocus: false)?.close()
        })

        let origin = NSPoint(x: owner.frame.maxX - 14 + margin - size.width,
                             y: owner.frame.maxY - toolbarHeight - 4 + margin - size.height)
        attach(panel, to: owner, frame: NSRect(origin: origin, size: size))
    }
}
