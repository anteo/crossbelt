import SwiftUI

struct BatchRenameSheet: View {
    private enum TemplateDialog: Identifiable {
        case save, delete(BatchRenameTemplateStore.Template)

        var id: String {
            switch self {
            case .save: "save"
            case let .delete(template): template.id.uuidString
            }
        }
    }

    let app: AppModel
    let urls: [URL]
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1

    @State private var rules = BatchRenameTemplateStore.shared.draft.rules
    @State private var waitsForTyping = false
    @State private var selectedTemplateID = BatchRenameTemplateStore.shared.draft.templateID
    @State private var templateDialog: TemplateDialog?
    @State private var templateName = ""
    @State private var selectedID: UUID?
    @GestureState private var dropTarget: Int?
    @State private var onlyChanged = false
    @State private var manualColumnWidths: [BatchRenamePreviewColumn: CGFloat] = [:]
    @State private var preview: BatchRenamePreview?
    @State private var result: BatchRenamePreview.Result?
    @State private var displayedRequest: BatchRenamePreview.Request?
    @State private var invalidPattern: BatchRenameRule.InvalidPattern?
    @State private var loadFailed = false

    private var metadataSources: [MetadataSourceDefinition] { app.active.metadataSources.sources }
    private var request: BatchRenamePreview.Request {
        let sourceIDs = Set(rules.filter { $0.operation == .metadata }.compactMap { $0.metadataField?.sourceID })
        return .init(rules: rules, waitsForTyping: waitsForTyping,
                     metadataSources: metadataSources.filter { sourceIDs.contains($0.id) },
                     scriptHelpers: sourceIDs.isEmpty ? "" : app.active.externalTools.scriptHelpers)
    }
    private var scale: CGFloat { UIScale.value(textSize) }
    private var ruleRowHeight: CGFloat { 28 * scale }
    private var ruleRowSpacing: CGFloat { 2 * scale }
    private var ruleListHeight: CGFloat {
        let visibleRows = min(rules.count, 3)
        return CGFloat(visibleRows) * ruleRowHeight + CGFloat(max(visibleRows - 1, 0)) * ruleRowSpacing
    }

    private var previewHorizontalInset: CGFloat { BatchRenamePreviewColumn.cellInset * scale }
    private var selectedIndex: Int? { rules.firstIndex { $0.id == selectedID } ?? rules.indices.first }
    private var templateStore: BatchRenameTemplateStore { .shared }
    private var currentTemplate: BatchRenameTemplateStore.Template? {
        templateStore.templates.first { $0.id == selectedTemplateID }
    }

