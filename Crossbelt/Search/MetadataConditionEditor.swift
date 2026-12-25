import SwiftUI

struct MetadataConditionEditor: View {
    private typealias Comparison = MetadataSearchCondition.Comparison

    let source: MetadataSourceDefinition
    let fields: [MetadataSearchField]
    let scale: CGFloat
    @Binding var conditions: [MetadataSearchCondition]

    var body: some View {
        if let field = fields.first {
            let presence = presenceMode(for: field)
            switch field.kind {
            case .text:
                textEditor(field, presence: presence)
            case .date:
                SearchDatePeriodFields(title: field.field.name, s: scale, period: datePeriod(for: field),
                                       presence: presence)
            case .integer, .decimal:
                HStack(alignment: .top, spacing: 8 * scale) {
                    presencePicker(presence, valueTitle: L10n.text("Range"))
                    if presence.wrappedValue == nil {
                        if field.field.type == .dimensions {
                            VStack(alignment: .leading, spacing: 6 * scale) {
                                ForEach(fields) { axis in
                                    HStack(spacing: 8 * scale) {
                                        Text(L10n.text(axis.part == .width ? "Width (px)" : "Height (px)"))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 102 * scale, alignment: .leading)
                                        numberRange(axis)
                                    }
                                }
                            }
                        } else {
                            numberRange(field)
                        }
                    }
                }
            case .presence:
                presencePicker(presence)
            }
        }
    }

    private func presenceMode(for field: MetadataSearchField) -> Binding<Comparison?> {
        Binding(get: {
            conditions.first { $0.comparison.isPresenceCheck }?.comparison
        }, set: { mode in
            if let mode {
                conditions = [field.presenceCondition(in: source, comparison: mode)]
            } else if conditions.contains(where: { $0.comparison.isPresenceCheck }) {
                conditions = [field.condition(in: source)]
            }
        })
    }

    private func presencePicker(_ presence: Binding<Comparison?>, valueTitle: String? = nil) -> some View {
        Picker(L10n.text("Comparison"), selection: presence) {
            if let valueTitle {
                Text(valueTitle).tag(nil as Comparison?)
            } else if presence.wrappedValue == nil {
                Text(L10n.text("Choose a comparison.")).tag(nil as Comparison?)
            }
            ForEach(Comparison.presenceOptions, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
        .neutralMenuStyle()
        .labelsHidden()
        .fixedSize()
    }

    private func textEditor(_ field: MetadataSearchField, presence: Binding<Comparison?>) -> some View {
        let condition = Binding(get: {
            conditions.first ?? field.condition(in: source)
        }, set: { conditions = [$0] })
        let comparison = Binding(get: { condition.wrappedValue.comparison }, set: { mode in
            if mode.isPresenceCheck { presence.wrappedValue = mode }
            else { condition.wrappedValue.comparison = mode }
        })
        return HStack(spacing: 8 * scale) {
            Picker(L10n.text("Comparison"), selection: comparison) {
                ForEach(field.comparisons + Comparison.presenceOptions, id: \.self) { Text($0.title).tag($0) }
            }
            .neutralMenuStyle()
            .labelsHidden()
            .fixedSize()
            if !condition.wrappedValue.comparison.isPresenceCheck {
                TextField(L10n.text("Value"), text: condition.text)
                    .textFieldStyle(PathsTextFieldStyle(scale: scale))
                    .accessibilityLabel(field.label)
            }
        }
    }

    private func numberRange(_ field: MetadataSearchField) -> some View {
        let bounds = Binding(get: { group(for: field).bounds(for: field.part) }, set: {
            replace(field, with: field.conditions(in: source, bounds: $0))
        })
        return HStack(spacing: 8 * scale) {
            TextField(L10n.text("Min"), text: bounds.lower)
                .accessibilityLabel(Text(L10n.format("Min %@", field.label)))
            Text("–").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(L10n.text("Max"), text: bounds.upper)
                .accessibilityLabel(Text(L10n.format("Max %@", field.label)))
            if let unit = field.numericUnit { Text(unit).foregroundStyle(.secondary) }
        }
        .textFieldStyle(PathsTextFieldStyle(scale: scale))
    }

    private func datePeriod(for field: MetadataSearchField) -> Binding<SearchDatePeriod> {
        Binding(get: {
            let bounds = group(for: field).bounds(for: field.part)
            let days = conditions.first { $0.comparison == .recentDays }.flatMap { Int($0.text) } ?? 0
            return SearchDatePeriod(days: days, from: MetadataSearchDate.date(bounds.lower),
                                    through: MetadataSearchDate.date(bounds.upper))
        }, set: { period in
            let clauses = period.days > 0
                ? [field.condition(in: source, comparison: .recentDays, value: String(period.days))]
                : field.conditions(in: source, bounds: .init(lower: period.from.map(MetadataSearchDate.string) ?? "",
                                                            upper: period.through.map(MetadataSearchDate.string) ?? ""))
            replace(field, with: clauses)
        })
    }

    private func group(for field: MetadataSearchField) -> MetadataConditionGroup {
        .init(id: .init(sourceID: source.id, fieldID: field.field.id), conditions: conditions)
    }

    private func replace(_ field: MetadataSearchField, with replacements: [MetadataSearchCondition]) {
        var updated = conditions.filter { $0.part != field.part && !$0.isEmpty }
        updated.append(contentsOf: replacements)
        conditions = updated.isEmpty ? [field.condition(in: source)] : updated
    }
}
