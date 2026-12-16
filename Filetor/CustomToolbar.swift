import SwiftUI
import AppKit

// MARK: - Window drag area (the window has no title bar, the toolbar moves it)

private final class DragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragNSView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct ToolbarMenuAnchor: NSViewRepresentable {
    final class AnchorView: NSView {
        func item(_ title: String, enabled: Bool = true, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            item.representedObject = action
            return item
        }

        @objc private func performAction(_ item: NSMenuItem) {
            (item.representedObject as? () -> Void)?()
        }
    }

    let view: AnchorView

    func makeNSView(context: Context) -> AnchorView { view }
    func updateNSView(_ nsView: AnchorView, context: Context) {}
}

// MARK: - Button style

private struct ToolButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .contentShape(Rectangle())
    }
}

/// Back and Forward halves: the glyph and half of the capsule turn blue while pressed.
private struct NavHalfStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? AnyShapeStyle(Color.filetor) : AnyShapeStyle(Color.primary.opacity(0.6)))
            .background(configuration.isPressed ? Color.filetor.opacity(0.18) : Color.clear)
            .opacity(isEnabled ? 1 : 0.35)
    }
}

struct ToolButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ToolButtonBody(configuration: configuration)
    }
}

// MARK: - Toolbar

struct CustomToolbar: View {
    let app: AppModel
    @AppStorage("textSize") private var textSize = 1
    @State private var moreMenuAnchor = ToolbarMenuAnchor.AnchorView()

    private static let viewModes = [
        (mode: 1, title: "As Icons", symbol: "square.grid.2x2"),
        (mode: 0, title: "As List", symbol: "list.bullet"),
        (mode: 2, title: "As Columns", symbol: "rectangle.split.3x1"),
    ]

    private var model: ToolbarModel { app.toolbarModel }
    private var s: CGFloat { UIScale.value(textSize) }
    private var spacing: CGFloat { 5 * s }
    private var inset: CGFloat { 8 * s }
    private var controlHeight: CGFloat { 32 * s }
    private var buttonWidth: CGFloat { (model.showLabels ? 60 : 34) * s }
    private var sidebarHidden: Bool { app.sidebarVisibility == .detailOnly }

    static func height(scale: CGFloat, showLabels: Bool) -> CGFloat {
        (showLabels ? 54 : 48) * scale
    }

    private func width(_ kind: String) -> CGFloat {
        switch kind {
        case "backfwd": return (model.showLabels ? 76 : 66) * s
        case "title": return 116 * s
        case "search": return 180 * s
        case "view": return 100 * s
        case "space": return 16 * s
        case "flex": return 0
        default: return buttonWidth
        }
    }

    private func split(available: CGFloat) -> (visible: ArraySlice<ToolbarEntry>, hidden: ArraySlice<ToolbarEntry>) {
        var remaining = available
        let end = model.entries.firstIndex { entry in
            remaining -= width(entry.kind) + spacing
            return remaining < 0
        } ?? model.entries.endIndex
        return (model.entries[..<end], model.entries[end...])
    }

    private func canOverflow(_ entry: ToolbarEntry) -> Bool {
        entry.kind != "flex" && entry.kind != "space" && entry.kind != "title"
    }

