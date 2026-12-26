import AppKit
import SwiftUI

/// The servers shown when a pane opens Network from the sidebar.
struct NetworkListView: View {
    let pane: PaneModel
    let location: NetworkPane
    let app: AppModel
    let scale: CGFloat
    @Binding var iconSize: Double
    let striped: Bool
    let isActive: Bool
    let nameLeadingInset: CGFloat

    private var browser: NetworkBrowser { location.browser }
    private var servers: [NetworkServer] { browser.servers }
    private var selectedID: NetworkServer.ID? { location.viewState.selectedID }
    private var selectedServer: NetworkServer? { servers.first { $0.id == selectedID } }
    private var canConnect: Bool { browser.connecting == nil }
    private var searching: Bool { !browser.searched }
    private var connectTitle: String { CommandCatalog["connectToServer"].title }

    var body: some View {
        let ordered = location.viewState.sort.order(servers)
        PaneLayout(scale: scale, isActive: isActive, dual: app.dual) {
            header
        } content: {
            presentation(ordered)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay {
                    if ordered.isEmpty && !searching { emptyState }
                }
        }
        .onChange(of: servers.map(\.id), initial: true) { _, ids in
            if let selectedID, !ids.contains(selectedID) { location.viewState.selectedID = nil }
        }
    }

    @ViewBuilder
    private func presentation(_ ordered: [NetworkServer]) -> some View {
        switch pane.viewMode {
        case 1: iconGrid(ordered)
        case 2: columns(ordered)
        default: table(ordered)
        }
    }

