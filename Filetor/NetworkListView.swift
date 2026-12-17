import AppKit
import SwiftUI

/// The servers shown when a pane opens Network from the sidebar.
struct NetworkListView: View {
    let pane: PaneModel
    let location: NetworkPane
    let app: AppModel
    let scale: CGFloat
    let iconSize: CGFloat
    let striped: Bool
    let isActive: Bool
    let nameLeadingInset: CGFloat
    let onNewTab: () -> Void

    @AppStorage("networkSearch") private var networkSearch = true
    @State private var focusRequest = 0

    private var browser: NetworkBrowser { location.browser }
    private var servers: [NetworkServer] { browser.servers }
    private var selectedID: NetworkServer.ID? { location.viewState.selectedID }
    private var selectedServer: NetworkServer? { servers.first { $0.id == selectedID } }
    private var canConnect: Bool { browser.connecting == nil }
    private var searching: Bool { networkSearch && !browser.searched }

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
        HStack(spacing: 8 * scale) {
            Image(systemName: "globe")
                .font(.system(size: 26 * scale))
                .foregroundStyle(.secondary)
                .frame(width: 32 * scale)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2 * scale) {
                Text("Network")
                    .font(.system(size: 14 * scale, weight: .medium))
                status
            }
            Spacer(minLength: 0)
            Button(action: openAddress) {
                Image(systemName: "link")
                    .frame(width: 26 * scale, height: 30 * scale)
            }
            .help("Enter Server Address…")
            .accessibilityLabel("Enter Server Address…")
            .disabled(!canConnect)
            Button(action: onNewTab) {
                Image(systemName: "plus")
                    .frame(width: 26 * scale, height: 30 * scale)
            }
            .help("New Tab")
            .accessibilityLabel("New Tab")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 14 * scale))
        .padding(.horizontal, 14)
    }

    private var status: some View {
        HStack(spacing: 6 * scale) {
            if let connecting = browser.connecting {
                ProgressView().controlSize(.small)
                Text("Connecting to \(connecting)…")
                    .help("Connecting to \(connecting)…")
            } else if searching && servers.isEmpty {
                ProgressView().controlSize(.small)
                Text("Searching the network…")
            } else {
                if searching {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Searching the network…")
                }
                Text(servers.count == 1 ? "1 server" : "\(servers.count) servers")
            }
        }
        .lineLimit(1)
        .font(.system(size: 13 * scale))
        .foregroundStyle(.secondary)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if !networkSearch {
                Text("Network search is off.")
            } else {
                Text("No servers found.")
            }
            Button("Connect to Server…", action: openAddress)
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
            servers: ordered, nameLeadingInset: nameLeadingInset, scale: scale, striped: striped, canConnect: canConnect,
            selectedID: $viewState.selectedID, sort: $viewState.sort, focusRequest: pane.fileAreaFocusRequest,
            canTakeFocus: canTakeFocus, activatePane: activatePane,
            handleTab: { app.handlePaneTab($0, from: pane) }, connect: connect
        )
    }

    private func columns(_ ordered: [NetworkServer]) -> some View {
        PaneColumns(count: selectedServer == nil ? 1 : 2, scale: scale, onEmptyClick: { select(nil) }) { index in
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
                    Button("Connect") { connect(selectedServer) }
                        .disabled(!canConnect)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    Color(nsColor: .textBackgroundColor).onTapGesture { select(nil) }
                }
            }
        }
        .background {
            PaneKeyboardResponder(app: app, pane: pane, request: focusRequest) { event in
                handleItemKey(event, servers: ordered, gridColumns: nil)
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
                            .foregroundStyle(isSelected && app.active === pane ? Color.white : Color.filetor)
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
        PaneIconGrid(app: app, pane: pane, iconSize: iconSize, scale: scale,
                     scrollTarget: selectedID, focusRequest: focusRequest) {
            select(nil)
        } handleKey: { event, columns in
            handleItemKey(event, servers: ordered, gridColumns: columns)
        } content: {
            ForEach(ordered) { server in
                serverIcon(server).id(server.id)
            }
        }
    }

    private func serverIcon(_ server: NetworkServer) -> some View {
        let isSelected = selectedID == server.id
        return serverActions(for: server) {
            VStack(spacing: 4) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: iconSize * scale * 0.72))
                    .foregroundStyle(Color.filetor)
                    .frame(width: iconSize * scale, height: iconSize * scale)
                    .accessibilityHidden(true)
                Text(server.name)
                    .font(.system(size: 12 * scale))
                    .lineLimit(1)
                Text(server.protocolName)
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.secondary)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(isSelected ? Color.filetor.opacity(0.20) : .clear, in: RoundedRectangle(cornerRadius: 8))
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
                    let item = PaneMenuAction.item("Connect") { connect(server) }
                    item.isEnabled = canConnect
                    menu.addItem(item)
                    return menu
                })
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selectedID == server.id ? .isSelected : [])
            .accessibilityAction { select(server.id) }
            .accessibilityAction(named: Text("Connect")) { connect(server) }
    }

    private func select(_ id: NetworkServer.ID?) {
        activatePane()
        location.viewState.selectedID = id
        focusRequest += 1
    }

    private func handleItemKey(_ event: NSEvent, servers: [NetworkServer], gridColumns: Int?) -> Bool {
        guard !event.modifierFlags.contains(.shift), let key = PaneNavigationKey(event) else { return false }
        if key == .enter {
            if let selectedServer { connect(selectedServer) }
            return true
        }
        if gridColumns == nil && key == .left {
            guard selectedID != nil else { return false }
            location.viewState.selectedID = nil
            return true
        }
        guard gridColumns != nil || key != .right, let offset = key.gridOffset(columns: gridColumns ?? 1) else { return false }
        guard !servers.isEmpty else { return true }
        let index = servers.firstIndex { $0.id == selectedID }
        let next = index.map { min(max($0 + offset, 0), servers.count - 1) }
            ?? (offset > 0 ? 0 : servers.count - 1)
        location.viewState.selectedID = servers[next].id
        return true
    }

    private func canTakeFocus() -> Bool {
        app.canFocusContent(of: pane)
    }

    private func activatePane() {
        app.activate(pane)
    }

    private func openAddress() {
        activatePane()
        app.openConnect()
    }

    private func connect(_ server: NetworkServer) {
        guard canConnect else { return }
        activatePane()
        location.viewState.selectedID = server.id
        location.connect(server, in: pane)
    }
}
