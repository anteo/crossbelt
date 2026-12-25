import AppKit
import SwiftUI

struct ShortcutEditor: View {
    let app: AppModel
    @State private var search = SearchQuery()
    @State private var recording: Recording?
    @State private var monitor: Any?
    @State private var feedback: (commandID: String, message: String)?
    @State private var confirmsReset = false

    private struct Recording {
        let command: AppCommand
        let index: Int?
    }

    private struct SearchGroup: Identifiable {
        let title: String
        let entries: [Entry]
        var id: String { title }
    }

    private struct ShortcutLabel {
        let text: String
        let isCustom: Bool
    }

    private struct Entry: Identifiable {
        let command: AppCommand
        let shortcutLabels: [ShortcutLabel]
        let keys: String
        var id: String { command.id }

        init(_ command: AppCommand) {
            self.command = command
            let defaults = command.shortcuts.map { ShortcutAssignment($0) }
            let labels = command.activeShortcuts.map { binding in
                let assignment = ShortcutAssignment(binding)
                return ShortcutLabel(text: binding.text, isCustom: !defaults.contains { $0.hasSameKeys(as: assignment) })
            }
            shortcutLabels = labels
            keys = labels.map(\.text).joined(separator: " / ")
        }
    }

    @Observable fileprivate final class SearchQuery {
        var text = ""
        var matches: Set<String>?
    }

    private nonisolated struct SearchDocument: Equatable, Sendable {
        let id: String
        let fields: [String]
    }

    private nonisolated struct SearchRequest: Equatable, Sendable {
        let text: String
        let documents: [SearchDocument]

        func matchingIDs() -> Set<String> {
            var matches = Set<String>()
            for document in documents {
                if Task.isCancelled { break }
                if document.fields.contains(where: { $0.localizedCaseInsensitiveContains(text) }) {
                    matches.insert(document.id)
                }
            }
            return matches
        }
    }

    private struct SearchField: View {
        @Bindable var query: SearchQuery
        let documents: [SearchDocument]

        var body: some View {
            let request = SearchRequest(text: query.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                        documents: documents)
            return HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.text("Search actions"), text: $query.text).textFieldStyle(.plain)
            }
            .padding(8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .task(id: request) { await apply(request) }
        }

