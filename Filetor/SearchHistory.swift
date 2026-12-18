import SwiftUI

/// Remembers the searches asked through the AI, on this Mac only.
enum SearchHistory {
    private struct Entry: Codable {
        var text: String
        var count: Int
        var last: Date
    }

    private static let key = "aiSearchHistory"
    private static let examples = ["VectorCraft and Illustrator files from last week", "PDFs from last week",
                                   "Photos from last week", "Zip files from this month"]

    static var suggestions: [String] {
        let recent = frequent(examples.count)
        return Array((recent + examples.filter { example in
            !recent.contains { $0.caseInsensitiveCompare(example) == .orderedSame }
        }).prefix(examples.count))
    }

    private static func load() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    static func record(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var entries = load()
        if let index = entries.firstIndex(where: { $0.text.caseInsensitiveCompare(clean) == .orderedSame }) {
            entries[index].count += 1
            entries[index].text = clean
            entries[index].last = Date()
        } else {
            entries.append(Entry(text: clean, count: 1, last: Date()))
        }
        if entries.count > 50 {
            entries.sort { ($0.count, $0.last) > ($1.count, $1.last) }
            entries = Array(entries.prefix(50))
        }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func remove(_ text: String) {
        let entries = load().filter { $0.text.caseInsensitiveCompare(text) != .orderedSame }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// The most used searches, only those asked at least twice.
    static func frequent(_ limit: Int) -> [String] {
        load()
            .filter { $0.count >= 2 }
            .sorted { ($0.count, $0.last) > ($1.count, $1.last) }
            .prefix(limit)
            .map(\.text)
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
    let scale: CGFloat

    var body: some View {
        Text(text)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 3 * scale)
            .background(Color.filetor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(Color.filetor)
    }
}
