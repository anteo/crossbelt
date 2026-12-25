import AppKit
import SwiftUI

nonisolated enum ReleaseNotes {
    static func forVersion(_ version: String, in changelog: String) -> String? {
        let lines = changelog.components(separatedBy: .newlines)
        guard let heading = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## \(version)" }) else {
            return nil
        }
        let notes = lines.dropFirst(heading + 1).prefix { !$0.hasPrefix("## ") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.isEmpty ? nil : notes
    }

    static func bundled(for version: String) -> String? {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let changelog = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return forVersion(version, in: changelog)
    }
}

struct WhatsNewView: View {
    let version: String
    private let notes: AttributedString?
    @Environment(\.dismiss) private var dismiss

    init(version: String) {
        self.version = version
        notes = ReleaseNotes.bundled(for: version).map { markdown in
            (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("What’s New"))
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Crossbelt \(version)")
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let notes {
                        ForEach(Array(notes.runs[\.presentationIntent].enumerated()), id: \.offset) { _, run in
                            let (intent, range) = run
                            block(Text(AttributedString(notes[range])), intent: intent)
                        }
                    } else {
                        Text(L10n.text("No release notes are available for this version."))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .textSelection(.enabled)
            }
            .frame(height: 420)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))

            Button(L10n.text("OK")) { dismiss() }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(24)
        .frame(width: 680)
        .onExitCommand { dismiss() }
    }

    @ViewBuilder private func block(_ text: Text, intent: PresentationIntent?) -> some View {
        let components = intent?.components ?? []
        if case .header(let level) = components.first?.kind {
            text.font(level <= 3 ? .title2 : .headline)
                .fontWeight(.semibold)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
        } else if let listItem = components.firstIndex(where: {
            if case .listItem = $0.kind { return true }
            return false
        }), case .listItem(let ordinal) = components[listItem].kind {
            let ordered = components.dropFirst(listItem + 1).first?.kind == .orderedList
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: ordered ? "\(ordinal)." : "•").accessibilityHidden(true)
                text
            }
        } else if case .codeBlock = components.first?.kind {
            text.monospaced()
        } else {
            text
        }
    }
}