    private var header: some View {
        PaneHeaderBar(scale: scale, gridIconSize: pane.viewMode == 1 ? $iconSize : nil) {
            Image(systemName: "globe")
                .accessibilityHidden(true)
        } title: {
            Text(L10n.text("Network"))
                .fontWeight(.medium)
                .padding(.leading, 8 * scale)
        } status: {
            status
        } actions: {
            Button(action: openAddress) {
                Image(systemName: "link")
                    .font(.system(size: 14 * scale))
                    .foregroundStyle(Color.crossbelt)
                    .frame(width: 36 * scale, height: 30 * scale)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help(connectTitle)
            .accessibilityLabel(connectTitle)
            .disabled(!canConnect)
        }
    }

    private var status: some View {
        HStack(spacing: 6 * scale) {
            if let connecting = browser.connecting {
                ProgressView().controlSize(.small)
                Text(L10n.format("Connecting to %@…", "\(connecting)"))
                    .help(L10n.format("Connecting to %@…", "\(connecting)"))
            } else if searching && servers.isEmpty {
                ProgressView().controlSize(.small)
                Text(L10n.text("Searching the network…"))
            } else {
                if searching {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(L10n.text("Searching the network…"))
                }
                Text(L10n.count("%lld servers", servers.count))
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text(L10n.text("No servers found."))
            Button(connectTitle, action: openAddress)
                .disabled(!canConnect)
        }
        .multilineTextAlignment(.center)
        .font(.system(size: 13 * scale))
        .foregroundStyle(.secondary)
        .padding(16)
    }

    private func table(_ ordered: [NetworkServer]) -> some View {
        @Bindable var viewState = location.viewState
        return NetworkServerTable(
            app: app, pane: pane,
            servers: ordered, nameLeadingInset: nameLeadingInset, scale: scale, striped: striped, canConnect: canConnect,
            selectionColor: AccentStore.shared.customColor,
            selectedID: $viewState.selectedID, sort: $viewState.sort, connect: connect
        )
    }

    private func columns(_ ordered: [NetworkServer]) -> some View {
        PaneColumns(app: app, pane: pane, count: selectedServer == nil ? 1 : 2, scale: scale,
                    onEmptyClick: { select(nil) }) { event, pageRows in
            handleItemKey(event, servers: ordered, gridColumns: nil, pageRows: pageRows)
        } content: { index in
            if index == 0 {
                serverColumn(ordered)
            } else if let selectedServer {
                VStack(alignment: .leading, spacing: 8 * scale) {
                    Label(selectedServer.name, systemImage: "desktopcomputer")
                        .font(.system(size: 14 * scale, weight: .medium))
                        .lineLimit(1)
                        .help(selectedServer.name)
                    Text(selectedServer.protocolName)
                        .font(.system(size: 13 * scale))
                        .foregroundStyle(.secondary)
                    Button(CommandCatalog["connectToServer"].title(in: CommandContext(app: app, server: selectedServer))) { connect(selectedServer) }
                        .disabled(!canConnect)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    Color(nsColor: .textBackgroundColor).onTapGesture { select(nil) }
                }
            }
        }
    }

    private func serverColumn(_ ordered: [NetworkServer]) -> some View {
        PaneColumnList(scrollTarget: selectedID, onEmptyClick: { select(nil) }) {
            ForEach(ordered) { server in
                let isSelected = server.id == selectedID
                serverActions(for: server) {
                    PaneColumnRow(name: server.name, scale: scale, selected: isSelected, showsDisclosure: true,
                                  selectionIsActive: app.active === pane) {
                        Image(systemName: "desktopcomputer")
                            .foregroundStyle(isSelected && app.active === pane ? Color.white : Color.crossbelt)
                            .frame(width: 17 * scale, height: 17 * scale)
                            .accessibilityHidden(true)
                    }
                }
                .id(server.id)
                .accessibilityValue(server.protocolName)
            }
        }
    }

    private func iconGrid(_ ordered: [NetworkServer]) -> some View {
        PaneIconGrid(app: app, pane: pane, iconSize: CGFloat(iconSize), scale: scale,
                     scrollTarget: selectedID) {
            select(nil)
        } handleKey: { event, columns, pageRows in
            handleItemKey(event, servers: ordered, gridColumns: columns, pageRows: pageRows)
        } content: {
            ForEach(ordered) { server in
                serverIcon(server).id(server.id)
            }
        }
    }

    private func serverIcon(_ server: NetworkServer) -> some View {
        let side = CGFloat(iconSize) * scale
        return serverActions(for: server) {
            PaneIconTile(name: server.name, subtitle: server.protocolName, scale: scale,
                         selected: selectedID == server.id, selectionIsActive: app.active === pane) { _ in
                Image(systemName: "desktopcomputer")
                    .font(.system(size: side * 0.72))
                    .foregroundStyle(Color.crossbelt)
                    .frame(width: side, height: side)
                    .accessibilityHidden(true)
            }
        }
    }

    private func serverActions<Content: View>(for server: NetworkServer, @ViewBuilder content: () -> Content) -> some View {
        content()
            .contentShape(Rectangle())
            .overlay {
                PaneItemInteraction(select: { _ in select(server.id) }, open: { connect(server) }, makeMenu: {
                    select(server.id)
                    let menu = NSMenu()
                    menu.autoenablesItems = false
                    let command = CommandCatalog["connectToServer"]
                    let context = CommandContext(app: app, sourcePane: pane, server: server)
                    let item = PaneMenuAction.item(command.title(in: context)) { command.perform(in: context) }
                    item.isEnabled = command.canRun(in: context)
                    menu.addItem(item)
                    return menu
                })
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selectedID == server.id ? .isSelected : [])
            .accessibilityAction { select(server.id) }
            .accessibilityAction(named: Text(L10n.text("Connect"))) { connect(server) }
    }

    private func select(_ id: NetworkServer.ID?) {
        location.viewState.selectedID = id
        app.focusContent(of: pane)
    }

    private func handleItemKey(_ event: NSEvent, servers: [NetworkServer], gridColumns: Int?, pageRows: Int) -> Bool {
        guard !event.modifierFlags.contains(.shift), let key = PaneNavigationKey(event) else { return false }
        if CommandCatalog["connectToServer"].activeShortcuts.contains(where: { $0.scope == .network && $0.matches(event) }) {
            if let selectedServer { connect(selectedServer) }
            return true
        }
        if gridColumns == nil && key == .left {
            guard selectedID != nil else { return false }
            location.viewState.selectedID = nil
            return true
        }
        guard gridColumns != nil || key != .right,
              let movement = key.selectionMovement(columns: gridColumns ?? 1, pageRows: pageRows) else { return false }
        let index = servers.firstIndex { $0.id == selectedID }
        if let next = movement.destination(from: index, count: servers.count) {
            location.viewState.selectedID = servers[next].id
        }
        return true
    }

    private func openAddress() {
        CommandCatalog["connectToServer"].perform(in: CommandContext(app: app, sourcePane: pane))
    }

    private func connect(_ server: NetworkServer) {
        guard canConnect, pane.location === location else { return }
        CommandCatalog["connectToServer"].perform(in: CommandContext(app: app, sourcePane: pane, server: server))
    }
}
