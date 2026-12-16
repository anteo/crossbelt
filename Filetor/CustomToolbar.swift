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

    private var model: ToolbarModel { app.toolbarModel }
    private var s: CGFloat { UIScale.value(textSize) }

    private var buttonWidth: CGFloat { (model.showLabels ? 62 : 44) * s }

    private func width(_ kind: String) -> CGFloat {
        switch kind {
        case "backfwd": return 100 * s
        case "title": return 190 * s
        case "search": return 180 * s
        case "view": return 120 * s
        case "space": return 18 * s
        case "flex": return 0
        default: return buttonWidth
        }
    }

    private func split(available: CGFloat) -> (visible: [ToolbarEntry], hidden: [ToolbarEntry]) {
        var used: CGFloat = 0
        var visible: [ToolbarEntry] = []
        var index = 0
        for e in model.entries {
            let w = width(e.kind) + 6
            if used + w > available { break }
            used += w
            visible.append(e)
            index += 1
        }
        return (visible, Array(model.entries[index...]))
    }

    var body: some View {
        GeometryReader { geo in
            let transfersWidth: CGFloat = app.transfers.showsIndicator ? 70 * s : 0
            let base = geo.size.width - 28 - transfersWidth
            let first = split(available: base)
            let parts = first.hidden.isEmpty ? first : split(available: base - 40 * s)
            let hiddenButtons = parts.hidden.filter { $0.kind != "flex" && $0.kind != "space" && $0.kind != "title" }

            HStack(alignment: .center, spacing: 6) {
                if model.entries.isEmpty {
                    Spacer(minLength: 0)
                    Button("Customize Toolbar…") { app.showCustomize = true }
                    Button("Restore Defaults") { model.restoreDefaults() }
                }
                ForEach(parts.visible) { entry in
                    entryView(entry)
                }
                if !parts.hidden.isEmpty {
                    if !parts.visible.contains(where: { $0.kind == "flex" }) { Spacer(minLength: 0) }
                    Menu {
                        ForEach(hiddenButtons) { entry in
                            overflowItem(entry)
                        }
                    } label: {
                        Image(systemName: "chevron.right.2")
                            .font(.system(size: 16 * s, weight: .regular))
                            .foregroundStyle(Color.primary.opacity(0.75))
                            .frame(width: 32 * s, height: 30 * s)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 36 * s)
                    .help("More")
                }
                if app.transfers.showsIndicator {
                    TransferButton(app: app, showLabel: model.showLabels)
                }
            }
            .padding(.horizontal, 14)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
        }
        .frame(height: 64 * s)
        .focusEffectDisabled()
        .background(WindowDragArea())
        .background(Color(nsColor: .windowBackgroundColor))
        .contextMenu {
            Button("Customize Toolbar…") { app.showCustomize = true }
            Button(model.showLabels ? "Icon Only" : "Icon and Text") {
                model.showLabels.toggle()
                model.save()
            }
        }
    }

    @ViewBuilder
    private func overflowItem(_ entry: ToolbarEntry) -> some View {
        if entry.kind == "backfwd" {
            Button("Back") { app.active.goBack() }.disabled(!app.active.canGoBack)
            Button("Forward") { app.active.goForward() }.disabled(!app.active.canGoForward)
        } else if entry.kind == "search" {
            Button("Search…") { app.activateSearch() }
        } else if entry.kind == "view" {
            Menu("View") {
                Button("As List") { app.active.viewMode = 0 }
                Button("As Icons") { app.active.viewMode = 1 }
                Button("As Columns") { app.active.viewMode = 2 }
            }
        } else if let def = ToolCatalog.def(entry.kind) {
            Button(def.title) { def.run(app) }
                .disabled(isDisabled(def))
        }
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
            Spacer().frame(width: 18 * s)
        case "backfwd":
            VStack(spacing: 3) {
                HStack(spacing: 0) {
                    Button { app.active.goBack() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15 * s, weight: .regular))
                            .frame(width: 34 * s, height: 28 * s)
                            .contentShape(Rectangle())
                    }
                    .disabled(!app.active.canGoBack)
                    .help("Back")
                    Button { app.active.goForward() } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 15 * s, weight: .regular))
                            .frame(width: 34 * s, height: 28 * s)
                            .contentShape(Rectangle())
                    }
                    .disabled(!app.active.canGoForward)
                    .help("Forward")
                }
                .buttonStyle(NavHalfStyle())
                .clipShape(Capsule())
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                if model.showLabels {
                    Text("Back/Forward").font(.system(size: 10.5 * s)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 100 * s, alignment: .leading)
        case "title":
            Text(app.active.title)
                .font(.system(size: 18 * s, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 190 * s, alignment: .leading)
        case "view":
            @Bindable var pane = app.active
            VStack(spacing: 3) {
                HStack(spacing: 2) {
                    ForEach(Array(["list.bullet", "square.grid.2x2", "rectangle.split.3x1"].enumerated()), id: \.offset) { i, name in
                        Image(systemName: name)
                            .font(.system(size: 13 * s))
                            .foregroundStyle(pane.viewMode == i ? AnyShapeStyle(Color.filetor) : AnyShapeStyle(Color.primary.opacity(0.6)))
                            .frame(width: 34 * s, height: 24 * s)
                            .background {
                                if pane.viewMode == i {
                                    RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor))
                                        .shadow(color: .black.opacity(0.12), radius: 0.8, y: 0.5)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { pane.viewMode = i }
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))
                .frame(height: 30 * s)
                if model.showLabels {
                    Text("View").font(.system(size: 10.5 * s)).foregroundStyle(Color.primary.opacity(0.6))
                }
            }
            .frame(width: 118 * s)
        case "search":
            @Bindable var pane = app.active
            VStack(spacing: 3) {
                FilterField(text: $pane.filter, subfolders: $pane.searchSubfolders, focusTrigger: app.focusSearch, onAsk: { pane.askAI(pane.filter) })
                    .onAppear { app.searchFieldVisible = true; app.showFilterBar = false }
                    .onDisappear { app.searchFieldVisible = false }
                if model.showLabels {
                    Text("Search").font(.system(size: 10.5 * s)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 180 * s)
        default:
            if let def = ToolCatalog.def(entry.kind) {
                Button { def.run(app) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: def.symbol)
                            .font(.system(size: 16 * s, weight: .light))
                            .foregroundStyle((def.isOn?(app) ?? false) ? AnyShapeStyle(Color.filetor) : AnyShapeStyle(Color.primary.opacity(0.6)))
                            .frame(width: 42 * s, height: 30 * s)
                            .overlay(alignment: .topTrailing) {
                                if entry.kind == "customize" && app.updater.isAvailable {
                                    Circle().fill(Color.filetor)
                                        .frame(width: 9 * s, height: 9 * s)
                                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                                        .offset(x: -5 * s, y: 1 * s)
                                }
                            }
                        if model.showLabels {
                            Text(def.title).font(.system(size: 10.5 * s)).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
                        }
                    }
                    .frame(width: buttonWidth - 4)
                }
                .buttonStyle(ToolButtonStyle())
                .disabled(isDisabled(def))
                .help(def.tip ?? def.title)
            }
        }
    }
}

