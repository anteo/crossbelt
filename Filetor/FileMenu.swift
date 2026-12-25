import SwiftUI
import AppKit

/// Takes only right-clicks (and Control-clicks) and shows the file menu of the list; other clicks go through.
/// Used by the icon, column and gallery views.
struct FileMenuCatcher: NSViewRepresentable {
    let pane: PaneModel
    let app: AppModel
    /// Nil for the empty space.
    let url: URL?
    /// The items of the view, so the menu knows which of them are folders, packages or tagged.
    let items: () -> [FileItem]
    var prepare: () -> Void = {}

    final class Catcher: NSView {
        var build: (() -> NSMenu?)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let isMenuClick = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return isMenuClick ? super.hitTest(point) : nil
        }

        override func menu(for event: NSEvent) -> NSMenu? { build?() }
    }

    /// The menu commands live in the list's coordinator, which has to stay alive while the menu is used.
    final class Holder {
        var list: FileTableView.Coordinator?
    }

    func makeCoordinator() -> Holder { Holder() }

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) {
        let holder = context.coordinator
        view.build = {
            prepare()
            // A right-click does not make the pane active by itself, and the menu commands act on the active pane.
            if let i = app.groups.firstIndex(where: { $0.current === pane }) { app.activeIndex = i }
            if let url, !pane.selection.contains(url) { pane.selection = [url] }
            let shown = items()
            let list = FileTableView.Coordinator(FileTableView(
                pane: pane, app: app, items: shown, selection: pane.selection, sortOrder: pane.sortOrder,
                scale: 1, striped: false, compact: false, iconSize: 16, showExtensions: true, truncateMiddle: true,
                dateStyle: 0, previews: false, themed: false, tint: 0, loading: [],
                showFolder: pane.searchActive || pane.tagFilter != nil))
            list.items = shown
            holder.list = list
            let menu = NSMenu()
            list.fillFileMenu(menu, urls: url == nil ? [] : pane.selection)
            return menu
        }
    }
}

/// The name of an item being renamed, for the views without a table. Return confirms, Esc cancels.
struct InlineNameField: View {
    let pane: PaneModel
    let app: AppModel
    let fontSize: CGFloat
    var alignment: TextAlignment = .center
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var app = app
        TextField("Name", text: $app.renameText)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: fontSize))
            .multilineTextAlignment(alignment)
            .focused($focused)
            .onAppear { pane.isRenaming = true; focused = true }
            .onDisappear { pane.isRenaming = false }
            .onSubmit { Self.finish(pane, self.app) }
            .onExitCommand { self.app.renameTarget = nil }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { Self.finish(pane, self.app) }
            }
    }

    /// Renames to the typed name, if a name is being edited, and keeps the renamed item selected.
    static func finish(_ pane: PaneModel, _ app: AppModel) {
        guard let old = app.renameTarget else { return }
        let name = app.renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        app.commitRename()
        guard !name.isEmpty, name != old.lastPathComponent, !FileManager.default.fileExists(atPath: old.path) else { return }
        // A folder URL ends with a slash, so it is made after the file exists.
        let new = URL(fileURLWithPath: old.deletingLastPathComponent().appending(path: name).path)
        guard FileManager.default.fileExists(atPath: new.path) else { return }
        pane.selection = [new]
        // An open column of a renamed folder follows the new name.
        if let i = pane.columnChain.firstIndex(where: { $0.path == old.path }) {
            pane.columnChain = Array(pane.columnChain.prefix(i)) + [new]
        }
    }
}
