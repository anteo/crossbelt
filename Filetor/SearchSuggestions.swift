import SwiftUI
import AppKit

/// The menu of typed filters under the search field. It never takes the keyboard,
/// so typing goes on in the field.
final class SearchSuggestions {
    weak var anchor: NSView?
    var onPick: ((String) -> Void)?

    private var panel: NSPanel?
    private var monitor: Any?
    var isEmpty: (() -> Bool)?

    static let width: CGFloat = 280
    /// Clear space around the card, so that its shadow is not cut off.
    static let margin: CGFloat = 24

    private final class FirstClickHost<V: View>: NSHostingView<V> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    /// Watches the clicks: on the field opens the menu, anywhere else closes it.
    func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.clicked(event)
            return event
        }
    }

    private func clicked(_ event: NSEvent) {
        if let panel, event.window === panel { return }
        if let anchor, event.window === anchor.window {
            let point = anchor.convert(event.locationInWindow, from: nil)
            // The buttons at the end of the field (clear, ask AI, subfolders) do not open the menu.
            let buttons: CGFloat = isEmpty?() == false ? 80 : 32
            if anchor.bounds.contains(point), point.x < anchor.bounds.maxX - buttons {
                show()
                return
            }
        }
        close()
    }

    func show() {
        Task {
            // The field widens when it gets the focus; place the menu after that.
            try? await Task.sleep(for: .milliseconds(60))
            guard panel == nil, let anchor, let window = anchor.window else { return }
            let view = SearchSuggestionList { [weak self] key in
                self?.close()
                self?.onPick?(key)
            }
            let hosting = FirstClickHost(rootView: view)
            let size = hosting.fittingSize
            let field = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let m = Self.margin
            let x = min(field.minX, window.frame.maxX - Self.width - 8)
            let frame = NSRect(x: x - m, y: field.minY - 6 + m - size.height, width: size.width, height: size.height)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            panel.contentView = hosting
            window.addChildWindow(panel, ordered: .above)
            self.panel = panel
        }
    }

    var isOpen: Bool { panel != nil }

    func close() {
        guard let panel else { return }
        self.panel = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func stop() {
        close()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private struct SearchSuggestionList: View {
    let onPick: (String) -> Void
    @AppStorage("textSize") private var textSize = 1
    @State private var hovered: String?

    private static let rows: [(key: String, example: String, hint: String)] = [
        ("ext:", "ext:pdf", "File extension"),
        ("kind:", "kind:image", "image, video, audio, folder"),
        ("size:", "size:>10mb", "Larger or smaller than"),
        ("date:", "date:week", "today, week, month, year")
    ]

    var body: some View {
        let s = UIScale.value(textSize)
        VStack(spacing: 2) {
            ForEach(Self.rows, id: \.key) { row in
                let on = hovered == row.key
                Button { onPick(row.key) } label: {
                    HStack(spacing: 8) {
                        Text(row.example).foregroundStyle(on ? Color.white : Color.primary)
                        Spacer(minLength: 8)
                        Text(row.hint).foregroundStyle(on ? Color.white.opacity(0.85) : Color.secondary)
                    }
                    .font(.system(size: 12.5 * s))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: 28 * s)
                    .background(on ? Color.filetor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? row.key : (hovered == row.key ? nil : hovered) }
                .help("Add \(row.key) to the search")
            }
        }
        .padding(6)
        .frame(width: SearchSuggestions.width)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .padding(SearchSuggestions.margin)
    }
}