struct TransferButton: View {
    let app: AppModel
    let showLabel: Bool
    @AppStorage("textSize") private var textSize = 1

    var body: some View {
        let s = UIScale.value(textSize)
        // Only failed transfers are left: the ring turns orange and the label says Failed.
        let failedOnly = !app.transfers.hasActive
        let orange = Color(red: 0.976, green: 0.451, blue: 0.086)
        Button { app.showTransfers.toggle() } label: {
            VStack(spacing: 3) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1.2 * s)
                    Circle()
                        .trim(from: 0, to: failedOnly ? 1 : max(0.04, min(1, app.transfers.overall)))
                        .stroke(failedOnly ? orange : Color.filetor, style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: app.transfers.overall)
                    Image(systemName: failedOnly ? "exclamationmark" : "arrow.left.arrow.right")
                        .font(.system(size: 8.5 * s, weight: failedOnly ? .semibold : .regular))
                        .foregroundStyle(failedOnly ? orange : Color.primary.opacity(0.6))
                }
                .frame(width: 21 * s, height: 21 * s)
                .frame(width: 42 * s, height: 30 * s)
                if showLabel {
                    Text(failedOnly ? "Failed" : "\(Int(app.transfers.overall * 100))%").font(.system(size: 10.5 * s)).foregroundStyle(Color.primary.opacity(0.6))
                }
            }
            .frame(width: 58 * s)
        }
        .buttonStyle(ToolButtonStyle())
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
    private nonisolated enum DropTarget: Hashable, Sendable {
        case palette
        case toolbar
        case entry(UUID)
    }

    private nonisolated struct DropFrames: PreferenceKey {
        static let defaultValue: [DropTarget: CGRect] = [:]

        static func reduce(value: inout [DropTarget: CGRect], nextValue: () -> [DropTarget: CGRect]) {
            value.merge(nextValue()) { _, frame in frame }
        }
    }

    private struct DragPreview {
        let kind: String
        let location: CGPoint
    }

    private static let dragSpace = "toolbarCustomization"

    let app: AppModel
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @GestureState private var dragPreview: DragPreview? = nil
    @State private var dropFrames: [DropTarget: CGRect] = [:]
    @State private var dragCancelled = false

    private var model: ToolbarModel { app.toolbarModel }
    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Customize Toolbar").font(.system(size: 22 * s))
            palette
            VStack(alignment: .leading, spacing: 6) {
                Text("Toolbar").foregroundStyle(.secondary)
                toolbar
            }
            footer
        }
        .font(.system(size: 13 * s))
        .padding(24)
        .frame(minWidth: 0, maxWidth: min(780 * s, 1180), minHeight: 0, maxHeight: 860 * s)
        .overlay {
            if let dragPreview, !dragCancelled {
                cell(dragPreview.kind, s)
                    .frame(width: 118 * s)
                    .position(dragPreview.location)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(name: Self.dragSpace)
        .onPreferenceChange(DropFrames.self) { [frames = $dropFrames] in frames.wrappedValue = $0 }
        .onChange(of: dragPreview != nil) { _, isDragging in
            if !isDragging { dragCancelled = false }
        }
        .background {
            Button("") {
                if dragPreview != nil {
                    dragCancelled = true
                } else {
                    dismiss()
                }
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
        }
    }

    private var palette: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Click an item to add or remove it. Drag items into the toolbar to add or reorder them, or back to this list to remove them.")
                    .foregroundStyle(.secondary)

                WrapGrid(cellWidth: 118 * s, rowSpacing: 14 * s) {
                    ForEach(ToolCatalog.palette, id: \.self) { kind in
                        paletteCell(kind, s)
                    }
                }
            }
        }
        .background { dropFrame(for: .palette) }
    }

    private var toolbar: some View {
        ScrollView(.vertical) {
            WrapGrid(cellWidth: 118 * s, rowSpacing: 14 * s) {
                ForEach(model.entries) { entry in
                    stripCell(entry, s)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.025)))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.15))
                .allowsHitTesting(false)
        }
        .background { dropFrame(for: .toolbar) }
    }

    private func dropFrame(for target: DropTarget) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(
                key: DropFrames.self,
                value: [target: geometry.frame(in: .named(Self.dragSpace))]
            )
        }
        .allowsHitTesting(false)
    }

    private func dragGesture(kind: String, payload: String) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.dragSpace))
            .updating($dragPreview) { value, preview, _ in
                preview = DragPreview(kind: kind, location: value.location)
            }
            .onEnded { value in
                guard !dragCancelled else { return }
                let location = value.location
                if dropFrames[.toolbar]?.contains(location) == true {
                    let target = model.entries.first { dropFrames[.entry($0.id)]?.contains(location) == true }
                    model.drop(payload, before: target?.id)
                } else if dropFrames[.palette]?.contains(location) == true {
                    model.removeDropped(payload)
                }
            }
    }

    private var footer: some View {
        let displayMode = HStack(spacing: 12) {
            Text("Show")
            SegmentedChoice(
                options: ["Icon and Text", "Icon Only"],
                selection: Binding(
                    get: { model.showLabels ? 0 : 1 },
                    set: { model.showLabels = ($0 == 0); model.save() }
                ),
                scale: s
            )
        }
        let restoreDefaults = Button("Restore Defaults") { model.restoreDefaults() }
            .buttonStyle(PathsButtonStyle(scale: s))
        let done = Button("Done") { dismiss() }
            .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
            .keyboardShortcut(.defaultAction)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                displayMode
                restoreDefaults
                Spacer(minLength: 0)
                done
            }
            VStack(alignment: .leading, spacing: 8) {
                displayMode
                HStack(spacing: 12) {
                    restoreDefaults
                    Spacer(minLength: 0)
                    done
                }
            }
        }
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
            .gesture(
                dragGesture(kind: kind, payload: "new:" + kind)
                    .exclusively(before: TapGesture().onEnded { _ in model.toggle(kind) })
            )
    }

    private func stripCell(_ entry: ToolbarEntry, _ s: CGFloat) -> some View {
        cell(entry.kind, s)
            .background { dropFrame(for: .entry(entry.id)) }
            .gesture(dragGesture(kind: entry.kind, payload: "move:" + entry.id.uuidString))
    }
}
