import SwiftUI

/// One tab of the shortcuts panel.
struct ShortcutGroup: Identifiable {
    let title: String
    let entries: [(name: String, keys: String)]
    var id: String { title }
}

/// The same bindings used by the menus and keyboard responders.
@MainActor enum Shortcuts {
    static var groups: [ShortcutGroup] {
        CommandSection.allCases.map { section in
            let commands = CommandCatalog.all.filter { $0.section == section && $0.inShortcuts }
            return ShortcutGroup(title: section.title, entries: commands.map {
                ($0.title, $0.keys.isEmpty ? "—" : $0.keys)
            })
        }
    }
}

/// Bottom panel listing the shortcuts in tabs (⌥⌘K).
struct ShortcutsPanel: View {
    let app: AppModel
    @State private var selected = CommandSection.navigation.title
    @AppStorage("textSize") private var textSize = 1

    private var s: CGFloat { UIScale.value(textSize) }
    private let columnCount = 3

    private var columns: [[(name: String, keys: String)]] {
        let entries = Shortcuts.groups.first { $0.title == selected }?.entries ?? []
        let perColumn = max(4, (entries.count + columnCount - 1) / columnCount)
        return (0..<columnCount).map { c in
            let start = c * perColumn
            guard start < entries.count else { return [] }
            return Array(entries[start..<min(start + perColumn, entries.count)])
        }
    }

    var body: some View {
        let columns = self.columns
        let extraRows = max(0, (columns.first?.count ?? 0) - 4)
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                ForEach(Shortcuts.groups) { g in
                    let on = selected == g.title
                    Text(g.title)
                        .font(.system(size: 13 * s, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.primary : Color.primary.opacity(0.55))
                        .padding(.horizontal, 12)
                        .padding(.top, 14 * s)
                        .padding(.bottom, 12 * s)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(on ? Color.crossbelt : Color.clear).frame(height: 2)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selected = g.title }
                }
                Spacer(minLength: 0)
                Button(L10n.text("Edit Shortcuts…")) {
                    app.settingsPage = .shortcuts
                    app.showSettings = true
                }
                .controlSize(.small)
                Button { app.showShortcuts = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9 * s, weight: .bold))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .frame(width: 22 * s, height: 22 * s)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 22)
            Divider()
            HStack(alignment: .top, spacing: 40) {
                ForEach(columns.indices, id: \.self) { c in
                    VStack(spacing: 0) {
                        ForEach(Array(columns[c].enumerated()), id: \.offset) { _, e in
                            row(e.name, e.keys)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .frame(height: (232 + 40 * CGFloat(extraRows)) * s)
        .background(Color(nsColor: .windowBackgroundColor))
        .shadow(color: .black.opacity(0.12), radius: 14, y: -4)
    }

    private func row(_ name: String, _ keys: String) -> some View {
        HStack(spacing: 0) {
            Text(name)
                .font(.system(size: 13.5 * s))
                .lineLimit(1)
                .frame(width: 190 * s, alignment: .leading)
            if keys == "—" {
                Text("—").font(.system(size: 13 * s)).foregroundStyle(Color.primary.opacity(0.35))
            } else {
                HStack(spacing: 4) {
                    ForEach(Array(keys.split(separator: " ").enumerated()), id: \.offset) { _, k in
                        Text(String(k))
                            .font(.system(size: 12.5 * s))
                            .frame(minWidth: 26 * s, minHeight: 24 * s)
                            .padding(.horizontal, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 40 * s)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }
}