    var body: some View {
        GeometryReader { geo in
            // Sidebar visibility changes before the detail column moves. Keep the
            // toolbar clear of the window controls using the column's current position.
            let detailLeading = geo.frame(in: .global).minX
            let leadingInset = inset + max(0, 72 - detailLeading)
            let transfersWidth = app.transfers.showsIndicator ? buttonWidth + spacing : 0
            let available = geo.size.width - leadingInset - inset - buttonWidth - transfersWidth
            let first = split(available: available)
            let parts = first.hidden.contains(where: canOverflow)
                ? split(available: available - buttonWidth - spacing)
                : first
            let hiddenButtons = parts.hidden.filter(canOverflow)

            HStack(alignment: .top, spacing: spacing) {
                sidebarButton
                if model.entries.isEmpty {
                    toolbarButton("Customize", symbol: "gearshape", tip: "Customize Toolbar…") {
                        app.showCustomize = true
                    }
                }
                ForEach(parts.visible) { entry in entryView(entry) }
                if !hiddenButtons.isEmpty {
                    toolbarButton("More", symbol: "chevron.right.2") {
                        showOverflowMenu(Array(hiddenButtons))
                    }
                    .background(ToolbarMenuAnchor(view: moreMenuAnchor).allowsHitTesting(false))
                }
                if app.transfers.showsIndicator {
                    transferButton
                }
            }
            .padding(.leading, leadingInset)
            .padding(.trailing, inset)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
        .frame(height: Self.height(scale: s, showLabels: model.showLabels))
        .focusEffectDisabled()
        .background(WindowDragArea())
        .background(Color(nsColor: .windowBackgroundColor))
        .contextMenu {
            Button("Customize Toolbar…") { app.showCustomize = true }
            if model.entries.isEmpty {
                Button("Restore Defaults") { model.restoreDefaults() }
            }
            Button(model.showLabels ? "Icon Only" : "Icon and Text") {
                model.showLabels.toggle()
                model.save()
            }
        }
    }

    private var sidebarButton: some View {
        toolbarButton(
            "Sidebar", symbol: "sidebar.left", tip: sidebarHidden ? "Show Sidebar" : "Hide Sidebar",
            isOn: !sidebarHidden
        ) {
            app.sidebarVisibility = sidebarHidden ? .all : .detailOnly
        }
    }

    private func showOverflowMenu(_ entries: [ToolbarEntry]) {
        guard moreMenuAnchor.window != nil else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry.kind {
            case "backfwd":
                menu.addItem(moreMenuAnchor.item("Back", enabled: app.active.canGoBack) { app.active.goBack() })
                menu.addItem(moreMenuAnchor.item("Forward", enabled: app.active.canGoForward) { app.active.goForward() })
            case "search":
                menu.addItem(moreMenuAnchor.item("Search…") { app.activateSearch() })
            case "view":
                let viewMenu = NSMenu()
                for mode in Self.viewModes {
                    viewMenu.addItem(moreMenuAnchor.item(mode.title) { app.active.viewMode = mode.mode })
                }
                let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
                viewItem.submenu = viewMenu
                menu.addItem(viewItem)
            default:
                if let def = ToolCatalog.def(entry.kind) {
                    menu.addItem(moreMenuAnchor.item(def.title, enabled: !isDisabled(def)) { def.run(app) })
                }
            }
        }
        let origin = NSPoint(x: moreMenuAnchor.bounds.minX, y: moreMenuAnchor.bounds.minY)
        menu.popUp(positioning: nil, at: origin, in: moreMenuAnchor)
    }

    private func isDisabled(_ def: ToolDef) -> Bool {
        (def.needsSelection && app.active.selection.isEmpty) || (def.needsDual && !app.dual)
    }

