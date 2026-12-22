import SwiftUI

struct MetadataSourcesSettings: View {
    let scale: CGFloat
    var store = MetadataSourceStore.shared
    @Environment(\.closePanel) private var closePanel
    @State private var draft: MetadataSourceDefinition?
    @State private var pendingDeletion: MetadataSourceDefinition?

    var body: some View {
        if let draft {
            MetadataSourceEditor(source: draft, scale: scale) { source in
                if let source { store.save(source) }
                self.draft = nil
            }
            .id(draft.id)
        } else {
            sourceList
        }
    }

    private var sourceList: some View {
        VStack(alignment: .leading, spacing: 12 * scale) {
            if store.sources.isEmpty {
                Text(L10n.text("Add a source to define the metadata fields a script returns."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                SettingsPageScrollView {
                    VStack(spacing: 0) {
                        ForEach(store.sources) { source in
                            HStack(spacing: 10 * scale) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .foregroundStyle(Color.filetor)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(source.name).fontWeight(.medium)
                                    Text(source.fields.map(\.name).joined(separator: ", "))
                                        .font(.system(size: 11 * scale)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Button { draft = source } label: { Image(systemName: "pencil") }
                                    .help(L10n.text("Edit…"))
                                    .accessibilityLabel(L10n.format("Edit source “%@”", source.name))
                                Button { pendingDeletion = source } label: { Image(systemName: "trash") }
                                    .help(L10n.text("Delete"))
                                    .accessibilityLabel(L10n.format("Delete source “%@”", source.name))
                            }
                            .buttonStyle(.borderless)
                            .padding(10 * scale)
                            if source.id != store.sources.last?.id { Divider() }
                        }
                    }
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false) }
                }
            }
            Button(L10n.text("Add Source…")) { draft = MetadataSourceDefinition() }
                .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
        }
        .background {
            Button("") { closePanel() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
        }
        .confirmationDialog(L10n.text("Delete metadata source?"), isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { source in
            Button(L10n.text("Delete"), role: .destructive) { store.delete(source.id) }
        } message: { source in
            Text(source.name)
        }
    }
}

private struct MetadataSourceEditor: View {
    @State var source: MetadataSourceDefinition
    let scale: CGFloat
    let finish: (MetadataSourceDefinition?) -> Void
    @State private var page = 0
    @State private var showsOutputCheck = false
    @State private var sample = ""
    @State private var responseProblems: [String]?
    @State private var saveProblem: String?
    @State private var choiceFieldID: UUID?

    var body: some View {
        Group {
            if let index = source.fields.firstIndex(where: { $0.id == choiceFieldID }) {
                choicePage($source.fields[index])
            } else {
                sourceEditor
            }
        }
        .onChange(of: source) { _, _ in
            saveProblem = nil
            responseProblems = nil
        }
        .onChange(of: page) { _, _ in showsOutputCheck = false }
    }

    private var sourceEditor: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            Picker(L10n.text("Metadata Source"), selection: $page) {
                Text(L10n.text("Source Definition")).tag(0)
                Text(L10n.text("Script")).tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if page == 1 {
                if showsOutputCheck { jsonEditor }
                else { scriptEditor }
            } else {
                definition
            }
            if let saveProblem {
                Label(saveProblem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.system(size: 11 * scale))
            }
            HStack(spacing: 8 * scale) {
                Spacer()
                Button(L10n.text("Cancel"), action: cancel)
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Save"), action: save)
                    .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
            }
        }
    }

    private var definition: some View {
        SettingsPageScrollView {
            VStack(alignment: .leading, spacing: 8 * scale) {
                input("Name", value: $source.name, example: L10n.text("Invoice Details"))
                HStack(spacing: 10 * scale) {
                    input("Extensions", value: $source.extensions, example: "pdf, docx")
                    input("MIME Types", value: $source.mimeTypes, example: "application/pdf")
                }
                Text(L10n.text("Files qualify when either the extension or the MIME type matches."))
                    .font(.system(size: 11 * scale)).foregroundStyle(.secondary)
                Divider()
                HStack {
                    Text(L10n.text("Output Fields")).fontWeight(.semibold)
                    Spacer()
                    Button(L10n.text("Add Field"), systemImage: "plus") { source.fields.append(.init()) }
                        .buttonStyle(PathsButtonStyle(scale: scale))
                }
                ForEach($source.fields) { $field in
                    HStack(alignment: .bottom, spacing: 8 * scale) {
                        input("JSON Key", value: $field.key, example: "invoiceDate")
                            .frame(idealWidth: 105 * scale)
                        input("Display Name", value: $field.name, example: L10n.text("Invoice Date"))
                        VStack(alignment: .leading, spacing: 4 * scale) {
                            caption("Value Type")
                            HStack(spacing: 4 * scale) {
                                Picker(L10n.text("Value Type"), selection: $field.type) {
                                    ForEach(MetadataSourceValueType.allCases) { type in Text(type.title).tag(type) }
                                }
                                .neutralMenuStyle()
                                .labelsHidden()
                                if field.type == .enumeration {
                                    choiceButton(for: field)
                                }
                            }
                        }
                        .frame(width: 184 * scale, alignment: .leading)
                        Toggle(L10n.text("List"), isOn: $field.isList)
                            .fixedSize()
                            .help(L10n.text("Return an array of values of this type."))
                            .padding(.bottom, 4)
                        Button {
                            source.fields.removeAll { $0.id == field.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.text("Remove Field"))
                        .padding(.bottom, 5)
                    }
                }
            }
        }
    }

    private func choiceButton(for field: MetadataSourceDefinition.Field) -> some View {
        let count = field.enumChoices.count
        let title = count == 0 ? L10n.text("Add Choices…") : L10n.format("Choices (%lld)…", Int64(count))
        return Button {
            choiceFieldID = field.id
        } label: {
            HStack(spacing: 3 * scale) {
                Image(systemName: "list.bullet")
                Text(count.formatted()).monospacedDigit()
            }
            .font(.system(size: 11 * scale))
            .fixedSize()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(nil)
        .accessibilityLabel(title)
        .help(title)
    }

    private func choicePage(_ field: Binding<MetadataSourceDefinition.Field>) -> some View {
        let name = field.wrappedValue.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.isEmpty ? L10n.text("Allowed Choices") : L10n.format("Choices for “%@”", name)
        return VStack(alignment: .leading, spacing: 10 * scale) {
            Button(L10n.text("Back to Source Definition"), systemImage: "chevron.left") { choiceFieldID = nil }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(L10n.text("Add Choice"), systemImage: "plus") {
                    field.wrappedValue.enumChoices.append(.init())
                }
                .buttonStyle(PathsButtonStyle(scale: scale))
            }
            SettingsPageScrollView {
                choiceEditor(field.enumChoices)
            }
        }
    }

    private func choiceEditor(_ choices: Binding<[MetadataSourceDefinition.Field.Choice]>) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8 * scale, verticalSpacing: 6 * scale) {
            if !choices.wrappedValue.isEmpty {
                GridRow {
                    caption("Choice Name")
                    caption("Choice Key")
                }
                ForEach(choices) { $choice in
                    GridRow {
                        TextField(L10n.text("Choice Name"), text: $choice.name)
                            .accessibilityLabel(L10n.text("Choice Name"))
                        TextField(L10n.text("Choice Key"), text: $choice.key)
                            .accessibilityLabel(L10n.text("Choice Key"))
                        Button {
                            let id = choice.id
                            choices.wrappedValue.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.text("Remove Choice"))
                    }
                }
            }
        }
        .textFieldStyle(PathsTextFieldStyle(scale: scale))
    }

