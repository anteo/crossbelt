import SwiftUI

/// Popup with a search field listing all commands (⌘K).
struct CommandPalette: View {
    let app: AppModel
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("aiProvider") private var aiProvider = 0

    private var s: CGFloat { UIScale.value(textSize) }

    private struct Result {
        let cmd: AppCommand
        let title: String
        let enabled: Bool
        var text: String? = nil
    }

    private var results: [Result] {
        let context = CommandContext(app: app, dropStack: app.paletteDropStackSelection)
        let q = query.trimmingCharacters(in: .whitespaces)
        let matches = CommandCatalog.all.filter { command in
            command.inPalette && (q.isEmpty || command.title.localizedCaseInsensitiveContains(q)
                                  || command.title(in: context).localizedCaseInsensitiveContains(q))
        }
        var rows = matches.map { Result(cmd: $0, title: $0.title(in: context), enabled: $0.canRun(in: context)) }
        for group in CommandCatalog.dynamicGroups(in: app) {
            rows += group.commands.compactMap { command in
                let title = "\(group.title) › \(command.title)"
                guard q.isEmpty || title.localizedCaseInsensitiveContains(q)
                    || command.shortcutDetail?.localizedCaseInsensitiveContains(q) == true else { return nil }
                return Result(cmd: command, title: title, enabled: command.canRun(in: context))
            }
        }
        let prefix: (Result) -> Bool = { q.isEmpty || $0.title.lowercased().hasPrefix(q.lowercased()) }
        let ordered = rows.filter(prefix) + rows.filter { !prefix($0) }
        var list = ordered.filter(\.enabled) + ordered.filter { !$0.enabled }
        let ask = CommandCatalog["askAI"]
        if aiProvider != 0, ask.canRun(in: context), q.split(separator: " ").count >= 2 {
            list.append(Result(cmd: ask, title: L10n.format("Search with AI: %@", "\(q)"), enabled: true, text: q))
        }
        return list
    }

    private func run(_ i: Int) {
        let list = results
        guard list.indices.contains(i), list[i].enabled else { return }
        let result = list[i]
        let context = CommandContext(app: app, text: result.text, dropStack: app.paletteDropStackSelection)
        app.showPalette = false
        DispatchQueue.main.async {
            result.cmd.perform(in: context)
        }
    }

    var body: some View {
        let list = results
        FileCommandPanel(close: { app.dismissFileOverlay(\.showPalette) }) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(aiProvider != 0 ? L10n.text("Search actions or ask AI…") : L10n.text("Search actions…"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16 * s))
                        .focused($focused)
                        .onSubmit { run(index) }
                        .onKeyPress(.downArrow) { index = min(index + 1, max(list.count - 1, 0)); return .handled }
                        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                        .onChange(of: query) { _, _ in index = 0 }
                }
                .padding(.horizontal, 18)
                .frame(height: 54 * s)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.cmd.id) { i, r in
                                row(r, selected: i == index)
                                    .id(r.cmd.id)
                                    .onTapGesture { run(i) }
                            }
                            if list.isEmpty {
                                Text(L10n.text("No matching commands"))
                                    .font(.system(size: 13.5 * s))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, minHeight: 60 * s)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 380 * s)
                    .onChange(of: index) { _, new in
                        if list.indices.contains(new) { proxy.scrollTo(list[new].cmd.id) }
                    }
                }
                Divider()
                FileCommandHints(scale: s)
            }
        }
        .onAppear {
            // Let the menu key equivalent finish dispatching before focusing the new field.
            DispatchQueue.main.async {
                if app.showPalette { focused = true }
            }
        }
    }

    private func row(_ result: Result, selected: Bool) -> some View {
        let cmd = result.cmd
        let enabled = result.enabled
        let selectionColor = enabled ? Color.crossbelt.opacity(0.14) : Color.primary.opacity(0.10)
        return HStack(spacing: 0) {
            Text(result.title)
                .font(.system(size: 14 * s))
                .foregroundStyle(enabled ? Color.primary : Color.primary.opacity(0.35))
            Spacer(minLength: 12)
            if !cmd.keys.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(cmd.keys.split(separator: " ").enumerated()), id: \.offset) { _, k in
                        Text(String(k))
                            .font(.system(size: 12 * s))
                            .foregroundStyle(enabled ? Color.primary : Color.primary.opacity(0.35))
                            .frame(minWidth: 24 * s, minHeight: 22 * s)
                            .padding(.horizontal, 2)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.1)))
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 38 * s)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? selectionColor : .clear))
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
    }
}

struct FileCommandPanel<Content: View>: View {
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    @AppStorage("textSize") private var textSize = 1
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.16)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            content()
                .frame(width: 560 * UIScale.value(textSize))
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
                .scaleEffect(reduceMotion || appeared ? 1 : 0.97, anchor: .top)
                .padding(.top, 92)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.16)) { appeared = true }
        }
    }
}

struct FileCommandHints: View {
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 18) {
            Text(L10n.text("↑ ↓ to move"))
            Text(L10n.text("Return to run"))
            Text(L10n.text("Esc to close"))
            Spacer(minLength: 0)
        }
        .font(.system(size: 12 * scale))
        .foregroundStyle(Color.primary.opacity(0.5))
        .padding(.horizontal, 18)
        .frame(height: 36 * scale)
        .background(Color.primary.opacity(0.03))
    }
}

/// One-time hint shown after the first launch: "Press ⌘K to browse actions".
struct ActionsHint: View {
    let app: AppModel
    @AppStorage("actionsHintShown") private var shown = false
    @AppStorage("textSize") private var textSize = 1
    @State private var visible = false

    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        ZStack {
            // Keeps the view alive so the .task below runs even while the hint is hidden.
            Color.clear.frame(width: 1, height: 1).allowsHitTesting(false)
            if visible {
                HStack(spacing: 10) {
                    Text(L10n.text("Press"))
                    HStack(spacing: 4) {
                        key("⌘")
                        key("K")
                    }
                    Text(L10n.text("to browse actions"))
                    Button { withAnimation { visible = false } } label: {
                        Text("✕")
                            .font(.system(size: 11 * s))
                            .frame(width: 24 * s, height: 24 * s)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 4)
                }
                .font(.system(size: 14 * s))
                .foregroundStyle(.white)
                .padding(.leading, 18)
                .padding(.trailing, 10)
                .frame(height: 44 * s)
                .background(Capsule().fill(Color(white: 0.11)))
                .shadow(color: .black.opacity(0.28), radius: 15, y: 10)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .task {
            guard !shown else { return }
            try? await Task.sleep(for: .seconds(1))
            shown = true
            withAnimation { visible = true }
            try? await Task.sleep(for: .seconds(12))
            withAnimation { visible = false }
        }
        .onChange(of: app.showPalette) { _, on in
            if on { withAnimation { visible = false } }
        }
    }

    private func key(_ k: String) -> some View {
        Text(k)
            .font(.system(size: 12.5 * s))
            .padding(.horizontal, 6)
            .frame(minWidth: 24 * s, minHeight: 24 * s)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.16)))
    }
}