    var body: some View {
        let currentRequest = request
        let changedCount = result?.changedCount ?? 0
        let conflictCount = result?.conflictCount ?? 0
        let isCurrent = displayedRequest == currentRequest
        let canRename = isCurrent && invalidPattern == nil && conflictCount == 0 && changedCount > 0
        VStack(alignment: .leading, spacing: 14 * scale) {
            Text(L10n.format("Rename %@ Items", "\(urls.count)"))
                .font(.system(size: 22 * scale))

            HStack(spacing: 16 * scale) {
                ruleEditor
                    .frame(minWidth: 182 * scale, idealWidth: 258 * scale, maxWidth: 282 * scale)
                Divider()
                previewTable
            }
            .frame(idealHeight: 420 * scale, maxHeight: 420 * scale)

            Divider()
            HStack(spacing: 8 * scale) {
                if loadFailed {
                    Label(L10n.text("Couldn’t load the rename preview."), systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                } else if !isCurrent {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("Checking names…")).foregroundStyle(.secondary)
                } else if let invalidPattern {
                    Label(invalidPattern.localizedDescription, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                } else {
                    Text(L10n.format("Proposed renames (%@ of %@)", "\(changedCount)", "\(urls.count)"))
                        .foregroundStyle(.secondary)
                    if conflictCount > 0 {
                        Label(L10n.format("Conflicts (%@)", "\(conflictCount)"), systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    }
                }
                Spacer()
                Button(L10n.text("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Rename")) {
                    guard let result, displayedRequest == request, result.conflictCount == 0 else { return }
                    app.applyBatchRename(result.rows.map { ($0.url, $0.name) })
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
                .keyboardShortcut(.defaultAction)
                .opacity(canRename ? 1 : 0.45)
                .disabled(!canRename)
            }
        }
        .font(.system(size: 13 * scale))
        .padding(24 * scale)
        .frame(idealWidth: 926 * scale, maxWidth: 926 * scale)
        .sheet(item: $templateDialog) { dialog in
            templatePrompt(dialog)
                .environment(\.closePanel, PanelCloser(action: { templateDialog = nil }))
        }
        .task {
            guard let native = app.fileSystems.nativeURLs(for: urls) else {
                loadFailed = true
                return
            }
            preview = try? await BatchRenamePreview.load(urls: urls, nativeURLs: native, using: app.fileSystems)
        }
        .task(id: preview == nil ? nil : currentRequest) {
            guard let preview else { return }
            do {
                let updated = try await currentRequest.evaluate(in: preview)
                guard !Task.isCancelled, request == currentRequest else { return }
                result = updated
                invalidPattern = nil
            } catch let error as BatchRenameRule.InvalidPattern {
                guard !Task.isCancelled, request == currentRequest else { return }
                result = nil
                invalidPattern = error
            } catch {
                return
            }
            displayedRequest = currentRequest
        }
    }

    private var ruleEditor: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            ViewThatFits(in: .horizontal) {
                ruleHeader(compact: false)
                ruleHeader(compact: true)
            }

            ScrollView {
                VStack(spacing: ruleRowSpacing) {
                    ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                        ruleRow(rule, index: index)
                    }
                }
            }
            .frame(idealHeight: ruleListHeight, maxHeight: ruleListHeight)

            HStack(spacing: 5 * scale) {
                ruleButton("Move Rule Up", icon: "chevron.up", enabled: selectedIndex.map { $0 > 0 } == true) {
                    if let index = selectedIndex { moveRule(from: index, to: index - 1) }
                }
                ruleButton("Move Rule Down", icon: "chevron.down", enabled: selectedIndex.map { $0 + 1 < rules.count } == true) {
                    if let index = selectedIndex { moveRule(from: index, to: index + 1) }
                }
                Spacer()
                ruleButton("Remove Rule", icon: "minus", enabled: selectedIndex != nil) {
                    if let index = selectedIndex {
                        var updated = rules
                        updated.remove(at: index)
                        setRules(updated)
                        selectedID = updated.indices.contains(index) ? updated[index].id : updated.last?.id
                    }
                }
            }

            Divider()
            ScrollView {
                if let index = selectedIndex {
                    let rule = rules[index]
                    ruleFields(Binding(
                        get: { rules.first { $0.id == rule.id } ?? rule },
                        set: { updated in
                            guard let index = rules.firstIndex(where: { $0.id == rule.id }),
                                  rules[index] != updated else { return }
                            let waitsForTyping = updated.isTextEdit(of: rules[index])
                            var edited = rules
                            edited[index] = updated
                            setRules(edited, waitsForTyping: waitsForTyping)
                        }
                    ))
                    .id(rule.id)
                }
            }
        }
    }

    private func ruleHeader(compact: Bool) -> some View {
        HStack(spacing: 5 * scale) {
            Text(L10n.text("Rules")).fontWeight(.semibold).fixedSize()
            Spacer(minLength: 0)
            templateMenu
            Menu {
                ForEach(BatchRenameRule.Operation.allCases, id: \.self) { operation in
                    Button(L10n.text(operation.rawValue)) {
                        let rule = BatchRenameRule(operation: operation)
                        setRules(rules + [rule])
                        selectedID = rule.id
                    }
                }
            } label: {
                let label = Label(L10n.text("Rule"), systemImage: "plus")
                if compact { label.labelStyle(.iconOnly) }
                else { label }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L10n.text("Add Rule"))
            .help(L10n.text("Add Rule"))
        }
    }

