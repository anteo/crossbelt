import CoreText
import Foundation

nonisolated enum BatchRenamePreviewColumn: String {
    case conflict = "Conflict"
    case original = "Original Name"
    case proposed = "New Name"

    static let nameColumns: [Self] = [.original, .proposed]
    static let cellInset: CGFloat = 8
    var title: String { L10n.text(rawValue) }
    var minimumWidth: CGFloat { self == .conflict ? 30 : 116 }

    static func widths(measured: [Self: CGFloat], manual: [Self: CGFloat], available: CGFloat) -> [Self: CGFloat] {
        var widths: [Self: CGFloat] = [.conflict: Self.conflict.minimumWidth]
        for column in nameColumns {
            widths[column] = max(column.minimumWidth, manual[column] ?? measured[column] ?? 0)
        }
        let flexible = nameColumns.filter { manual[$0] == nil }
        let extra = max(0, available - widths.values.reduce(0, +))
        for column in flexible { widths[column, default: 0] += extra / CGFloat(flexible.count) }
        return widths
    }

    struct Measurement {
        private let attributes: [NSAttributedString.Key: Any]

        init(emphasized: Bool = false) {
            let size: CGFloat = 13
            let font = CTFontCreateUIFontForLanguage(emphasized ? .emphasizedSystem : .system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            attributes = [NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font]
        }

        func width(of text: String) -> CGFloat {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            return ceil(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
    }
}
