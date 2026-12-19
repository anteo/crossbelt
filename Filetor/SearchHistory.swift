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

    private static let visiblePerKind = 4
    private static let historyLimit = 50
    private static let examples = [L10n.text("VectorCraft and Illustrator files from last week"), L10n.text("PDFs from last week"),
                                   L10n.text("Photos from last week"), L10n.text("Zip files from this month")]

    static func suggestions(includeAI: Bool) -> [Suggestion] {
        let kinds: [Kind] = includeAI ? [.files, .ai] : [.files]
        let recent = kinds.flatMap { kind -> [(suggestion: Suggestion, last: Date)] in
            load(kind).prefix(visiblePerKind).map { entry in
                (Suggestion(text: entry.text, kind: kind, isRecent: true, query: entry.query), entry.last)
            }
        }
        var result = recent.sorted { $0.last > $1.last }.map { $0.suggestion }
        if includeAI, result.isEmpty, UserDefaults.standard.data(forKey: Kind.ai.storageKey) == nil {
            result = examples.prefix(visiblePerKind).map {
                Suggestion(text: $0, kind: .ai, isRecent: false, query: nil)
            }
        }
        return result
    }

    private static func load(_ kind: Kind) -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: kind.storageKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        var seen = Set<String>()
        return entries.sorted { $0.last > $1.last }.filter { entry in
            guard kind == .ai || entry.query?.textTerm.isEmpty != true else { return false }
            return seen.insert(entry.text.lowercased()).inserted
        }
    }

    private static func save(_ entries: [Entry], kind: Kind) {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: kind.storageKey)
        }
    }

    static func record(_ query: SavedSearch, kind: Kind, prompt: String? = nil) {
        let text = (kind == .ai ? prompt ?? "" : query.textTerm).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !query.isEmpty else { return }
        var entries = load(kind).filter { $0.text.caseInsensitiveCompare(text) != .orderedSame }
        entries.insert(Entry(text: text, last: .now, query: query), at: 0)
        save(Array(entries.prefix(historyLimit)), kind: kind)
    }

    static func remove(_ suggestion: Suggestion) {
        let entries = load(suggestion.kind).filter {
            $0.text.caseInsensitiveCompare(suggestion.text) != .orderedSame
        }
        save(entries, kind: suggestion.kind)
    }
}

/// Places items left to right and wraps them to the next row when the width runs out.
struct SuggestionFlow: Layout {
    var spacing: CGFloat

    private func place(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var points: [CGPoint] = []
        var rowStart = 0
        func centerRow() {
            for index in rowStart..<points.count {
                points[index].y += (rowHeight - sizes[index].height) / 2
            }
        }

        for size in sizes {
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
        return (points, CGSize(width: maxX, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = place(subviews, width: bounds.width)
        for (view, point) in zip(subviews, result.points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), anchor: .topLeading, proposal: .unspecified)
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
            .background(Color.filetor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(Color.filetor)
    }
}