    private var templateMenu: some View {
        Menu(L10n.text("Templates")) {
            ForEach(templateStore.templates) { template in
                Button {
                    selectedTemplateID = template.id
                    selectedID = template.rules.first?.id
                    setRules(template.rules)
                } label: {
                    if template.id == selectedTemplateID {
                        Label(template.name, systemImage: "checkmark")
                    } else {
                        Text(template.name)
                    }
                }
            }
            if !templateStore.templates.isEmpty { Divider() }
            Button(L10n.text("Save as Template…")) {
                templateName = ""
                templateDialog = .save
            }
            .disabled(rules.isEmpty)
            if let template = currentTemplate {
                Button(L10n.text("Update Template")) {
                    templateStore.updateTemplate(template.id, rules: rules)
                }
                .disabled(rules.isEmpty || rules == template.rules)
                Button(L10n.text("Delete template"), role: .destructive) {
                    templateDialog = .delete(template)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    @ViewBuilder
    private func templatePrompt(_ dialog: TemplateDialog) -> some View {
        switch dialog {
        case .save:
            let name = templateName.trimmingCharacters(in: .whitespacesAndNewlines)
            let nameTaken = templateStore.containsName(name)
            CrossbeltDialog(title: L10n.text("Save as Template"), confirmTitle: L10n.text("Save"),
                          canConfirm: !name.isEmpty && !nameTaken && !rules.isEmpty, confirm: {
                guard let template = templateStore.addTemplate(named: name, rules: rules) else { return }
                selectedTemplateID = template.id
                rememberDraft()
                templateDialog = nil
            }) {
                CrossbeltDialogTextField(title: L10n.text("Name"), text: $templateName)
                if nameTaken {
                    Text(L10n.text("A template with this name already exists.")).foregroundStyle(.secondary)
                }
            }
        case let .delete(template):
            CrossbeltDialog(title: L10n.text("Delete template"), confirmTitle: L10n.text("Delete"), kind: .destructive, confirm: {
                templateStore.deleteTemplate(template.id)
                if selectedTemplateID == template.id { selectedTemplateID = nil }
                templateDialog = nil
            }) {
                Text(L10n.format("Delete the template “%@”?", template.name))
            }
        }
    }

    private func setRules(_ rules: [BatchRenameRule], waitsForTyping: Bool = false) {
        self.rules = rules
        self.waitsForTyping = waitsForTyping
        rememberDraft()
    }

    private func rememberDraft() {
        templateStore.remember(.init(rules: rules, templateID: currentTemplate?.id))
    }

    private func ruleRow(_ rule: BatchRenameRule, index: Int) -> some View {
        let isSelected = selectedIndex == index
        let shape = RoundedRectangle(cornerRadius: 5)
        return HStack(spacing: 0) {
            Button {
                selectedID = rule.id
            } label: {
                HStack {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                    Text(L10n.text(rule.operation.rawValue))
                    Spacer(minLength: 0)
                    if let problem = patternProblem(for: rule.id) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                            .accessibilityLabel(problem)
                            .help(problem)
                    }
                }
                .padding(.horizontal, 6 * scale)
                .frame(height: ruleRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .frame(width: 28 * scale, height: ruleRowHeight)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .global)
                        .updating($dropTarget) { value, target, _ in
                            let destination = dropIndex(from: index, translation: value.translation.height)
                            target = destination == index ? nil : destination
                        }
                        .onEnded { value in
                            let destination = dropIndex(from: index, translation: value.translation.height)
                            guard destination != index else { return }
                            withAnimation(.easeInOut(duration: 0.15)) { moveRule(from: index, to: destination) }
                        }
                )
                .accessibilityHidden(true)
        }
        .background(Color.crossbelt.opacity(isSelected ? 0.15 : 0), in: shape)
        .overlay {
            if dropTarget == index {
                shape.strokeBorder(Color.crossbelt, lineWidth: 2).allowsHitTesting(false)
            }
        }
    }

    private func dropIndex(from index: Int, translation: CGFloat) -> Int {
        let rowsMoved = Int((translation / (ruleRowHeight + ruleRowSpacing)).rounded())
        return min(max(index + rowsMoved, 0), rules.count - 1)
    }

    private func moveRule(from: Int, to: Int) {
        guard rules.indices.contains(from), rules.indices.contains(to) else { return }
        var updated = rules
        let rule = updated.remove(at: from)
        updated.insert(rule, at: to)
        setRules(updated)
        selectedID = rule.id
    }

    private func ruleButton(_ title: String, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 12 * scale, height: 12 * scale)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(nil)
        .accessibilityLabel(L10n.text(title))
        .help(L10n.text(title))
        .disabled(!enabled)
    }

    private func ruleFields(_ rule: Binding<BatchRenameRule>) -> some View {
        VStack(alignment: .leading, spacing: 7 * scale) {
            picker("Operation", rule.operation)
            picker("Apply to", rule.target)

            switch rule.wrappedValue.operation {
            case .replace, .replaceRegex:
                let isRegex = rule.wrappedValue.operation == .replaceRegex
                field(isRegex ? "Regex Pattern" : "Find", rule.find, problem: patternProblem(for: rule.wrappedValue.id))
                field("Replace with", rule.text)
                Toggle(L10n.text("Case sensitive"), isOn: rule.caseSensitive)
            case .add:
                field("Text", rule.text)
                picker("Position", rule.position)
            case .changeCase:
                picker("Change Case", rule.letterCase)
            case .number:
                field("Name (empty keeps original)", rule.text)
                HStack(alignment: .top, spacing: 6 * scale) {
                    field("Start at", rule.start)
                    field("Step", rule.step)
                    field("Digits", rule.digits)
                }
                picker("Position", rule.position)
            case .date:
                HStack(alignment: .top, spacing: 8 * scale) {
                    picker("Date", rule.dateSource)
                    picker("Position", rule.position)
                }
                picker("Date Format", rule.dateFormat)
                if rule.wrappedValue.dateFormat == .custom {
                    field("Custom Format", rule.customDateFormat, problem: patternProblem(for: rule.wrappedValue.id))
                }
                insertionAffixes(rule)
            case .metadata:
                metadataPicker(rule)
                picker("Position", rule.position)
                insertionAffixes(rule)
            }
        }
    }

    private func metadataPicker(_ rule: Binding<BatchRenameRule>) -> some View {
        let selected = rule.wrappedValue.metadataField
        let isAvailable = metadataSources.contains { source in
            source.id == selected?.sourceID && source.fields.contains { $0.id == selected?.fieldID }
        }
        return labeledControl("Metadata") {
            Picker(L10n.text("Metadata"), selection: rule.metadataField) {
                Text(L10n.text("Choose a metadata field.")).tag(nil as BatchRenameRule.MetadataField?)
                if let selected, !isAvailable {
                    Text(L10n.text("Unavailable field")).tag(Optional(selected))
                }
                ForEach(metadataSources) { source in
                    Section(source.name) {
                        ForEach(source.fields) { field in
                            Text(field.name).tag(Optional(BatchRenameRule.MetadataField(sourceID: source.id, fieldID: field.id)))
                        }
                    }
                }
            }
            .neutralMenuStyle()
            .labelsHidden()
            .disabled(metadataSources.isEmpty)
        }
    }

    private func insertionAffixes(_ rule: Binding<BatchRenameRule>) -> some View {
        HStack(alignment: .top, spacing: 6 * scale) {
            field("Prefix", rule.datePrefix)
            field("Suffix", rule.dateSuffix)
        }
    }

    private func picker<Value>(_ title: String, _ value: Binding<Value>) -> some View
    where Value: CaseIterable & RawRepresentable & Hashable, Value.RawValue == String {
        labeledControl(title) {
            Picker(L10n.text(title), selection: value) {
                ForEach(Array(Value.allCases), id: \.self) { option in
                    Text(L10n.text(option.rawValue)).tag(option)
                }
            }
            .neutralMenuStyle()
            .labelsHidden()
        }
    }

    private func patternProblem(for ruleID: UUID) -> String? {
        guard invalidPattern?.ruleID == ruleID, displayedRequest == request else { return nil }
        return invalidPattern?.localizedDescription
    }

    private func field(_ title: String, _ text: Binding<String>, problem: String? = nil) -> some View {
        labeledControl(title) {
            TextField("", text: text)
                .textFieldStyle(PathsTextFieldStyle(scale: scale))
                .accessibilityLabel(L10n.text(title))
            if let problem {
                Text(problem)
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.red)
            }
        }
    }

    private func labeledControl<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 3 * scale) {
            Text(L10n.text(title))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            control()
        }
    }

    private var previewTable: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            HStack {
                Text(L10n.text("Preview")).fontWeight(.semibold)
                Spacer()
                Toggle(L10n.text("Only Changed"), isOn: $onlyChanged)
            }
            .padding(.leading, previewHorizontalInset + BatchRenamePreviewColumn.conflict.minimumWidth * scale)
            .padding(.trailing, previewHorizontalInset)
            .padding(.bottom, 8 * scale)
            GeometryReader { geometry in
                let viewport = geometry.size.width / scale
                let widths = BatchRenamePreviewColumn.widths(
                    measured: result?.columnWidths ?? [:], manual: manualColumnWidths, available: viewport
                )
                let tableWidth = max(viewport, widths.values.reduce(0, +)) * scale
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            Color.clear.frame(width: BatchRenamePreviewColumn.conflict.minimumWidth * scale, height: 0)
                            ForEach(BatchRenamePreviewColumn.nameColumns, id: \.self) { column in
                                BatchRenamePreviewHeader(
                                    column: column, width: widths[column, default: column.minimumWidth], scale: scale,
                                    manualWidth: Binding(
                                        get: { manualColumnWidths[column] },
                                        set: { manualColumnWidths[column] = $0 }
                                    )
                                )
                            }
                            Spacer(minLength: 0)
                        }
                        Divider()
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach((onlyChanged ? result?.changedOrConflictingRows : result?.rows) ?? []) { row in
                                    previewRow(row, widths: widths)
                                    Divider()
                                }
                            }
                        }
                    }
                    .frame(width: tableWidth, height: geometry.size.height, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func previewRow(_ row: BatchRenamePreview.Row, widths: [BatchRenamePreviewColumn: CGFloat]) -> some View {
        HStack(spacing: 0) {
            Group {
                if let problem = row.problem {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11 * scale))
                        .foregroundStyle(.red)
                        .accessibilityLabel(problem)
                } else {
                    Color.clear.frame(height: 0)
                }
            }
            .frame(width: BatchRenamePreviewColumn.conflict.minimumWidth * scale)
            previewCell(.original, widths: widths) {
                highlightedName(row, proposed: false).truncationMode(.middle).help(FileReference(row.url).displayPath)
            }
            previewCell(.proposed, widths: widths) {
                highlightedName(row, proposed: true).truncationMode(.middle).help(row.name)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6 * scale)
        .overlay(alignment: .leading) {
            if let problem = row.problem {
                BatchRenameConflictHelp(message: problem)
                    .frame(width: BatchRenamePreviewColumn.conflict.minimumWidth * scale)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func previewCell<Content: View>(_ column: BatchRenamePreviewColumn, widths: [BatchRenamePreviewColumn: CGFloat],
                                            @ViewBuilder content: () -> Content) -> some View {
        content()
            .lineLimit(1)
            .padding(.horizontal, previewHorizontalInset)
            .frame(width: widths[column, default: column.minimumWidth] * scale, alignment: .leading)
    }

    private func highlightedName(_ row: BatchRenamePreview.Row, proposed: Bool) -> Text {
        let name = proposed ? row.name : row.original
        guard row.changed else { return Text(name).foregroundStyle(.secondary) }
        let prefix = zip(row.original, row.name).prefix(while: { $0 == $1 }).count
        let suffix = zip(row.original.dropFirst(prefix).reversed(), row.name.dropFirst(prefix).reversed())
            .prefix(while: { $0 == $1 }).count
        var changed = AttributedString(String(name.dropFirst(prefix).dropLast(suffix)))
        if proposed {
            changed.font = .system(size: 13 * scale, weight: .semibold)
            changed.foregroundColor = Color.crossbelt
        } else {
            changed.strikethroughStyle = .single
            changed.foregroundColor = .secondary
        }
        return Text(AttributedString(String(name.prefix(prefix))) + changed + AttributedString(String(name.suffix(suffix))))
    }
}

private struct BatchRenameConflictHelp: NSViewRepresentable {
    let message: String

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        if view.toolTip != message { view.toolTip = message }
    }
}

private struct BatchRenamePreviewHeader: View {
    let column: BatchRenamePreviewColumn
    let width: CGFloat
    let scale: CGFloat
    @Binding var manualWidth: CGFloat?
    @State private var initialWidth: CGFloat?

    var body: some View {
        Text(column.title)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .padding(.horizontal, BatchRenamePreviewColumn.cellInset * scale)
            .frame(width: width * scale, height: 24 * scale, alignment: .leading)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: 1, height: 14 * scale)
                    .frame(width: 10 * scale, height: 24 * scale)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        (inside ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if initialWidth == nil { initialWidth = width }
                            let resized = (initialWidth ?? width) + value.translation.width / scale
                            manualWidth = max(column.minimumWidth, resized)
                        }
                        .onEnded { _ in initialWidth = nil })
                    .onTapGesture(count: 2) { manualWidth = nil }
                    .help(L10n.text("Drag to resize. Double-click to fit."))
            }
    }
}
