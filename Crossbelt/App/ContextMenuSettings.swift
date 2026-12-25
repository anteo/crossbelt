import SwiftUI

struct ContextMenuSettings: View {
    private static let dragSpace = "contextMenuSettings"

    private enum DropTarget: Hashable {
        case viewport
        case row(String, group: String?)
        case emptyGroup(String)
    }

    private struct DropFrames: PreferenceKey {
        static let defaultValue: [DropTarget: CGRect] = [:]

        static func reduce(value: inout [DropTarget: CGRect], nextValue: () -> [DropTarget: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
        }
    }

    private struct DragPreview {
        let title: String
        let location: CGPoint
        let target: DropTarget?
    }

    let store: ExternalToolStore
    let scale: CGFloat
    @AppStorage(FileContextMenuLayout.orderKey) private var savedOrder = ""
    @AppStorage(FileContextMenu.hiddenCommandsKey) private var hiddenCommands = ""
    @GestureState private var dragPreview: DragPreview?
    @State private var dropFrames: [DropTarget: CGRect] = [:]
    @State private var expandedGroups: Set<String> = []
    @State private var showGroupEditor = false
    @State private var editingGroup: String?
    @State private var groupName = ""

    private var tools: [ExternalTool] { store.items.filter(\.isConfigured) }
    private var layout: FileContextMenuLayout { FileContextMenuLayout.load(savedOrder, tools: tools) }