    @ViewBuilder
    private func entryView(_ entry: ToolbarEntry) -> some View {
        switch entry.kind {
        case "flex":
            Spacer(minLength: 0)
        case "space":
            Color.clear.frame(width: width(entry.kind), height: controlHeight)
        case "backfwd":
            itemLabel("Back/Forward", width: width(entry.kind)) {
                capsule {
                    HStack(spacing: 0) {
                        navButton("Back", symbol: "chevron.left", disabled: !app.active.canGoBack) {
                            app.active.goBack()
                        }
                        Rectangle().fill(Color.primary.opacity(0.13))
                            .frame(width: 1, height: 15 * s)
                        navButton("Forward", symbol: "chevron.right", disabled: !app.active.canGoForward) {
                            app.active.goForward()
                        }
                    }
                    .buttonStyle(NavHalfStyle())
                }
            }
        case "title":
            Text(app.active.title)
                .font(.system(size: 14 * s, weight: .semibold))
                .lineLimit(1)
                .frame(width: width(entry.kind), height: controlHeight, alignment: .leading)
        case "view":
            itemLabel("View", width: width(entry.kind)) {
                capsule {
                    HStack(spacing: 1) {
                        ForEach(Self.viewModes, id: \.mode) { item in
                            let selected = app.active.viewMode == item.mode
                            Button { app.active.viewMode = item.mode } label: {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 14 * s))
                                    .foregroundStyle(selected ? Color.filetor : Color.primary.opacity(0.8))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(selected ? Color.primary.opacity(0.10) : .clear, in: Capsule())
                                    .accessibilityLabel(Text(item.title))
                            }
                            .buttonStyle(ToolButtonStyle())
                            .help(item.title)
                        }
                    }
                    .padding(3 * s)
                }
            }
        case "search":
            @Bindable var pane = app.active
            itemLabel("Filter Field", width: width(entry.kind)) {
                FilterField(text: $pane.filter, subfolders: $pane.searchSubfolders, focusTrigger: app.focusSearch, onAsk: { pane.askAI(pane.filter) })
                    .onAppear { app.searchFieldVisible = true; app.showFilterBar = false }
                    .onDisappear { app.searchFieldVisible = false }
            }
        default:
            if let def = ToolCatalog.def(entry.kind) {
                toolbarButton(
                    def.title, symbol: def.symbol, tip: def.tip,
                    isOn: def.isOn?(app) ?? false,
                    showsBadge: entry.kind == "customize" && app.updater.isAvailable
                ) { def.run(app) }
                    .disabled(isDisabled(def))
            }
        }
    }

    private func navButton(_ title: String, symbol: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14 * s, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .accessibilityLabel(Text(title))
        }
        .disabled(disabled)
        .help(title)
    }

    private func itemLabel<Content: View>(
        _ title: String, width: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 2 * s) {
            content().frame(width: width, height: controlHeight)
            if model.showLabels {
                Text(title)
                    .font(.system(size: 10 * s))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: width, height: 13 * s)
            }
        }
    }

    private func capsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .background(Color.primary.opacity(0.075), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5) }
            .clipShape(Capsule())
    }

    private func toolbarButton(
        _ title: String, symbol: String, tip: String? = nil, isOn: Bool = false,
        showsBadge: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            itemLabel(title, width: buttonWidth) {
                capsule {
                    Image(systemName: symbol)
                        .font(.system(size: 15 * s))
                        .foregroundStyle(isOn ? Color.filetor : Color.primary.opacity(0.8))
                        .frame(width: 34 * s, height: controlHeight)
                        .overlay(alignment: .topTrailing) {
                            if showsBadge {
                                Circle().fill(Color.filetor)
                                    .frame(width: 7 * s, height: 7 * s)
                                    .offset(x: -3 * s, y: 3 * s)
                            }
                        }
                }
            }
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(Text(tip ?? title))
        .help(tip ?? title)
    }

    private var transferButton: some View {
        let failedOnly = !app.transfers.hasActive
        let orange = Color(red: 0.976, green: 0.451, blue: 0.086)
        let progress = app.transfers.overall

        return Button { app.showTransfers.toggle() } label: {
            itemLabel(failedOnly ? "Failed" : "\(Int(progress * 100))%", width: buttonWidth) {
                capsule {
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1.2 * s)
                        Circle()
                            .trim(from: 0, to: failedOnly ? 1 : max(0.04, min(1, progress)))
                            .stroke(failedOnly ? orange : Color.filetor, style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.25), value: progress)
                        Image(systemName: failedOnly ? "exclamationmark" : "arrow.left.arrow.right")
                            .font(.system(size: 8.5 * s, weight: failedOnly ? .semibold : .regular))
                            .foregroundStyle(failedOnly ? orange : Color.primary.opacity(0.6))
                    }
                    .frame(width: 20 * s, height: 20 * s)
                    .frame(width: 34 * s, height: controlHeight)
                }
            }
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel("Transfers")
        .help("Transfers")
    }
}

// MARK: - Filter field

struct FilterField: View {
    @Binding var text: String
    var subfolders: Binding<Bool>?
    var focusTrigger = 0
    var onAsk: (() -> Void)? = nil
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("aiProvider") private var aiProvider = 0
    @FocusState private var focused: Bool

    var body: some View {
        let s = UIScale.value(textSize)
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(aiProvider != 0 && onAsk != nil ? "Filter or ask AI" : "Filter selected pane", text: $text).textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { if aiProvider != 0, !text.isEmpty { onAsk?() } }
                .onChange(of: focusTrigger) { _, _ in focused = true }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            if let onAsk, aiProvider != 0, !text.isEmpty {
                Button { onAsk() } label: { Image(systemName: "sparkles") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.filetor)
                    .help("Ask AI (↩)")
            }
            if let subfolders {
                Button { subfolders.wrappedValue.toggle() } label: {
                    Image(systemName: subfolders.wrappedValue ? "folder.fill" : "folder")
                }
                .buttonStyle(.plain)
                .foregroundStyle(subfolders.wrappedValue ? Color.filetor : Color.secondary)
                .help(subfolders.wrappedValue ? "Searching subfolders" : "Search subfolders")
            }
        }
        .font(.system(size: 12.5 * s))
        .padding(.horizontal, 8)
        .padding(.vertical, 4 * s)
        .frame(width: 174 * s)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Customize sheet

struct CustomizeSheet: View {
    let app: AppModel
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1

    private var model: ToolbarModel { app.toolbarModel }

