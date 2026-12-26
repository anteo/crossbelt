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
        func show(_ menu: NSMenu) {
            guard window != nil else { return }
            let origin = NSPoint(x: bounds.minX, y: bounds.minY)
            menu.popUp(positioning: nil, at: origin, in: self)
        }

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

private struct SearchOptionsButton: NSViewRepresentable {
    let app: AppModel
    let pane: PaneModel
    let scale: CGFloat
    let showsAI: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSButton {
        let button = ButtonView()
        button.isBordered = false
        button.setButtonType(.momentaryPushIn)
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = L10n.text("Search filters and scope")
        button.setAccessibilityLabel(L10n.text("Search Options"))
        button.target = context.coordinator
        button.action = #selector(Coordinator.press(_:))
        button.image = icon
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.parent
        coordinator.parent = self
        button.isEnabled = isEnabled
        if previous.scale != scale { button.image = icon }
        if previous.pane !== pane || !isEnabled || !app.showSearchOptions { coordinator.close() }
    }

    static func dismantleNSView(_ nsView: NSButton, coordinator: Coordinator) {
        coordinator.close()
    }

    private var icon: NSImage? {
        NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14 * scale, weight: .regular))
    }

    private final class ButtonView: NSButton {
        override var mouseDownCanMoveWindow: Bool { false }
    }

    final class Coordinator: NSObject, NSPopoverDelegate {
        var parent: SearchOptionsButton
        private var popover: NSPopover?
        private var monitor: Any?
        private var deactivation: NSObjectProtocol?

        init(_ parent: SearchOptionsButton) { self.parent = parent }

        @objc func press(_ sender: NSButton) {
            if popover?.isShown == true { close(); return }
            guard sender.window != nil else { return }
            parent.pane.submitSearchText()

            let popover = NSPopover()
            let controller = NSHostingController(rootView: SearchOptionsPopover(
                app: parent.app, pane: parent.pane, scale: parent.scale, showsAI: parent.showsAI,
                close: { [weak self] in self?.close() }
            )
            .frame(width: 520 * parent.scale)
            .fixedSize(horizontal: false, vertical: true)
            .tint(Color.crossbelt))
            popover.behavior = .applicationDefined
            popover.delegate = self
            popover.contentViewController = controller
            popover.contentSize = controller.view.fittingSize
            self.popover = popover
            parent.app.showSearchOptions = true
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: sender.isFlipped ? .maxY : .minY)
            if popover.isShown { trackDismissal(from: sender) }
            else { close() }
        }

        private func trackDismissal(from button: NSButton) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self, weak button] event in
                guard let self, let button, let panel = self.popover?.contentViewController?.view.window else { return event }
                var window = event.window
                while let current = window, current !== panel { window = current.parent }
                let insidePopover = window === panel
                if event.type == .keyDown {
                    if insidePopover, event.window !== panel { return event }
                    if event.keyCode == 53, insidePopover || event.window === button.window || event.window == nil,
                       event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                        self.close()
                        _ = self.parent.app.focusActivePane()
                        return nil
                    }
                } else if !insidePopover {
                    let isButtonClick = event.window === button.window && button.bounds.contains(button.convert(event.locationInWindow, from: nil))
                    if !isButtonClick { self.close() }
                }
                return event
            }
            deactivation = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }

        func close() {
            guard let popover else { return }
            self.popover = nil
            stopTrackingDismissal()
            popover.delegate = nil
            popover.close()
            parent.app.showSearchOptions = false
        }

        func popoverDidClose(_ notification: Notification) {
            popover = nil
            stopTrackingDismissal()
            DispatchQueue.main.async { [weak self] in
                if let self, self.popover == nil { self.parent.app.showSearchOptions = false }
            }
        }

        private func stopTrackingDismissal() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if let deactivation { NotificationCenter.default.removeObserver(deactivation); self.deactivation = nil }
        }
    }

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
            .foregroundStyle(configuration.isPressed ? AnyShapeStyle(Color.crossbelt) : AnyShapeStyle(Color.primary.opacity(0.6)))
            .background(configuration.isPressed ? Color.crossbelt.opacity(0.18) : Color.clear)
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
    private static let aiIconGradient = LinearGradient(
        colors: [
            Color(red: 0.23, green: 0.51, blue: 0.96),
            Color(red: 0.55, green: 0.36, blue: 0.96),
            Color(red: 0.93, green: 0.28, blue: 0.60),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    let app: AppModel
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("aiProvider") private var aiProvider = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moreMenuAnchor = ToolbarMenuAnchor.AnchorView()
    @State private var viewMenuAnchor = ToolbarMenuAnchor.AnchorView()
    @State private var dropStackAnchor = ToolbarMenuAnchor.AnchorView()
    @State private var transfersAnchor = ToolbarMenuAnchor.AnchorView()
    @State private var searchRevealed = false
    @State private var speech = SpeechInput()
    @State private var dictationID: UUID?
    @FocusState private var searchFocused: Bool

    private var model: ToolbarModel { app.toolbarModel }
    private var s: CGFloat { UIScale.value(textSize) }
    private var spacing: CGFloat { 5 * s }
    private var inset: CGFloat { 8 * s }
    private var controlHeight: CGFloat { 32 * s }
    private var iconWidth: CGFloat { 34 * s }
    private var buttonWidth: CGFloat { (model.showLabels ? 60 : 34) * s }
    private var commandContext: CommandContext { CommandContext.focused(app) }

    static func height(scale: CGFloat, showLabels: Bool) -> CGFloat {
        (showLabels ? 54 : 48) * scale
    }

    private func width(_ kind: String, compactView: Bool = false) -> CGFloat {
        switch kind {
        case "backfwd": return (model.showLabels ? 76 : 66) * s
        case "title": return 116 * s
        case "view": return compactView ? max(buttonWidth, 48 * s) : (32 * CGFloat(CommandCatalog.viewModes.count) + 4) * s
        case "space": return 16 * s
        default: return buttonWidth
        }
    }

    private func split(
        _ entries: [ToolbarEntry], available: CGFloat, compactView: Bool = false
    ) -> (visible: ArraySlice<ToolbarEntry>, hidden: ArraySlice<ToolbarEntry>) {
        var remaining = available
        let end = entries.firstIndex { entry in
            remaining -= width(entry.kind, compactView: compactView) + spacing
            return remaining < 0
        } ?? entries.endIndex
        return (entries[..<end], entries[end...])
    }

    private func canOverflow(_ entry: ToolbarEntry) -> Bool {
        entry.kind != "space" && entry.kind != "title"
    }

    var body: some View {
        GeometryReader { geo in
            // Sidebar visibility changes before the detail column moves. Keep the
            // toolbar clear of the window controls using the column's current position.
            let detailLeading = geo.frame(in: .global).minX
            let leadingInset = inset + max(0, 72 - detailLeading)
            let toolbarWidth = geo.size.width - leadingInset - inset
            let showsTransfers = app.showsToolbarTransfers
            let transfersWidth = showsTransfers ? buttonWidth + spacing : 0
            let wideToolbar = toolbarWidth >= 740 * s
            let showsSearchField = wideToolbar
                || searchRevealed || searchFocused || app.showSearchOptions || !app.active.currentSearch.isEmpty
            let contentWidth = toolbarWidth - 2 * buttonWidth - 3 * spacing
            // Only navigation items that already come first sit next to the sidebar.
            let leadingEntries = model.entries.prefix { $0.kind == "backfwd" || $0.kind == "title" }
            let centeredEntries = Array(model.entries.dropFirst(leadingEntries.count))
            let navigation = leadingEntries.first { $0.kind == "backfwd" }
            let showsTitle = leadingEntries.contains { $0.kind == "title" }
            let overflowWidth = buttonWidth + transfersWidth
            let compactView = !wideToolbar
            let firstControlWidth = centeredEntries.first.map { width($0.kind, compactView: compactView) + spacing } ?? 0
            let reservedControlsWidth = overflowWidth + firstControlWidth
            let navigationWidth = width("backfwd") + spacing
            let showsNavigation = navigation != nil
                && contentWidth >= navigationWidth + overflowWidth + iconWidth
            let remainingWidth = contentWidth - (showsNavigation ? navigationWidth : 0)
            // Reserve room for overflow and for a shortened title while search is expanded.
            let titleReserve = showsTitle ? 60 * s + spacing : 0
            let minimumSearchWidth = min(124 * s, max(iconWidth, remainingWidth - overflowWidth))
            let searchWidth = showsSearchField
                ? min(220 * s, max(minimumSearchWidth, remainingWidth - reservedControlsWidth - titleReserve))
                : iconWidth
            let titleWidth = showsTitle
                ? min(width("title"), max(0, remainingWidth - searchWidth - reservedControlsWidth - spacing))
                : 0
            let controlsWidth = max(0, remainingWidth - searchWidth - (titleWidth > 0 ? titleWidth + spacing : 0))
            let available = controlsWidth + spacing - transfersWidth
            let first = split(centeredEntries, available: available, compactView: compactView)
            let hiddenNavigation = showsNavigation ? nil : navigation
            let parts = hiddenNavigation != nil || first.hidden.contains(where: canOverflow)
                ? split(centeredEntries, available: available - buttonWidth - spacing, compactView: compactView)
                : first
            let hiddenButtons = [hiddenNavigation].compactMap { $0 } + Array(parts.hidden.filter(canOverflow))

            HStack(alignment: .top, spacing: spacing) {
                sidebarButton
                dropStackButton
                ForEach(leadingEntries) { entry in
                    if entry.kind == "backfwd" {
                        if showsNavigation { navigationButtons }
                    } else if titleWidth > 0 {
                        folderTitle(width: titleWidth)
                    }
                }
                HStack(alignment: .top, spacing: spacing) {
                    if model.entries.isEmpty {
                        toolbarButton(L10n.text("Customize"), symbol: "gearshape", tip: L10n.text("Customize Toolbar…")) {
                            CommandCatalog["customizeToolbar"].perform(in: commandContext)
                        }
                    }
                    ForEach(parts.visible) { entry in
                        entryView(entry, compactView: compactView)
                    }
                    if !hiddenButtons.isEmpty {
                        toolbarButton(L10n.text("More"), symbol: "chevron.right.2") {
                            showOverflowMenu(hiddenButtons)
                        }
                        .background(ToolbarMenuAnchor(view: moreMenuAnchor).allowsHitTesting(false))
                    }
                    if showsTransfers {
                        transferButton
                    }
                }
                .frame(width: controlsWidth)
                searchControl(expanded: showsSearchField, width: searchWidth)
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
            catalogMenuButton("customizeToolbar")
            if model.entries.isEmpty { catalogMenuButton("restoreToolbar") }
            catalogMenuButton("toolbarLabels")
        }
    }

    private func catalogMenuButton(_ id: String) -> some View {
        let command = CommandCatalog[id]
        return Button(command.title(in: commandContext)) { command.perform(in: commandContext) }
            .disabled(!command.canRun(in: commandContext))
    }

    private var sidebarButton: some View {
        let command = CommandCatalog["sidebar"]
        return toolbarButton(L10n.text("Sidebar (toolbar)"), symbol: "sidebar.left", tip: command.title(in: commandContext),
                             isOn: command.state?(commandContext) == true) {
            command.perform(in: commandContext)
        }
    }

    private var navigationButtons: some View {
        itemLabel(L10n.text("Back/Forward"), width: width("backfwd")) {
            capsule {
                HStack(spacing: 0) {
                    navButton(CommandCatalog["back"], symbol: "chevron.left")
                    Rectangle().fill(Color.primary.opacity(0.13))
                        .frame(width: 1, height: 15 * s)
                    navButton(CommandCatalog["forward"], symbol: "chevron.right")
                }
                .buttonStyle(NavHalfStyle())
            }
        }
    }

    private func folderTitle(width: CGFloat) -> some View {
        Text(app.active.title)
            .font(.system(size: 14 * s, weight: .semibold))
            .lineLimit(1)
            .frame(width: width, height: controlHeight, alignment: .leading)
    }

    private func searchControl(expanded: Bool, width: CGFloat) -> some View {
        let pane = app.active
        let hasOptions = !pane.searchFeatures.isEmpty
        let showsAI = aiProvider != 0 && pane.supportsLocalSearchOptions
        return itemLabel(L10n.text("Search"), width: width) {
            capsule {
                HStack(spacing: expanded ? 4 * s : 0) {
                    if hasOptions {
                        SearchOptionsButton(app: app, pane: pane, scale: s, showsAI: showsAI)
                            .frame(width: expanded ? 30 * s : width, height: controlHeight)
                            .overlay(alignment: .trailing) {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 7 * s, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, 1 * s)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                    } else if expanded {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            .help(L10n.text("Search by file name"))
                    } else {
                        Button { searchRevealed = true } label: {
                            Image(systemName: "magnifyingglass")
                                .frame(width: width, height: controlHeight)
                        }
                        .buttonStyle(ToolButtonStyle())
                        .accessibilityLabel(L10n.text("Search"))
                        .help(L10n.text("Show the search field"))
                    }
                    searchField(in: pane, aiEnabled: showsAI)
                        .frame(width: expanded ? nil : 0)
                        .clipped()
                        .opacity(expanded ? 1 : 0)
                        .disabled(!expanded)
                        .allowsHitTesting(expanded)
                        .accessibilityHidden(!expanded)
                }
                .font(.system(size: 12.5 * s))
                .padding(.horizontal, expanded ? 8 * s : 0)
                .frame(width: width, height: controlHeight)
            }
            .overlay {
                Capsule()
                    .strokeBorder(searchFocused ? Color.crossbelt.opacity(0.6) : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: searchRevealed) { _, revealed in
            guard revealed else { return }
            DispatchQueue.main.async {
                if searchRevealed { searchFocused = true }
            }
        }
        .onChange(of: searchFocused) { _, focused in
            if !focused {
                searchRevealed = false
                stopDictation()
            }
        }
        .onChange(of: app.filterFocusRequest) { _, _ in
            if expanded { searchFocused = true }
            else { searchRevealed = true }
        }
        .onChange(of: pane.id) { _, _ in
            app.showSearchOptions = false
            stopDictation()
        }
        .onChange(of: pane.isFolderLocation) { _, isFolder in
            if !isFolder {
                searchFocused = false
                app.showSearchOptions = false
            }
        }
        .disabled(!PaneCommandRequirement.directory(.list).allows(app))
        .onDisappear { stopDictation() }
    }

    private func searchField(in pane: PaneModel, aiEnabled: Bool) -> some View {
        let query = Binding(get: { pane.searchText }, set: { text in
            if app.active === pane { pane.editSearchText(text) }
        })
        let placeholder = pane.currentSearch.searchContents == true
            ? L10n.text("Search file contents")
            : (aiEnabled ? L10n.text("Search or ask AI") : L10n.text("Search"))

        return HStack(spacing: 4 * s) {
            TextField(placeholder, text: query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit {
                    pane.confirmSearchText()
                    focusActivePane()
                }
                .background {
                    FilePaneFocusHandler(
                        app: app, isFocused: { searchFocused },
                        onTab: { pane.confirmSearchText() },
                        onEscape: {
                            clearSearch(in: pane)
                            focusActivePane()
                        },
                        onDown: {
                            pane.confirmSearchText()
                            pane.selectFirstSearchResult()
                            focusActivePane()
                        }
                    )
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                .id(pane.id)
            if !pane.currentSearch.isEmpty || !pane.searchText.isEmpty {
                Button { clearSearch(in: pane) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.text("Clear Search"))
                    .help(L10n.text("Clear search (Esc)"))
            }
            if aiEnabled {
                Button { toggleDictation(in: pane) } label: {
                    Image(systemName: speech.listening ? "mic.fill" : "mic")
                }
                .buttonStyle(.plain)
                .foregroundStyle(speech.listening ? Color.crossbelt : Color.secondary)
                .accessibilityLabel(speech.listening ? L10n.text("Stop Dictation") : L10n.text("Dictate Search"))
                .help(speech.listening ? L10n.text("Stop dictation") : L10n.text("Dictate search"))
                if !pane.searchText.isEmpty {
                    Button {
                        stopDictation()
                        pane.askAI(pane.searchText)
                    } label: {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Self.aiIconGradient)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Search with AI"))
                    .help(L10n.text("Search with AI"))
                }
            }
        }
    }

    private func focusActivePane() {
        stopDictation()
        searchFocused = false
        _ = app.focusActivePane()
    }

    private func clearSearch(in pane: PaneModel) {
        stopDictation()
        pane.clearSearch()
    }

    private func stopDictation() {
        dictationID = nil
        speech.stop()
    }

    private func toggleDictation(in pane: PaneModel) {
        if speech.listening { stopDictation(); return }
        searchFocused = true
        let session = UUID()
        dictationID = session
        speech.start(onText: { text in
            if dictationID == session, app.active === pane { pane.editSearchText(text) }
        }, onFailure: { message in
            if dictationID == session, app.active === pane { pane.aiMessage = message }
        })
    }

    private func commandItem(_ command: AppCommand, anchor: ToolbarMenuAnchor.AnchorView) -> NSMenuItem {
        let item = anchor.item(command.title(in: commandContext), enabled: command.canRun(in: commandContext)) {
            command.perform(in: commandContext)
        }
        item.state = command.state?(commandContext) == true ? .on : .off
        return item
    }

    private func showOverflowMenu(_ entries: [ToolbarEntry]) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry.kind {
            case "backfwd":
                for id in ["back", "forward"] { menu.addItem(commandItem(CommandCatalog[id], anchor: moreMenuAnchor)) }
            case "view":
                let viewItem = NSMenuItem(title: L10n.text("View"), action: nil, keyEquivalent: "")
                viewItem.submenu = viewModesMenu(anchor: moreMenuAnchor)
                menu.addItem(viewItem)
            default:
                if let command = ToolCatalog.command(entry.kind) {
                    menu.addItem(commandItem(command, anchor: moreMenuAnchor))
                }
            }
        }
        moreMenuAnchor.show(menu)
    }

    private func viewModesMenu(anchor: ToolbarMenuAnchor.AnchorView) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for mode in CommandCatalog.viewModes { menu.addItem(commandItem(mode, anchor: anchor)) }
        return menu
    }

    @ViewBuilder
    private func viewSelector(compact: Bool) -> some View {
        let selectorWidth = width("view", compactView: compact)
        if compact {
            let mode = CommandCatalog.viewModes.first { $0.state?(commandContext) == true } ?? CommandCatalog["asList"]
            Button { viewMenuAnchor.show(viewModesMenu(anchor: viewMenuAnchor)) } label: {
                itemLabel(L10n.text("View"), width: selectorWidth) {
                    capsule {
                        HStack(spacing: 5 * s) {
                            Image(systemName: mode.toolbar?.symbol ?? "list.bullet").font(.system(size: 14 * s))
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8 * s, weight: .semibold))
                        }
                        .foregroundStyle(Color.primary.opacity(0.8))
                        .frame(width: 48 * s, height: controlHeight)
                    }
                }
            }
            .buttonStyle(ToolButtonStyle())
            .accessibilityLabel(Text(mode.title))
            .help(L10n.text("Change view"))
            .background(ToolbarMenuAnchor(view: viewMenuAnchor).allowsHitTesting(false))
        } else {
            itemLabel(L10n.text("View"), width: selectorWidth) {
                capsule {
                    HStack(spacing: 1) {
                        ForEach(CommandCatalog.viewModes) { item in
                            let selected = item.state?(commandContext) == true
                            Button { item.perform(in: commandContext) } label: {
                                Image(systemName: item.toolbar?.symbol ?? "list.bullet")
                                    .font(.system(size: 14 * s))
                                    .foregroundStyle(selected ? Color.crossbelt : Color.primary.opacity(0.8))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(selected ? Color.primary.opacity(0.10) : .clear, in: Capsule())
                                    .accessibilityLabel(Text(item.title))
                            }
                            .buttonStyle(ToolButtonStyle())
                            .disabled(!item.canRun(in: commandContext))
                            .help(item.title)
                        }
                    }
                    .padding(3 * s)
                }
            }
        }
    }

    @ViewBuilder
    private func entryView(_ entry: ToolbarEntry, compactView: Bool) -> some View {
        switch entry.kind {
        case "backfwd":
            navigationButtons
        case "title":
            folderTitle(width: width(entry.kind))
        case "view":
            viewSelector(compact: compactView)
        case "space":
            Color.clear.frame(width: width(entry.kind), height: controlHeight)
        default:
            if let command = ToolCatalog.command(entry.kind), let tool = command.toolbar {
                let title = tool.title ?? command.title
                let tip = [tool.tip ?? command.title(in: commandContext), command.keys]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                toolbarButton(title, symbol: tool.symbol, tip: tip,
                              isOn: command.state?(commandContext) == true,
                              showsBadge: command.id == "settings" && app.updater.isAvailable) {
                    command.perform(in: commandContext)
                }
                .disabled(!command.canRun(in: commandContext))
            }
        }
    }

    private func navButton(_ command: AppCommand, symbol: String) -> some View {
        let title = command.title
        return Button { command.perform(in: commandContext) } label: {
            Image(systemName: symbol)
                .font(.system(size: 14 * s, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .accessibilityLabel(Text(title))
        }
        .disabled(!command.canRun(in: commandContext))
        .help([title, command.keys].filter { !$0.isEmpty }.joined(separator: " · "))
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
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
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
                        .foregroundStyle(isOn ? Color.crossbelt : Color.primary.opacity(0.8))
                        .frame(width: iconWidth, height: controlHeight)
                        .overlay(alignment: .topTrailing) {
                            if showsBadge {
                                Circle().fill(Color.crossbelt)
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

    private var dropStackButton: some View {
        let command = CommandCatalog["toggleDropStack"]
        let count = app.dropStack.count
        return toolbarButton(command.title, symbol: "square.3.layers.3d", isOn: app.dropStackOpen) {
            command.perform(in: commandContext)
        }
        .overlay(alignment: .topTrailing) {
            ZStack(alignment: .topTrailing) {
                if count > 0 {
                    Text(count.formatted())
                        .font(.system(size: 9 * s, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4 * s)
                        .frame(minWidth: 14 * s, minHeight: 14 * s)
                        .background(Color.crossbelt, in: Capsule())
                        .id(count)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.4))
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.55), value: count)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityValue(L10n.count("%lld files", count))
        .background(ToolbarMenuAnchor(view: dropStackAnchor).allowsHitTesting(false))
        .onAppear { app.dropStackToolbarAnchor = dropStackAnchor }
        .dropDestination(for: URL.self) { urls, _ in app.addToDropStack(urls) }
    }

    private var transferButton: some View {
        let hasFailed = app.transfers.hasFailed
        let progress = app.transfers.overallProgress
        let title = hasFailed ? L10n.text("Transfer Errors") : L10n.text("Transfers")
        let label = hasFailed ? L10n.text("Failed") : progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? title

        return Button { CommandCatalog["transfers"].perform(in: commandContext) } label: {
            itemLabel(label, width: buttonWidth) {
                capsule {
                    ZStack {
                        if let progress = hasFailed ? 1 : progress {
                            Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1.2 * s)
                            Circle()
                                .trim(from: 0, to: max(0.04, min(1, progress)))
                                .stroke(hasFailed ? Color.orange : Color.crossbelt, style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .animation(.linear(duration: 0.25), value: progress)
                            Image(systemName: hasFailed ? "exclamationmark" : "arrow.left.arrow.right")
                                .font(.system(size: 8.5 * s, weight: hasFailed ? .semibold : .regular))
                                .foregroundStyle(hasFailed ? Color.orange : Color.primary.opacity(0.6))
                        } else {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .frame(width: 20 * s, height: 20 * s)
                    .frame(width: iconWidth, height: controlHeight)
                }
            }
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(title)
        .help(title)
        .background(ToolbarMenuAnchor(view: transfersAnchor).allowsHitTesting(false))
        .onAppear { app.transfersToolbarAnchor = transfersAnchor }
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
            Text(L10n.text("Customize Toolbar")).font(.system(size: 22 * s))
            palette
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("Toolbar")).foregroundStyle(.secondary)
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
                Text(L10n.text("Click an item to add or remove it. Drag items into the toolbar to add or reorder them, or back to this list to remove them."))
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
                    model.drop(payload, onto: target?.id)
                } else if dropFrames[.palette]?.contains(location) == true {
                    model.removeDropped(payload)
                }
            }
    }

    private var footer: some View {
        let displayMode = HStack(spacing: 12) {
            Text(L10n.text("Show"))
            SegmentedChoice(
                options: [L10n.text("Icon and Text"), L10n.text("Icon Only")],
                selection: Binding(
                    get: { model.showLabels ? 0 : 1 },
                    set: { model.showLabels = ($0 == 0); model.save() }
                ),
                scale: s
            )
        }
        let restoreDefaults = Button(L10n.text("Restore Defaults")) {
            CommandCatalog["restoreToolbar"].perform(in: CommandContext(app: app))
        }
            .buttonStyle(PathsButtonStyle(scale: s))
        let done = Button(L10n.text("Done")) { dismiss() }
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
            case "space":
                RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(line))
                    .frame(width: 30 * s, height: 30 * s)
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
        let present = model.contains(kind) && kind != "space"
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
