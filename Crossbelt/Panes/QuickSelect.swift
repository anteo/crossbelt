import SwiftUI

nonisolated enum QuickSelection {
    case replace, add, remove, invert

    func apply(_ matches: Set<URL>, to selection: Set<URL>) -> Set<URL> {
        switch self {
        case .replace: matches
        case .add: selection.union(matches)
        case .remove: selection.subtracting(matches)
        case .invert: selection.symmetricDifference(matches)
        }
    }

    static func matches(_ query: String, in items: [FileItem]) -> [FileItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        if query.contains("*") || query.contains("?") {
            let mask = NSPredicate(format: "SELF LIKE[c] %@", query)
            return items.filter { mask.evaluate(with: $0.name) }
        }
        return items.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
}

extension PaneModel {
    func applyQuickSelection(_ change: QuickSelection, to items: [FileItem]) {
        let selected = change.apply(Set(items.map(\.url)), to: selection)
        selection = selected
        if let position = iconSelectionCursor.position, !selected.contains(position) {
            iconSelectionCursor.reset()
        }
        if let position = columns.selectionCursor.position, !selected.contains(position) {
            columns.selectionCursor.reset()
        }
    }
}

struct QuickSelectPopup: View {
    private typealias Action = (title: String, run: () -> Void)

    let app: AppModel
    let pane: PaneModel
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selectedAction = 0
    @AppStorage("textSize") private var textSize = 1

    private var scale: CGFloat { UIScale.value(textSize) }

    private func commands(for matches: [FileItem], hasQuery: Bool) -> [Action] {
        if !hasQuery {
            return [
                (L10n.text("Select All"), { pane.applyQuickSelection(.replace, to: pane.visibleFiles(ordered: false)) }),
                (L10n.text("Deselect All"), { pane.applyQuickSelection(.replace, to: []) })
            ]
        }
        guard !matches.isEmpty else { return [] }
        return [
            (L10n.text("Select Matches"), { pane.applyQuickSelection(.replace, to: matches) }),
            (L10n.text("Add to Selection"), { pane.applyQuickSelection(.add, to: matches) }),
            (L10n.text("Remove from Selection"), { pane.applyQuickSelection(.remove, to: matches) })
        ]
    }

    var body: some View {
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let matches = hasQuery ? QuickSelection.matches(query, in: pane.visibleFiles()) : []
        let actions = commands(for: matches, hasQuery: hasQuery)

        FileCommandPanel(close: close) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "checklist").foregroundStyle(.secondary)
                    TextField(L10n.text("Quick Select"), text: $query,
                              prompt: Text(L10n.text("Name or mask, e.g. *.zip")))
                        .textFieldStyle(.plain)
                        .font(.system(size: 16 * scale))
                        .focused($focused)
                        .onSubmit {
                            guard actions.indices.contains(selectedAction) else { return }
                            run(actions[selectedAction])
                        }
                        .onKeyPress(.downArrow) {
                            selectedAction = min(selectedAction + 1, max(actions.count - 1, 0))
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            selectedAction = max(selectedAction - 1, 0)
                            return .handled
                        }
                        .onChange(of: query) { _, _ in selectedAction = 0 }
                }
                .padding(.horizontal, 18)
                .frame(height: 54 * scale)

                Divider()
                if actions.isEmpty {
                    Text(L10n.text("No matching items"))
                        .font(.system(size: 13 * scale))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 60 * scale)
                } else {
                    actionList(actions)
                }

                if !matches.isEmpty {
                    Divider()
                    preview(matches)
                }
                Divider()
                FileCommandHints(scale: scale)
            }
        }
        .onAppear {
            DispatchQueue.main.async {
                if app.showQuickSelect { focused = true }
            }
        }
    }

    private func actionList(_ actions: [Action]) -> some View {
        VStack(spacing: 0) {
            ForEach(actions.indices, id: \.self) { index in
                let action = actions[index]
                let isSelected = index == selectedAction
                Button { run(action) } label: {
                    Text(action.title)
                        .font(.system(size: 14 * scale))
                        .padding(.horizontal, 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 38 * scale)
                        .background(isSelected ? Color.crossbelt.opacity(0.14) : .clear, in: .rect(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .padding(.horizontal, 8)
            }
        }
        .padding(.vertical, 6)
    }

    private func preview(_ matches: [FileItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.count("%lld matches", matches.count))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 8 * scale)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(matches) { item in
                        Label(item.name, systemImage: item.expandable ? "folder" : "doc")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(height: 26 * scale)
                            .help(item.name)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
            }
            .focusable(false)
            .id(query)
        }
        .font(.system(size: 13 * scale))
        .frame(height: 148 * scale)
    }

    private func close() {
        app.dismissFileOverlay(\.showQuickSelect)
    }

    private func run(_ action: Action) {
        action.run()
        close()
    }
}