        private func apply(_ request: SearchRequest) async {
            if request.text.isEmpty && query.matches == nil { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }

            let matches: Set<String>?
            if request.text.isEmpty {
                matches = nil
            } else {
                let worker = Task.detached(priority: .userInitiated) { request.matchingIDs() }
                matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            }
            guard !Task.isCancelled,
                  query.text.trimmingCharacters(in: .whitespacesAndNewlines) == request.text else { return }
            if query.matches != matches { query.matches = matches }
        }
    }

    private struct SearchResults<Row: View>: View {
        let search: SearchQuery
        let groups: [SearchGroup]
        let row: (Entry) -> Row

        private var results: [SearchGroup] {
            guard let matches = search.matches else { return groups }
            return groups.compactMap { group in
                let entries = group.entries.filter { matches.contains($0.id) }
                return entries.isEmpty ? nil : SearchGroup(title: group.title, entries: entries)
            }
        }

        var body: some View {
            let results = self.results
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if results.isEmpty {
                        Text(L10n.text("No matching actions")).foregroundStyle(.secondary).padding(.vertical, 16)
                    }
                    ForEach(results) { group in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(group.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 6)
                            Divider()
                            ForEach(group.entries) { entry in
                                row(entry)
                                Divider()
                            }
                        }
                    }
                }
            }
            .settingsPageScrollMargins()
        }
    }

    private var preferences: ShortcutPreferences { .shared }

    private var groups: [SearchGroup] {
        let fixed = CommandSection.allCases.map { section in
            let commands = CommandCatalog.all.filter { $0.section == section && $0.inShortcuts }
            return SearchGroup(title: section.title, entries: commands.map { Entry($0) })
        }
        let dynamic = CommandCatalog.dynamicGroups(in: app).map { group in
            SearchGroup(title: group.title, entries: group.commands.map { Entry($0) })
        }
        return (fixed + dynamic).filter { !$0.entries.isEmpty }
    }

    var body: some View {
        let groups = self.groups
        let documents = groups.flatMap { group in
            group.entries.map { entry in
                SearchDocument(id: entry.id, fields: [group.title, entry.command.title, entry.keys, entry.command.shortcutDetail ?? ""])
            }
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SearchField(query: search, documents: documents)
                Button(L10n.text("Restore Defaults")) {
                    stopRecording()
                    confirmsReset = true
                }
                .disabled(preferences.overrides.isEmpty)
            }
            SearchResults(search: search, groups: groups, row: row)
        }
        .confirmationDialog(L10n.text("Restore all default shortcuts?"), isPresented: $confirmsReset) {
            Button(L10n.text("Restore Defaults")) {
                stopRecording()
                preferences.restoreAll()
            }
        }
        .onDisappear { stopRecording() }
    }

    private func row(_ entry: Entry) -> some View {
        let command = entry.command
        let addingShortcut = recording?.command.id == command.id && recording?.index == nil
        return VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(command.title).lineLimit(1).help(command.title)
                    if let detail = command.shortcutDetail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(detail)
                    }
                }
                if command.canEditShortcuts && entry.shortcutLabels.count < ShortcutPreferences.limit && !addingShortcut {
                    Button { startRecording(command, at: nil) } label: {
                        Color.clear
                            .frame(minWidth: 24, maxWidth: .infinity)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.format("Add shortcut for %@", "\(command.title)"))
                } else {
                    Spacer(minLength: 0)
                }
                HStack(spacing: 0) {
                    shortcutControls(for: command, labels: entry.shortcutLabels)
                }
            }
            if let feedback, feedback.commandID == command.id {
                Text(feedback.message)
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .systemOrange))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .padding(.vertical, 6)
    }

    @ViewBuilder private func shortcutControls(for command: AppCommand, labels: [ShortcutLabel]) -> some View {
        let isRecording = recording?.command.id == command.id
        ForEach(Array(labels.enumerated()), id: \.element.text) { index, label in
            if isRecording && recording?.index == index {
                recordingButton(for: command)
            } else if command.canEditShortcuts {
                ShortcutChip(text: label.text, isCustom: label.isCustom, edit: { startRecording(command, at: index) },
                             remove: { remove(at: index, from: command) })
            } else {
                Text(label.text)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, ShortcutChip.trailingGap)
            }
        }
        if command.canEditShortcuts && isRecording && recording?.index == nil {
            recordingButton(for: command)
        }
        Group {
            if command.canEditShortcuts {
                Menu {
                    Button(L10n.text("Add Shortcut…")) { startRecording(command, at: nil) }
                        .disabled(labels.count >= ShortcutPreferences.limit)
                    Button(labels.count == 1 ? L10n.text("Clear Shortcut") : L10n.text("Clear Shortcuts")) {
                        stopRecording()
                        preferences.set([], for: command)
                    }
                    .disabled(labels.isEmpty)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L10n.format("Shortcuts for %@", "\(command.title)"))
            } else {
                Image(systemName: "lock")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .help(L10n.text("This shortcut is fixed."))
                    .accessibilityLabel(L10n.text("Fixed shortcut"))
            }
        }
        .frame(width: 20, height: 24)
    }

    private func recordingButton(for command: AppCommand) -> some View {
        Button(L10n.text("Type Shortcut")) { stopRecording() }
            .buttonStyle(.borderedProminent)
            .font(.caption.monospaced().weight(.semibold))
            .fixedSize()
            .help(L10n.text("Click or press Esc to cancel"))
            .accessibilityLabel(L10n.format("Type shortcut for %@", "\(command.title)"))
            .accessibilityHint(L10n.text("Click or press Escape to cancel recording."))
            .padding(.trailing, ShortcutChip.trailingGap)
    }

    private func startRecording(_ command: AppCommand, at index: Int?) {
        stopRecording()
        recording = Recording(command: command, index: index)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window = NSApp.keyWindow] event in
            guard let window, event.window === window, let recording else { return event }
            if event.isARepeat { return nil }
            if event.keyCode == 53 { stopRecording() }
            else { record(event, for: recording) }
            return nil
        }
    }

    private func record(_ event: NSEvent, for recording: Recording) {
        let command = recording.command
        var assignments = preferences.assignments(for: command)
        let slot = recording.index.flatMap { assignments.indices.contains($0) ? assignments[$0] : nil }
        let defaultBinding = command.shortcuts.first.map { ShortcutAssignment($0) }
        let current = slot ?? assignments.first ?? defaultBinding
        let original = !command.bareDeleteKeyCodesInPane.isEmpty && current?.scope == .pane ? defaultBinding : current
        let scope = original?.scope ?? (command.usesMenuShortcut ? .menu : .window)
        guard let binding = CommandShortcut(recording: event, scope: scope,
                                            showsInMenu: original?.showsInMenu ?? command.usesMenuShortcut,
                                            bareDeleteKeyCodesInPane: command.bareDeleteKeyCodesInPane),
              binding.canRecord else {
            feedback = (command.id, L10n.text("Use ⌘ or ⌃ with a key, or use a function key. Some shortcuts are reserved."))
            return
        }
        let candidate = ShortcutAssignment(binding)
        let commands = CommandCatalog.all + CommandCatalog.dynamicGroups(in: app).flatMap(\.commands)
        if let conflict = preferences.conflict(for: candidate, event: event, among: commands, excluding: command, replacing: recording.index) {
            let message = conflict.id == command.id ? L10n.text("This shortcut is already assigned here.") : L10n.format("Already used by %@.", "\(conflict.title)")
            feedback = (command.id, message)
            return
        }
        if let index = recording.index, assignments.indices.contains(index) { assignments[index] = candidate }
        else { assignments.append(candidate) }
        preferences.set(assignments, for: command)
        stopRecording()
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        feedback = nil
    }

    private func remove(at index: Int, from command: AppCommand) {
        stopRecording()
        var assignments = preferences.assignments(for: command)
        guard assignments.indices.contains(index) else { return }
        assignments.remove(at: index)
        preferences.set(assignments, for: command)
    }
}

private struct ShortcutChip: View {
    static let trailingGap: CGFloat = 18

    let text: String
    let isCustom: Bool
    let edit: () -> Void
    let remove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: edit) {
                Text(text)
                    .foregroundStyle(isCustom ? Color.blue : Color.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 24)
                    .background(Color.primary.opacity(hovered ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(L10n.format("Change %@", "\(text)"))
            .accessibilityAction(named: Text(L10n.text("Remove shortcut"))) { remove() }

            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.trailingGap, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.format("Remove %@", "\(text)"))
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}
