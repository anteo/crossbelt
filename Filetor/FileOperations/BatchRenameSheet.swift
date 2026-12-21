import SwiftUI

/// Rename several files at once: replace text, add text, or number them. Shows a live preview.
struct BatchRenameSheet: View {
    let app: AppModel
    let urls: [URL]
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1

    @State private var mode = 0
    @State private var find = ""
    @State private var replaceWith = ""
    @State private var addText = ""
    @State private var addAfter = false
    @State private var baseName = ""
    @State private var start = 1

    private var s: CGFloat { UIScale.value(textSize) }

    private func split(_ name: String) -> (stem: String, ext: String) {
        let ns = name as NSString
        let ext = ns.pathExtension
        return ext.isEmpty ? (name, "") : (ns.deletingPathExtension, "." + ext)
    }

    private var newNames: [String] {
        urls.enumerated().map { i, url in
            let (stem, ext) = split(url.lastPathComponent)
            switch mode {
            case 0:
                guard !find.isEmpty else { return url.lastPathComponent }
                return stem.replacingOccurrences(of: find, with: replaceWith) + ext
            case 1:
                return (addAfter ? stem + addText : addText + stem) + ext
            default:
                let base = baseName.isEmpty ? stem : baseName
                return "\(base) \(start + i)" + ext
            }
        }
    }

    private var problem: String? {
        BatchRenamePlan.nameProblem(in: Array(zip(urls, newNames)))
    }

    private var changed: Bool { zip(urls, newNames).contains { $0.lastPathComponent != $1 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.format("Rename %@ Items", "\(urls.count)")).font(.system(size: 22 * s))

            SegmentedChoice(options: [L10n.text("Replace Text"), L10n.text("Add Text"), L10n.text("Numbering")], selection: $mode, scale: s)

            Group {
                switch mode {
                case 0:
                    field(L10n.text("Find"), $find)
                    field(L10n.text("Replace with"), $replaceWith)
                case 1:
                    field(L10n.text("Text"), $addText)
                    SegmentedChoice(options: [L10n.text("Before name"), L10n.text("After name")],
                                    selection: Binding(get: { addAfter ? 1 : 0 }, set: { addAfter = ($0 == 1) }), scale: s)
                default:
                    field(L10n.text("Name (empty keeps original)"), $baseName)
                    HStack(spacing: 10) {
                        Text(L10n.text("Start at"))
                        TextField("1", value: $start, format: .number)
                            .textFieldStyle(PathsTextFieldStyle(scale: s))
                            .frame(width: 80 * s)
                    }
                }
            }

            Text(L10n.text("Preview")).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(zip(urls, newNames).enumerated()), id: \.offset) { _, pair in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(pair.0.lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
                                Image(systemName: "arrow.right").font(.system(size: 10 * s)).foregroundStyle(.secondary)
                                Text(pair.1).lineLimit(1)
                            }
                            FilePathText(url: pair.0, lines: 1)
                                .font(.system(size: 11 * s))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .frame(height: 170 * s)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)))

            if let problem {
                Text(problem).foregroundStyle(Color.orange)
            }

            HStack(spacing: 12) {
                Spacer()
                Button(L10n.text("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Rename")) {
                    app.applyBatchRename(Array(zip(urls, newNames)))
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil || !changed)
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 520 * s)
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            TextField("", text: text).textFieldStyle(PathsTextFieldStyle(scale: s))
        }
    }
}