    var body: some View {
        @Bindable var tb = app.toolbarModel
        let s = UIScale.value(textSize)

        VStack(alignment: .leading, spacing: 16) {
            Text("Customize Toolbar").font(.system(size: 22 * s))
            Text("Click an item to add or remove it, or drag it into the toolbar below. Drag items in the toolbar to reorder them, or out of it to remove them.")
                .foregroundStyle(.secondary)

            WrapGrid(cellWidth: 118 * s, rowSpacing: 14 * s) {
                ForEach(ToolCatalog.palette, id: \.self) { kind in
                    paletteCell(kind, s)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                if let p = items.first { model.removeDropped(p) }
                return true
            }

            Text("Toolbar").foregroundStyle(.secondary)
            WrapGrid(cellWidth: 118 * s, rowSpacing: 14 * s) {
                ForEach(model.entries) { entry in
                    stripCell(entry, s)
                }
            }
            .frame(height: stripHeight(s))
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.025)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.15)))
            .dropDestination(for: String.self) { items, _ in
                if let p = items.first { model.drop(p, before: nil) }
                return true
            }

            HStack(spacing: 12) {
                Text("Show")
                SegmentedChoice(
                    options: ["Icon and Text", "Icon Only"],
                    selection: Binding(
                        get: { tb.showLabels ? 0 : 1 },
                        set: { tb.showLabels = ($0 == 0); model.save() }
                    ),
                    scale: s
                )
                Button("Restore Defaults") { model.restoreDefaults() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .background { Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0) }
            }
        }
        .font(.system(size: 13 * s))
        .padding(24)
        .frame(width: min(780 * s, 1180))
    }

    /// Height of the toolbar strip for the current entry count (computed, so the grey box always fits every row).
    private func stripHeight(_ s: CGFloat) -> CGFloat {
        let inner = min(780 * s, 1180) - 48 - 28
        let cols = max(1, Int(inner / (118 * s)))
        let rows = max(1, (model.entries.count + cols - 1) / cols)
        let cellH = 38 * s + 6 * s + 19 * s
        return CGFloat(rows) * cellH + CGFloat(rows - 1) * 14 * s
    }

    private func bubble(_ kind: String, _ s: CGFloat) -> some View {
        let line = Color.primary.opacity(0.18)
        let h = 38 * s
        return ZStack {
            switch kind {
            case "backfwd":
                Capsule().fill(Color(nsColor: .controlBackgroundColor)).overlay(Capsule().strokeBorder(line))
                    .frame(width: 58 * s, height: h * 0.8)
                HStack(spacing: 8 * s) {
                    Image(systemName: "chevron.left"); Image(systemName: "chevron.right")
                }
                .font(.system(size: 12 * s, weight: .medium))
            case "title":
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(Circle().strokeBorder(line))
                    .frame(width: h, height: h)
                Image(systemName: "folder").font(.system(size: 14 * s))
            case "flex":
                RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(line))
                    .frame(width: 50 * s, height: h * 0.75)
                Rectangle().fill(Color.primary.opacity(0.45)).frame(width: 30 * s, height: 1)
            case "space":
                RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(line))
                    .frame(width: 30 * s, height: 30 * s)
            case "search":
                Capsule().fill(Color.primary.opacity(0.07)).frame(width: 60 * s, height: h * 0.7)
                HStack {
                    Image(systemName: "magnifyingglass").font(.system(size: 12 * s))
                        .foregroundStyle(Color.primary.opacity(0.6))
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12 * s)
                .frame(width: 60 * s)
            default:
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(Circle().strokeBorder(line))
                    .frame(width: h, height: h)
                Image(systemName: ToolCatalog.symbol(kind))
                    .font(.system(size: 14 * s, weight: .regular))
            }
        }
        .frame(height: h)
    }

    private func cell(_ kind: String, _ s: CGFloat) -> some View {
        VStack(spacing: 6 * s) {
            bubble(kind, s)
            Text(ToolCatalog.title(kind))
                .font(.system(size: 13 * s))
                .foregroundStyle(Color.primary.opacity(0.6))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func paletteCell(_ kind: String, _ s: CGFloat) -> some View {
        let present = model.contains(kind) && kind != "space" && kind != "flex"
        return cell(kind, s)
            .opacity(present ? 0.35 : 1)
            .onTapGesture { model.toggle(kind) }
            .draggable("new:" + kind)
    }

    private func stripCell(_ entry: ToolbarEntry, _ s: CGFloat) -> some View {
        cell(entry.kind, s)
            .draggable("move:" + entry.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
                if let p = items.first { model.drop(p, before: entry.id) }
                return true
            }
    }
}
