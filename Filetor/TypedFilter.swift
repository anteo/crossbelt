import Foundation
import UniformTypeIdentifiers

/// Filters typed into the search field, such as `ext:pdf size:>10mb`. No AI involved.
/// Several filters apply together. Words without a filter key still match the name.
nonisolated struct TypedFilter: Sendable {
    static let keys = ["ext:", "kind:", "size:", "date:"]

    private var name = ""
    private var extensions: [String] = []
    private var kinds: [String] = []
    private var larger: [Int64] = []
    private var smaller: [Int64] = []
    private var after: [Date] = []
    /// A value that means nothing (kind:xyz): the list stays empty instead of pretending to filter.
    private var impossible = false

    /// Nil when the text has no filter key, so it is an ordinary search.
    init?(_ text: String) {
        var words: [String] = []
        var found = false
        for word in text.split(separator: " ").map(String.init) {
            let lower = word.lowercased()
            guard let key = Self.keys.first(where: { lower.hasPrefix($0) }) else { words.append(word); continue }
            found = true
            let value = String(lower.dropFirst(key.count))
            // Still being typed.
            if value.isEmpty { continue }
            switch key {
            case "ext:":
                extensions += value.split(separator: ",").map { String($0.drop(while: { $0 == "." })) }
            case "kind:":
                if let kind = ["image", "video", "audio", "folder"].first(where: { $0.hasPrefix(value) || $0 + "s" == value }) {
                    kinds.append(kind)
                } else {
                    impossible = true
                }
            case "size:":
                addSize(value)
            default:
                addDate(value)
            }
        }
        guard found else { return nil }
        name = words.joined(separator: " ")
    }

    /// The character ranges of the filter keys, to colour them in the field.
    static func keyRanges(in text: String) -> [NSRange] {
        let string = text as NSString
        var ranges: [NSRange] = []
        var start = 0
        for word in text.components(separatedBy: " ") {
            let lower = word.lowercased()
            if let key = keys.first(where: { lower.hasPrefix($0) }), start + key.utf16.count <= string.length {
                ranges.append(NSRange(location: start, length: key.utf16.count))
            }
            start += word.utf16.count + 1
        }
        return ranges
    }

    /// `>10mb` or `<500kb`. Without a unit the number means megabytes. Units are decimal, as in Finder.
    private mutating func addSize(_ value: String) {
        guard let sign = value.first, sign == ">" || sign == "<" else { return }
        var rest = value.dropFirst()
        if rest.first == "=" { rest = rest.dropFirst() }
        let digits = rest.prefix { $0.isNumber || $0 == "." || $0 == "," }
        guard let number = Double(digits.replacingOccurrences(of: ",", with: ".")) else { return }
        let factor: Double
        switch rest.dropFirst(digits.count) {
        case "b": factor = 1
        case "k", "kb": factor = 1_000
        case "g", "gb": factor = 1_000_000_000
        case "", "m", "mb": factor = 1_000_000
        default: return
        }
        let bytes = Int64(min(number * factor, 1e18))
        if sign == ">" { larger.append(bytes) } else { smaller.append(bytes) }
    }

    /// Modified today, or in the last week, month or year.
    private mutating func addDate(_ value: String) {
        let calendar = Calendar.current
        let now = Date()
        guard let period = ["today", "week", "month", "year"].first(where: { $0.hasPrefix(value) }) else {
            impossible = true
            return
        }
        let start: Date?
        switch period {
        case "today": start = calendar.startOfDay(for: now)
        case "week": start = calendar.date(byAdding: .day, value: -7, to: now)
        case "month": start = calendar.date(byAdding: .month, value: -1, to: now)
        default: start = calendar.date(byAdding: .year, value: -1, to: now)
        }
        if let start { after.append(start) }
    }

    func matches(name file: String, isDirectory: Bool, isPackage: Bool, size: Int64, modified: Date) -> Bool {
        if impossible { return false }
        if !name.isEmpty && !file.localizedCaseInsensitiveContains(name) { return false }
        let isFolder = isDirectory && !isPackage
        let ext = (file as NSString).pathExtension.lowercased()
        if !extensions.isEmpty && (isFolder || !extensions.contains(ext)) { return false }
        for kind in kinds {
            if kind == "folder" {
                if !isFolder { return false }
                continue
            }
            let wanted: UTType = kind == "image" ? .image : kind == "video" ? .movie : .audio
            if isFolder || UTType(filenameExtension: ext)?.conforms(to: wanted) != true { return false }
        }
        // Folders and packages have no size of their own.
        if (!larger.isEmpty || !smaller.isEmpty) && isDirectory { return false }
        if larger.contains(where: { size <= $0 }) || smaller.contains(where: { size >= $0 }) { return false }
        if after.contains(where: { modified < $0 }) { return false }
        return true
    }
}
