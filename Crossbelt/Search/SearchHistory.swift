import SwiftUI

/// Remembers recent search queries on this Mac.
enum SearchHistory {
    enum Kind: Hashable {
        case files, ai

        var storageKey: String {
            switch self {
            case .files: "fileSearchHistory"
            case .ai: "aiSearchHistory"
            }
        }
    }

    struct Suggestion: Hashable {
        let text: String
        let kind: Kind
        let isRecent: Bool
        let query: SavedSearch?
    }

    private struct Entry: Codable {
        var text: String
        var last: Date
        var query: SavedSearch?
    }

    private enum Identity: Hashable {
        case text(String)
        case query(SavedSearch)

        private static let ignoredID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

        init(text: String, kind: Kind, query: SavedSearch?) {
            guard kind == .files, var query else {
                self = .text(text.lowercased())
                return
            }
            query.id = Self.ignoredID
            query.name = ""
            query.nameContains = query.textTerm.lowercased()
            query.searchContents = query.matchesContents ? true : nil
            query.groups = Set(query.groups).sorted()
            query.extensions = Set(query.extensionList).sorted().joined(separator: ",")
            query.selectedTags = Set(query.selectedTags).sorted()
            query.recursive = query.includesSubfolders
            query.usesCurrentFolder = query.usesCurrentFolder == true ? true : nil
            query.metadataFilters = query.activeMetadataFilters.map {
                MetadataSearchCondition(id: Self.ignoredID, sourceID: $0.sourceID, fieldID: $0.fieldID,
                                        part: $0.part, label: "", comparison: $0.comparison, text: $0.text)
            }.sorted {
                ($0.sourceID.uuidString, $0.fieldID.uuidString, $0.part.rawValue, $0.comparison.rawValue, $0.text)
                    < ($1.sourceID.uuidString, $1.fieldID.uuidString, $1.part.rawValue, $1.comparison.rawValue, $1.text)
            }
            self = .query(query)
        }
    }

    private static let visiblePerKind = 4
    private static let historyLimit = 50
    private static let examples = [L10n.text("VectorCraft and Illustrator files from last week"), L10n.text("PDFs from last week"),
                                   L10n.text("Photos from last week"), L10n.text("Zip files from this month")]

    static func suggestions(includeAI: Bool, defaults: UserDefaults = .standard) -> [Suggestion] {
        let kinds: [Kind] = includeAI ? [.files, .ai] : [.files]
        let recent = kinds.flatMap { kind -> [(suggestion: Suggestion, last: Date)] in
            load(kind, from: defaults).prefix(visiblePerKind).map { entry in
                let title = kind == .files ? entry.query?.suggestedName ?? entry.text : entry.text
                return (Suggestion(text: title, kind: kind, isRecent: true, query: entry.query), entry.last)
            }
        }
        var result = recent.sorted { $0.last > $1.last }.map { $0.suggestion }
        if includeAI, result.isEmpty, defaults.data(forKey: Kind.ai.storageKey) == nil {
            result = examples.prefix(visiblePerKind).map {
                Suggestion(text: $0, kind: .ai, isRecent: false, query: nil)
            }
        }
        return result
    }

    private static func load(_ kind: Kind, from defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: kind.storageKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        var seen = Set<Identity>()
        return entries.sorted { $0.last > $1.last }.filter { entry in
            guard kind == .ai || entry.query?.isEmpty != true else { return false }
            return seen.insert(Identity(text: entry.text, kind: kind, query: entry.query)).inserted
        }
    }

    private static func save(_ entries: [Entry], kind: Kind, in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: kind.storageKey)
        }
    }

    static func record(_ query: SavedSearch, kind: Kind, prompt: String? = nil, defaults: UserDefaults = .standard) {
        guard !query.isEmpty else { return }
        let text: String
        if kind == .ai { text = (prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        else { text = query.suggestedName }
        guard !text.isEmpty else { return }
        let identity = Identity(text: text, kind: kind, query: query)
        var entries = load(kind, from: defaults).filter {
            Identity(text: $0.text, kind: kind, query: $0.query) != identity
        }
        entries.insert(Entry(text: text, last: .now, query: query), at: 0)
        save(Array(entries.prefix(historyLimit)), kind: kind, in: defaults)
    }

    static func remove(_ suggestion: Suggestion, defaults: UserDefaults = .standard) {
        let kind = suggestion.kind
        let identity = Identity(text: suggestion.text, kind: kind, query: suggestion.query)
        let entries = load(kind, from: defaults).filter {
            Identity(text: $0.text, kind: kind, query: $0.query) != identity
        }
        save(entries, kind: kind, in: defaults)
    }
}

/// Places items left to right and wraps them to the next row when the width runs out.
struct SuggestionFlow: Layout {
    var spacing: CGFloat
    var minimumItemsPerRow: Int? = nil

    private func place(_ subviews: Subviews, width: CGFloat)
        -> (points: [CGPoint], proposals: [ProposedViewSize], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        let itemLimit = minimumItemsPerRow.flatMap { count -> CGFloat? in
            guard width.isFinite, count > 0 else { return nil }
            return max(0, ((width - CGFloat(count - 1) * spacing) / CGFloat(count)).rounded(.down))
        }
        let measurements = subviews.map { view -> (size: CGSize, proposal: ProposedViewSize) in
            let ideal = view.sizeThatFits(.unspecified)
            guard let itemLimit, ideal.width > itemLimit else { return (ideal, .unspecified) }
            let proposal = ProposedViewSize(width: itemLimit, height: nil)
            return (view.sizeThatFits(proposal), proposal)
        }
        var points: [CGPoint] = []
        var rowStart = 0
        func centerRow() {
            for index in rowStart..<points.count {
                points[index].y += (rowHeight - measurements[index].size.height) / 2
            }
        }

        for (size, _) in measurements {
            if x > 0, x + size.width > width {
                centerRow()
                rowStart = points.count
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        centerRow()
        let layoutWidth = itemLimit == nil ? maxX : width
        return (points, measurements.map { $0.proposal }, CGSize(width: layoutWidth, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = place(subviews, width: bounds.width)
        for ((view, point), itemProposal) in zip(zip(subviews, result.points), result.proposals) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                       anchor: .topLeading, proposal: itemProposal)
        }
    }
}

/// One active search filter. Always on one line, with softly rounded corners.
struct SearchChip: View {
    let text: String
    let height: CGFloat

    var body: some View {
        Text(text)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: height)
            .background(Color.crossbelt.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(Color.crossbelt)
    }
}
