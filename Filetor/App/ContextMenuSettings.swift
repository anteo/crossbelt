import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct ContextMenuSettings: View {
    let store: ExternalToolStore
    let scale: CGFloat
    @AppStorage(FileContextMenu.orderKey) private var savedOrder = ""
    @AppStorage(FileContextMenu.hiddenCommandsKey) private var hiddenCommands = ""
    @State private var dropTarget: String?

    private var tools: [ExternalTool] { store.items.filter(\.isConfigured) }
    private var order: [String] { FileContextMenu.order(from: savedOrder, tools: tools) }

    var body: some View {
        let order = self.order
        let toolsByID = Dictionary(tools.map { ($0.commandID, $0) }, uniquingKeysWith: { first, _ in first })
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 10 * scale) {
                HStack {
                    Button(L10n.text("Add Separator")) {
                        saveOrder([FileContextMenu.newSeparatorID()] + order)
                        scroll.scrollTo("contextMenuRows", anchor: .top)
                    }
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    Spacer()
                    Button(L10n.text("Reset Order")) { savedOrder = "" }
                        .buttonStyle(PathsButtonStyle(scale: scale))
                        .disabled(savedOrder.isEmpty)
                }
                SettingsPageScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(order.enumerated()), id: \.element) { index, id in
                            let previous = index > 0 ? order[index - 1] : nil
                            let next = index + 1 < order.count ? order[index + 1] : nil
                            menuRow(id, tool: toolsByID[id], previous: previous, next: next)
                            if next != nil { Divider().padding(.horizontal, 14) }
                        }
                    }
                    .id("contextMenuRows")
                    .overlay {
                        RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1))
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    private func menuRow(_ id: String, tool: ExternalTool?, previous: String?, next: String?) -> some View {
        let separator = FileContextMenu.isSeparator(id)
        let title = separator ? L10n.text("Separator") : (tool?.name ?? FileContextMenu.title(for: id))
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(separator ? Color.secondary : Color.primary)
                    .lineLimit(1)
                if let tool {
                    Image(systemName: tool.kind.symbol)
                        .foregroundStyle(.secondary)
                        .help(tool.kind.title)
                        .accessibilityLabel(tool.kind.title)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .draggable(ContextMenuRowDrag(id: id))
            .help(L10n.text("Drag to reorder"))
            .accessibilityElement(children: .combine)
            .accessibilityActions {
                if let previous { Button(L10n.text("Move Up")) { _ = move(id, onto: previous) } }
                if let next { Button(L10n.text("Move Down")) { _ = move(id, onto: next) } }
            }

            if separator {
                Button {
                    saveOrder(order.filter { $0 != id })
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                        .frame(width: 24 * scale, height: 20 * scale)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Remove Separator"))
                .help(L10n.text("Remove Separator"))
            } else if let tool {
                Toggle(title, isOn: toolVisibility(tool.id))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .help(L10n.text("Show in Context Menu"))
            } else if FileContextMenu.configurableCommands.contains(id) {
                Toggle(title, isOn: commandVisibility(id))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .help(L10n.text("Show in Context Menu"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9 * scale)
        .background(dropTarget == id ? Color.filetor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .dropDestination(for: ContextMenuRowDrag.self) { rows, _ in
            guard let source = rows.first else { return false }
            return move(source.id, onto: id)
        } isTargeted: { targeted in
            if targeted {
                dropTarget = id
            } else if dropTarget == id {
                dropTarget = nil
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

    private func move(_ id: String, onto target: String) -> Bool {
        var order = self.order
        guard let source = order.firstIndex(of: id), let destination = order.firstIndex(of: target) else { return false }
        guard source != destination else { return true }
        order.remove(at: source)
        order.insert(id, at: destination)
        withAnimation(.easeInOut(duration: 0.18)) { saveOrder(order) }
        return true
    }

    private func saveOrder(_ order: [String]) {
        savedOrder = order == FileContextMenu.defaultOrder(tools: tools) ? "" : order.joined(separator: ",")
    }
}

private nonisolated struct ContextMenuRowDrag: Codable, Transferable {
    let id: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.anteo.filetor.context-menu-row", conformingTo: .data))
            .visibility(.ownProcess)
    }
}