    private var scriptEditor: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            Text(L10n.text("Read a JSON object with a files array from stdin. Each item has an id and path. Write and flush one JSON result line per file to stdout."))
                .font(.system(size: 11 * scale)).foregroundStyle(.secondary)
            ExternalScriptField(text: $source.script, scale: scale, title: L10n.text("Script"), scrolls: true, cancel: cancel)
            Button(L10n.text("Check Output…")) { showsOutputCheck = true }
                .buttonStyle(PathsButtonStyle(scale: scale))
        }
    }

    private var jsonEditor: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            Button(L10n.text("Back to Script"), systemImage: "chevron.left") { showsOutputCheck = false }
                .buttonStyle(.borderless)
            Text(L10n.text("Paste one JSON result per line to check it against the declared fields."))
                .font(.system(size: 11 * scale)).foregroundStyle(.secondary)
            TextEditor(text: $sample)
                .font(.system(size: 12 * scale, design: .monospaced))
                .padding(4)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)).allowsHitTesting(false) }
                .accessibilityLabel(L10n.text("JSON Lines"))
                .onChange(of: sample) { _, _ in responseProblems = nil }
            HStack {
                Button(L10n.text("Insert Example")) { sample = source.normalized.exampleResponse ?? "" }
                    .disabled(source.normalized.schemaProblem != nil || !sample.isEmpty)
                Button(L10n.text("Validate JSON")) { responseProblems = source.normalized.responseProblems(sample) }
                    .disabled(sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
            }
            .buttonStyle(PathsButtonStyle(scale: scale))
            if let responseProblems {
                if responseProblems.isEmpty {
                    Label(L10n.text("The response matches the schema."), systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(responseProblems.enumerated()), id: \.offset) { _, problem in Text(problem) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 65 * scale)
                    .foregroundStyle(.red)
                }
            }
        }
    }

    private func input(_ title: String, value: Binding<String>, example: String) -> some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            caption(title)
            TextField(L10n.text(title), text: value, prompt: Text(verbatim: example))
                .textFieldStyle(PathsTextFieldStyle(scale: scale))
        }
    }

    private func caption(_ title: String) -> some View {
        Text(L10n.text(title)).font(.system(size: 11 * scale)).foregroundStyle(.secondary)
    }

    private func cancel() { finish(nil) }

    private func save() {
        let source = source.normalized
        saveProblem = source.configurationProblem
        if saveProblem == nil { finish(source) }
    }
}