    var body: some View {
        let layout = self.layout
        let toolsByID = Dictionary(tools.map { ($0.commandID, $0) }, uniquingKeysWith: { first, _ in first })
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 10 * scale) {
                HStack {
                    Button(L10n.text("Add Separator")) {
                        addSeparator(in: nil)
                        scroll.scrollTo("contextMenuRows", anchor: .top)
                    }
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    Button(L10n.text("Add Submenu…")) { editGroup(nil, title: "") }
                        .buttonStyle(PathsButtonStyle(scale: scale))
                    Spacer()
                    Button(L10n.text("Reset Order")) {
                        savedOrder = ""
                        expandedGroups.removeAll()
                    }
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    .disabled(savedOrder.isEmpty)
                }
                SettingsPageScrollView {
                    VStack(spacing: 0) {
                        ForEach(layout.root, id: \.self) { id in
                            menuRow(id, in: nil, layout: layout, tool: toolsByID[id])
                            if let group = layout.groups[id], expandedGroups.contains(id) {
                                groupRows(id, items: group.items, layout: layout, toolsByID: toolsByID)
                            }
                            if id != layout.root.last { Divider().padding(.horizontal, 14) }
                        }
                    }
                    .id("contextMenuRows")
                    .overlay {
                        RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1))
                            .allowsHitTesting(false)
                    }
                }
                .background { dropFrame(for: .viewport) }
            }
            .overlay {
                if let dragPreview {
                    Text(dragPreview.title)
                        .lineLimit(1)
                        .padding(.horizontal, 12 * scale)
                        .padding(.vertical, 6 * scale)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .shadow(radius: 3)
                        .position(x: dragPreview.location.x, y: dragPreview.location.y + 22 * scale)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .coordinateSpace(name: Self.dragSpace)
            .onPreferenceChange(DropFrames.self) { [frames = $dropFrames] in frames.wrappedValue = $0 }
            .sheet(isPresented: $showGroupEditor) {
                let title = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
                CrossbeltDialog(title: L10n.text(editingGroup == nil ? "New Submenu" : "Rename Submenu"),
                              confirmTitle: L10n.text(editingGroup == nil ? "Create" : "Rename"),
                              canConfirm: !title.isEmpty, confirm: {
                    if saveGroup(title) { scroll.scrollTo("contextMenuRows", anchor: .top) }
                }) {
                    CrossbeltDialogTextField(title: L10n.text("Name"), text: $groupName)
                }
                .environment(\.closePanel, PanelCloser(action: { showGroupEditor = false }))
            }
        }
    }

    private func groupRows(_ group: String, items: [String], layout: FileContextMenuLayout,
                           toolsByID: [String: ExternalTool]) -> some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                dropArea(.emptyGroup(group)) {
                    Text(L10n.text("Drop items here"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9 * scale)
                }
            } else {
                ForEach(items, id: \.self) { id in
                    menuRow(id, in: group, layout: layout, tool: toolsByID[id])
                    if id != items.last { Divider().padding(.horizontal, 14) }
                }
            }
        }
        .padding(.leading, 24 * scale)
        .padding(.trailing, 8)
        .padding(.bottom, 4)
    }

    private func menuRow(_ id: String, in group: String?, layout: FileContextMenuLayout, tool: ExternalTool?) -> some View {
        let separator = FileContextMenuLayout.isSeparator(id)
        let title = separator ? L10n.text("Separator")
            : (layout.groups[id]?.title ?? tool?.name ?? FileContextMenu.title(for: id))
        let siblings = layout[group: group]
        let index = siblings.firstIndex(of: id)
        return dropArea(.row(id, group: group)) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    if let tool {
                        Image(systemName: tool.kind.symbol)
                            .foregroundStyle(.secondary)
                            .help(tool.kind.title)
                            .accessibilityLabel(tool.kind.title)
                    }
                    Text(title)
                        .foregroundStyle(separator ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    if layout.groups[id] == nil { Spacer(minLength: 0) }
                }
                .contentShape(Rectangle())
                .gesture(dragGesture(for: id, title: title))
                .help(L10n.text("Drag to reorder"))
                .accessibilityElement(children: .combine)
                .accessibilityActions {
                    if let index, index > 0 {
                        Button(L10n.text("Move Up")) { _ = move(id, in: group, onto: siblings[index - 1]) }
                    }
                    if let index, index + 1 < siblings.count {
                        Button(L10n.text("Move Down")) { _ = move(id, in: group, onto: siblings[index + 1]) }
                    }
                }

                if layout.groups[id] != nil {
                    Button {
                        if expandedGroups.contains(id) { expandedGroups.remove(id) }
                        else { expandedGroups.insert(id) }
                    } label: {
                        Image(systemName: expandedGroups.contains(id) ? "chevron.down" : "chevron.right")
                            .frame(width: 14 * scale)
                    }
                    .buttonStyle(.plain)
                    .help(title)
                    .accessibilityLabel(L10n.format(expandedGroups.contains(id) ? "Collapse %@" : "Expand %@", title))

                    Spacer(minLength: 0)
                }
                if let tool {
                    visibilityToggle(title, binding: toolVisibility(tool.id))
                } else if layout.groups[id]?.title != nil {
                    visibilityToggle(title, binding: groupVisibility(id))
                } else if FileContextMenuLayout.configurableCommands.contains(id) {
                    visibilityToggle(title, binding: commandVisibility(id))
                }
                rowActions(id, in: group, layout: layout)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9 * scale)
        }
    }

    @ViewBuilder
    private func rowActions(_ id: String, in group: String?, layout: FileContextMenuLayout) -> some View {
        let submenu = layout.groups[id]
        let separator = FileContextMenuLayout.isSeparator(id)
        let destinations = layout.canMoveIntoGroup(id) ? layout.root.filter { layout.groups[$0] != nil && $0 != group } : []
        if submenu != nil || separator || !destinations.isEmpty || group != nil {
            Menu {
                if let submenu {
                    Button(L10n.text("Add Separator")) { addSeparator(in: id) }
                    if let name = submenu.title {
                        Button(L10n.text("Rename Submenu…")) { editGroup(id, title: name) }
                        Button(L10n.text("Remove Submenu")) {
                            var updated = self.layout
                            updated.removeGroup(id)
                            save(updated)
                            expandedGroups.remove(id)
                        }
                    }
                } else {
                    if !destinations.isEmpty {
                        Menu(L10n.text("Move to Submenu")) {
                            ForEach(destinations, id: \.self) { destination in
                                Button(layout.groups[destination]?.title ?? FileContextMenu.title(for: destination)) {
                                    _ = move(id, in: destination, onto: nil)
                                }
                            }
                        }
                    }
                    if let group {
                        Button(L10n.text("Move to Top Level")) { _ = move(id, in: nil, onto: group) }
                    }
                    if separator {
                        Button(L10n.text("Remove Separator"), role: .destructive) {
                            var updated = self.layout
                            updated[group: group].removeAll { $0 == id }
                            save(updated)
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L10n.text("Actions"))
        }
    }

    private func visibilityToggle(_ title: String, binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding)
            .labelsHidden()
            .toggleStyle(.switch)
            .help(L10n.text("Show in Context Menu"))
    }

    private func dropArea<Content: View>(_ target: DropTarget, @ViewBuilder content: () -> Content) -> some View {
        content()
            .background(dragPreview?.target == target ? Color.crossbelt.opacity(0.12) : Color.clear)
            .background { dropFrame(for: target) }
    }

    private func dropFrame(for target: DropTarget) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: DropFrames.self, value: [target: geometry.frame(in: .named(Self.dragSpace))])
        }
        .allowsHitTesting(false)
    }

    private func dropTarget(at point: CGPoint) -> DropTarget? {
        guard dropFrames[.viewport]?.contains(point) == true else { return nil }
        return dropFrames.first { $0.key != .viewport && $0.value.contains(point) }?.key
    }

    private func dragGesture(for id: String, title: String) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.dragSpace))
            .updating($dragPreview) { value, preview, _ in
                preview = DragPreview(title: title, location: value.location, target: dropTarget(at: value.location))
            }
            .onEnded { value in
                switch dropTarget(at: value.location) {
                case .row(let target, let group): _ = move(id, in: group, onto: target)
                case .emptyGroup(let group): _ = move(id, in: group, onto: nil)
                default: break
                }
            }
    }

    private func commandVisibility(_ id: String) -> Binding<Bool> {
        Binding {
            !FileContextMenu.hiddenCommands(from: hiddenCommands).contains(id)
        } set: { visible in
            var hidden = FileContextMenu.hiddenCommands(from: hiddenCommands)
            if visible { hidden.remove(id) } else { hidden.insert(id) }
            hiddenCommands = hidden.sorted().joined(separator: ",")
        }
    }

    private func toolVisibility(_ id: UUID) -> Binding<Bool> {
        Binding {
            store.item(id)?.showsInContextMenu ?? false
        } set: { visible in
            guard var tool = store.item(id), tool.showsInContextMenu != visible else { return }
            tool.showsInContextMenu = visible
            store.save(tool)
        }
    }

    private func groupVisibility(_ id: String) -> Binding<Bool> {
        Binding {
            layout.groups[id]?.hidden != true
        } set: { visible in
            var updated = layout
            guard updated.groups[id] != nil else { return }
            updated.groups[id]?.hidden = visible ? nil : true
            save(updated)
        }
    }

    private func move(_ id: String, in group: String?, onto target: String?) -> Bool {
        var updated = layout
        guard updated.move(id, into: group, onto: target) else { return false }
        withAnimation(.easeInOut(duration: 0.18)) {
            save(updated)
            if let group { expandedGroups.insert(group) }
        }
        return true
    }

    private func addSeparator(in group: String?) {
        var updated = layout
        updated[group: group].insert(FileContextMenuLayout.newSeparatorID(), at: 0)
        save(updated)
        if let group { expandedGroups.insert(group) }
    }

    private func editGroup(_ id: String?, title: String) {
        editingGroup = id
        groupName = title
        showGroupEditor = true
    }

    /// Returns whether a new group was inserted at the top.
    private func saveGroup(_ title: String) -> Bool {
        var updated = layout
        if let editingGroup {
            updated.groups[editingGroup]?.title = title
        } else {
            expandedGroups.insert(updated.addGroup(title: title))
        }
        save(updated)
        showGroupEditor = false
        return editingGroup == nil
    }

    private func save(_ layout: FileContextMenuLayout) {
        if layout == FileContextMenuLayout.standard(tools: tools) {
            savedOrder = ""
        } else if let data = try? JSONEncoder().encode(layout) {
            savedOrder = String(decoding: data, as: UTF8.self)
        }
    }
}
