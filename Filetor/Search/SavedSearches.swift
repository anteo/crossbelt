import AppKit
import SwiftUI
import Observation
import UniformTypeIdentifiers

nonisolated struct FileSearchFeatures: OptionSet, Sendable {
    let rawValue: Int

    static let name = Self(rawValue: 1 << 0)
    static let subfolders = Self(rawValue: 1 << 1)
    static let kind = Self(rawValue: 1 << 2)
    static let extensions = Self(rawValue: 1 << 3)
    static let size = Self(rawValue: 1 << 4)
    static let modified = Self(rawValue: 1 << 5)
    static let contents = Self(rawValue: 1 << 6)
    static let tags = Self(rawValue: 1 << 7)
    static let wholeMac = Self(rawValue: 1 << 8)
    static let sort = Self(rawValue: 1 << 9)
    static let savedSearches = Self(rawValue: 1 << 10)
    static let metadata = Self(rawValue: 1 << 11)

    static let listing: Self = [.name, .subfolders, .kind, .extensions, .size, .modified]
    static let indexed: Self = [.listing, .contents, .tags, .wholeMac, .sort, .savedSearches, .metadata]
}

/// File groups offered in a saved search. Design and Documents are lists of extensions, the others use Spotlight types.
nonisolated enum SearchGroup {
    static let all: [(key: String, title: String)] = [
        ("images", L10n.text("Images")), ("design", L10n.text("Design")), ("pdf", "PDF"),
        ("documents", L10n.text("Documents")), ("video", L10n.text("Video")),
        ("files", L10n.text("Files")), ("folders", L10n.text("Folders")),
    ]
    static let designExtensions = ["psd", "psb", "ai", "eps", "svg", "fig", "sketch", "indd", "xd"]
    static let documentExtensions = ["doc", "docx", "pages", "txt", "rtf", "odt", "xls", "xlsx", "numbers", "csv",
                                     "ppt", "pptx", "key", "md"]
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "webp"]

    static func extensionClauses(_ list: [String]) -> String {
        list.map { "kMDItemFSName == \"*.\(SavedSearch.escape($0))\"c" }.joined(separator: " || ")
    }

    static func clause(_ key: String) -> String? {
        switch key {
        case "images": return "kMDItemContentTypeTree == \"public.image\"c"
        case "pdf": return "kMDItemContentType == \"com.adobe.pdf\"c"
        case "video": return "kMDItemContentTypeTree == \"public.movie\"c"
        case "files": return "kMDItemContentTypeTree != \"public.directory\"c"
        case "folders": return "kMDItemContentType == \"public.folder\"c"
        case "design": return extensionClauses(designExtensions)
        case "documents": return extensionClauses(documentExtensions)
        default: return nil
        }
    }

    static func matches(_ key: String, item: FileItem, fileExtension ext: String) -> Bool {
        if key == "folders" { return item.isDirectory && !item.isPackage }
        guard !item.isDirectory else { return false }
        switch key {
        case "files": return true
        case "images": return UTType(filenameExtension: ext)?.conforms(to: .image) == true
        case "pdf": return UTType(filenameExtension: ext)?.conforms(to: .pdf) == true
        case "video": return UTType(filenameExtension: ext)?.conforms(to: .movie) == true
        case "design": return designExtensions.contains(ext)
        case "documents": return documentExtensions.contains(ext)
        default: return false
        }
    }
}

/// File search conditions. The name and ID also let the same query be kept in the sidebar.
nonisolated struct SearchSort: Codable, Hashable, Sendable {
    let column: String
    var ascending: Bool
}

nonisolated struct SavedSearch: Codable, Identifiable, Hashable {
    static let folderResultLimit = 5000

    var id = UUID()
    var name = ""
    /// An absolute scope for an active or recorded query.
    var folder = ""
    /// Text from the search field. By default it is matched against the file name.
    var nameContains = ""
    var searchContents: Bool?
    var groups: [String] = []
    /// File extensions as typed, for example "psd, ai, svg".
    var extensions = ""
    /// Changed in the last N days; 0 means any time.
    var days = 0
    /// Saved searches created before multiselect stored a single tag.
    var tag: String?
    var tags: [String]?
    /// Saved folder searches include descendants unless explicitly limited to the folder.
    var recursive: Bool?
    var modifiedAfter: Date?
    var modifiedBefore: Date?
    var minBytes: Int64?
    var maxBytes: Int64?
    var usesCurrentFolder: Bool?
    var sort: SearchSort?
    var metadataConditions: [MetadataSearchCondition]?

    var metadataFilters: [MetadataSearchCondition] {
        get { metadataConditions ?? [] }
        set { metadataConditions = newValue.isEmpty ? nil : newValue }
    }

    var activeMetadataFilters: [MetadataSearchCondition] { metadataFilters.filter { !$0.isEmpty } }

    func validMetadataFilters(features: FileSearchFeatures, sources: [MetadataSourceDefinition]) -> Bool {
        let filters = activeMetadataFilters
        return filters.isEmpty || (features.contains(.metadata) && !searchesWholeMac
            && filters.allSatisfy { MetadataSearch.valid($0, sources: sources) })
    }

    var selectedTags: [String] {
        get { tags ?? [tag ?? ""].filter { !$0.isEmpty } }
        set {
            tag = nil
            tags = newValue.isEmpty ? nil : newValue
        }
    }

    var includesSubfolders: Bool { recursive ?? true }
    var searchesWholeMac: Bool { folder.isEmpty && usesCurrentFolder != true }

    func resolved(in directory: URL?) -> SavedSearch? {
        guard usesCurrentFolder == true else { return self }
        guard let directory, directory.isFileURL else { return nil }
        var query = self
        query.folder = directory.path
        query.usesCurrentFolder = nil
        return query
    }

    var textTerm: String { nameContains.trimmingCharacters(in: .whitespacesAndNewlines) }
    var matchesContents: Bool { searchContents == true && !textTerm.isEmpty }
    func scopeDescription(relativeTo directory: URL) -> String? {
        if searchesWholeMac { return L10n.text("This Mac") }
        if usesCurrentFolder == true { return includesSubfolders ? L10n.text("+ subfolders") : nil }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        if FileReference(url).sameLocation(as: directory) {
            return includesSubfolders ? L10n.text("+ subfolders") : nil
        }
        let name = folder == "/" ? "/" : url.lastPathComponent
        return includesSubfolders ? "\(name) + subfolders" : name
    }
    var hasFiltersBeyondName: Bool {
        matchesContents || !groups.isEmpty || !extensionList.isEmpty || days > 0 || !selectedTags.isEmpty
            || modifiedAfter != nil || modifiedBefore != nil || minBytes != nil || maxBytes != nil || !activeMetadataFilters.isEmpty
    }

    var extensionList: [String] {
        extensions.split(whereSeparator: { ", ;".contains($0) })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() }
            .filter { !$0.isEmpty }
    }

    var isEmpty: Bool {
        textTerm.isEmpty && !hasFiltersBeyondName
    }

    func using(_ features: FileSearchFeatures) -> Self {
        var query = self
        if !features.contains(.name) { query.nameContains = "" }
        if !features.contains(.subfolders) { query.recursive = false }
        if !features.contains(.kind) { query.groups = [] }
        if !features.contains(.extensions) { query.extensions = "" }
        if !features.contains(.size) { query.minBytes = nil; query.maxBytes = nil }
        if !features.contains(.modified) {
            query.days = 0
            query.modifiedAfter = nil
            query.modifiedBefore = nil
        }
        if !features.contains(.contents) { query.searchContents = nil }
        if !features.contains(.tags) { query.selectedTags = [] }
        if !features.contains(.sort) { query.sort = nil }
        query.metadataFilters = activeMetadataFilters
        return query
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "*", with: "\\*")
            .replacingOccurrences(of: "?", with: "\\?")
    }

    /// Spotlight query text. `tagAliases` are the names the chosen tags can have on disk.
    func query(tagAliases: [String]) -> String {
        var parts: [String] = []
        let term = textTerm
        if !term.isEmpty {
            let attribute = matchesContents ? "kMDItemTextContent" : "kMDItemFSName"
            parts.append("\(attribute) == \"*\(Self.escape(term))*\"cd")
        }
        var kinds = groups.compactMap { SearchGroup.clause($0) }
        if !extensionList.isEmpty { kinds.append(SearchGroup.extensionClauses(extensionList)) }
        if !kinds.isEmpty { parts.append("(" + kinds.joined(separator: " || ") + ")") }
        if days > 0 { parts.append("kMDItemFSContentChangeDate >= $time.today(-\(days))") }
        if let modifiedAfter { parts.append("kMDItemFSContentChangeDate >= $time.iso(\(modifiedAfter.ISO8601Format()))") }
        if let modifiedBefore { parts.append("kMDItemFSContentChangeDate < $time.iso(\(modifiedBefore.ISO8601Format()))") }
        if let minBytes { parts.append("kMDItemFSSize >= \(minBytes)") }
        if let maxBytes { parts.append("kMDItemFSSize <= \(maxBytes)") }
        if !tagAliases.isEmpty {
            parts.append("(" + tagAliases.map { "kMDItemUserTags == \"\(Self.escape($0))\"c" }.joined(separator: " || ") + ")")
        }
        return parts.map { "(\($0))" }.joined(separator: " && ")
    }

    static func contains(_ term: String, in text: String) -> Bool {
        term.isEmpty || text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    var chips: [String] {
        var result: [String] = []
        if !textTerm.isEmpty { result.append("\(matchesContents ? L10n.text("Contents") : L10n.text("Name")): \(textTerm)") }
        for group in SearchGroup.all where groups.contains(group.key) { result.append(group.title) }
        let extensions = extensionList.map { ".\($0)" }
        if !extensions.isEmpty { result.append(extensions.joined(separator: ", ")) }
        if days > 0 { result.append(days == 365 ? L10n.text("Past year") : L10n.format("Last %@ days", "\(days)")) }
        if let modifiedAfter { result.append(L10n.format("From %@", "\(modifiedAfter.formatted(date: .numeric, time: .omitted))")) }
        if let modifiedBefore {
            let lastDay = modifiedBefore.addingTimeInterval(-1)
            result.append(L10n.format("To %@", "\(lastDay.formatted(date: .numeric, time: .omitted))"))
        }
        if let minBytes { result.append(L10n.format("Min %@", "\(ByteCountFormatter.string(fromByteCount: minBytes, countStyle: .file))")) }
        if let maxBytes { result.append(L10n.format("Max %@", "\(ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file))")) }
        result.append(contentsOf: selectedTags.map { L10n.format("Tag: %@", "\($0)") })
        result.append(contentsOf: metadataChips(symbolic: true))
        return result
    }

    /// Name used when the user leaves the name empty.
    var suggestedName: String {
        var bits: [String] = []
        let n = textTerm
        if !n.isEmpty { bits.append(n) }
        for g in SearchGroup.all where groups.contains(g.key) { bits.append(g.title) }
        bits.append(contentsOf: extensionList)
        if days > 0 { bits.append(days == 365 ? L10n.text("1 year") : L10n.count("%lld days", days)) }
        bits.append(contentsOf: selectedTags)
        bits.append(contentsOf: metadataChips(symbolic: false))
        return bits.isEmpty ? L10n.text("Saved Search") : bits.joined(separator: ", ")
    }

    private func metadataChips(symbolic: Bool) -> [String] {
        MetadataConditionGroup.group(activeMetadataFilters).map { group in
            group.conditions.map { $0.chip(symbolic: symbolic) }.joined(separator: " · ")
        }
    }
}

extension SavedSearch {
    nonisolated func listedResults(in root: URL, using fileSystems: FileSystems, showHidden: Bool) -> AsyncStream<FileSearchBatch> {
        AsyncStream { continuation in
            let worker = Task.detached(priority: .userInitiated) {
                defer { continuation.finish() }
                guard !isEmpty else { return }
                let matcher = FileSearchMatcher(self)
                var batch: [FileItem] = []
                var unreadableFolders: [FileItem] = []
                var folders = 0
                var found = 0
                var nextBatch = ContinuousClock.now
                func publish(force: Bool = false, error: String? = nil) {
                    guard !Task.isCancelled, force || ContinuousClock.now >= nextBatch else { return }
                    continuation.yield(FileSearchBatch(items: batch, folders: folders, error: error,
                                                       unreadableFolders: unreadableFolders))
                    batch.removeAll(keepingCapacity: true)
                    unreadableFolders.removeAll(keepingCapacity: true)
                    nextBatch = ContinuousClock.now + .milliseconds(150)
                }
                do {
                    try await fileSystems.walkDirectory(root, recursive: includesSubfolders, hidden: showHidden, onUnreadableDirectory: { error in
                        var item = FileItem(reference: FileReference(error.directory), isDirectory: true)
                        if let separator = error.relativePath.lastIndex(of: "/") {
                            item.folder = String(error.relativePath[..<separator])
                        }
                        item.folderReadError = error.reason
                        unreadableFolders.append(item)
                        publish()
                    }) { relativeFolder, items in
                        folders += 1
                        for var item in items {
                            try Task.checkCancellation()
                            guard matcher.matches(item) else { continue }
                            item.folder = relativeFolder
                            batch.append(item)
                            found += 1
                            if found >= Self.folderResultLimit { break }
                        }
                        publish()
                        return found < Self.folderResultLimit
                    }
                    publish(force: true)
                } catch {
                    publish(force: true, error: error.localizedDescription)
                }
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }

    @MainActor func results(showHidden: Bool, metadata: MetadataSearch? = nil) -> AsyncStream<FileSearchBatch> {
        let tagNames = selectedTags.flatMap { TagStore.shared.aliases(of: $0) }
        return AsyncStream { continuation in
            let worker = Task.detached(priority: .userInitiated) {
                defer { continuation.finish() }
                guard !isEmpty, usesCurrentFolder != true else { return }
                guard activeMetadataFilters.isEmpty || metadata != nil else {
                    continuation.yield(FileSearchBatch(items: [], folders: 0,
                                                       error: L10n.text("A metadata condition is incomplete or its field is unavailable.")))
                    return
                }
                if folder.isEmpty {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    let urls = await SpotlightSearch.run(query(tagAliases: tagNames), onlyIn: "")
                    guard !Task.isCancelled else { return }
                    continuation.yield(FileSearchBatch(items: urls.compactMap { url in
                        if !showHidden, (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true { return nil }
                        var item = FileItem(url: url)
                        item.folder = url.deletingLastPathComponent().path
                        return item
                    }, folders: 0))
                } else {
                    let indexedPaths: Set<String>
                    if matchesContents {
                        let urls = await SpotlightSearch.run(query(tagAliases: tagNames), onlyIn: folder, limit: .max)
                        guard !Task.isCancelled else { return }
                        indexedPaths = Set(urls.map { $0.standardizedFileURL.path })
                    } else {
                        indexedPaths = []
                    }
                    await scan(showHidden: showHidden, tagNames: tagNames, indexedPaths: indexedPaths,
                               metadata: metadata, into: continuation)
                }
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }

    nonisolated private func scan(
        showHidden: Bool, tagNames: [String], indexedPaths: Set<String>,
        metadata: MetadataSearch?,
        into continuation: AsyncStream<FileSearchBatch>.Continuation
    ) async {
        let root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        let prefix = root.path == "/" ? "/" : root.path + "/"
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includesSubfolders { options.insert(.skipsSubdirectoryDescendants) }
        if !showHidden { options.insert(.skipsHiddenFiles) }
        let keys = matchesContents ? FileItem.keys + PlainTextSearch.resourceKeys : FileItem.keys
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: options) else { return }
        let matcher = FileSearchMatcher(self, tagNames: tagNames)
        let contentTerm = matchesContents ? textTerm : ""
        let ranksBySize = sort == SearchSort(column: "size", ascending: false)
        var batch: [FileItem] = []
        var candidates: [FileItem] = []
        var folders = 0
        var found = 0
        let clock = ContinuousClock()
        var nextBatch = clock.now + .milliseconds(150)
        func publish() {
            guard !Task.isCancelled, clock.now >= nextBatch else { return }
            continuation.yield(FileSearchBatch(items: ranksBySize ? [] : batch, folders: folders))
            if !ranksBySize { batch.removeAll(keepingCapacity: true) }
            nextBatch = clock.now + .milliseconds(150)
        }
        func appendMatch(_ item: FileItem) -> Bool {
            batch.append(item)
            found += 1
            if ranksBySize, batch.count == Self.folderResultLimit * 2 { Self.keepLargestFiles(&batch) }
            publish()
            return ranksBySize || found < Self.folderResultLimit
        }
        while !Task.isCancelled, ranksBySize || found < Self.folderResultLimit, let url = entries.nextObject() as? URL {
            var item = FileItem(url: url)
            if item.isDirectory { folders += 1 }
            if matcher.matches(item), contentTerm.isEmpty || (!item.isDirectory && (
                indexedPaths.contains(url.standardizedFileURL.path) || PlainTextSearch.matches(item, term: contentTerm)
            )) {
                let parent = url.deletingLastPathComponent().path
                if parent.hasPrefix(prefix) { item.folder = String(parent.dropFirst(prefix.count)) }
                if let metadata {
                    if !item.isDirectory, !item.isLink { candidates.append(item) }
                    if candidates.count >= 32 {
                        await metadata.scan(candidates, emit: appendMatch)
                        candidates.removeAll(keepingCapacity: true)
                    }
                } else {
                    _ = appendMatch(item)
                }
            }
            publish()
        }
        if !Task.isCancelled, let metadata { await metadata.scan(candidates, emit: appendMatch) }
        guard !Task.isCancelled else { return }
        if ranksBySize { Self.keepLargestFiles(&batch) }
        continuation.yield(FileSearchBatch(items: batch, folders: folders))
    }

    /// Limit memory use while ranking across the entire folder.
    nonisolated private static func keepLargestFiles(_ files: inout [FileItem]) {
        guard files.count > folderResultLimit else { return }
        files.sort { $0.size > $1.size }
        files.removeLast(files.count - folderResultLimit)
    }
}

nonisolated struct FileSearchBatch: Sendable {
    let items: [FileItem]
    let folders: Int
    var error: String? = nil
    var unreadableFolders: [FileItem] = []

    func append(to results: inout [FileItem]) {
        guard !unreadableFolders.isEmpty else {
            results.append(contentsOf: items)
            return
        }
        let unreadable = Set(unreadableFolders.map(\.url))
        results.removeAll { unreadable.contains($0.url) }
        results.append(contentsOf: items.filter { !unreadable.contains($0.url) })
        results.append(contentsOf: unreadableFolders)
    }
}

nonisolated struct FileSearchMatcher {
    private let search: SavedSearch
    private let nameTerm: String
    private let extensions: Set<String>
    private let tagNames: [String]
    private let earliest: Date?

    init(_ search: SavedSearch, tagNames: [String] = []) {
        self.search = search
        nameTerm = search.matchesContents ? "" : search.textTerm
        extensions = Set(search.extensionList)
        self.tagNames = tagNames.isEmpty ? search.selectedTags : tagNames
        let calendar = Calendar.current
        let relative = search.days > 0 ? calendar.date(byAdding: .day, value: -search.days, to: calendar.startOfDay(for: .now)) : nil
        earliest = [relative, search.modifiedAfter].compactMap { $0 }.max()
    }

    func matches(_ item: FileItem) -> Bool {
        guard SavedSearch.contains(nameTerm, in: item.name) else { return false }
        if (earliest != nil || search.modifiedBefore != nil), item.modified == .distantPast { return false }
        if let earliest, item.modified < earliest { return false }
        if let latest = search.modifiedBefore, item.modified >= latest { return false }
        if let min = search.minBytes, item.isDirectory || !item.hasKnownSize || item.size < min { return false }
        if let max = search.maxBytes, item.isDirectory || !item.hasKnownSize || item.size > max { return false }
        if !tagNames.isEmpty, !item.tags.contains(where: { tag in tagNames.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }) {
            return false
        }
        guard !extensions.isEmpty || !search.groups.isEmpty else { return true }
        let ext = item.url.pathExtension.lowercased()
        return (!item.isDirectory && extensions.contains(ext))
            || search.groups.contains { SearchGroup.matches($0, item: item, fileExtension: ext) }
    }
}

/// Reads text in folder searches even when Spotlight has no match for the file.
nonisolated private enum PlainTextSearch {
    static let resourceKeys: [URLResourceKey] = [.isRegularFileKey, .contentTypeKey]

    static func matches(_ item: FileItem, term: String) -> Bool {
        guard !item.isLink, !Task.isCancelled,
              let values = try? item.url.resourceValues(forKeys: Set(resourceKeys)),
              values.isRegularFile == true,
              values.contentType?.conforms(to: .text) == true || item.url.pathExtension.isEmpty,
              let file = try? FileHandle(forReadingFrom: item.url) else { return false }
        defer { try? file.close() }

        let overlap = max(8, term.utf8.count * 4)
        var buffer = Data()
        var encoding: TextEncoding?
        while !Task.isCancelled, let chunk = try? file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            if encoding == nil { encoding = TextEncoding.detect(in: chunk) }
            guard let encoding else { return false }
            buffer.append(chunk)
            if SavedSearch.contains(term, in: encoding.decode(buffer)) { return true }

            // Keep enough text for a match to cross a read boundary. Keep UTF-16 code units aligned.
            let consumed = max(0, buffer.count - overlap)
            buffer.removeFirst(consumed - consumed % 2)
        }
        return false
    }

    private enum TextEncoding {
        case utf8, utf16(littleEndian: Bool)

        static func detect(in bytes: Data) -> Self? {
            if bytes.starts(with: [0xFF, 0xFE]) { return .utf16(littleEndian: true) }
            if bytes.starts(with: [0xFE, 0xFF]) { return .utf16(littleEndian: false) }
            return bytes.contains(0) ? nil : .utf8
        }

        func decode(_ data: Data) -> String {
            switch self {
            case .utf8:
                return String(decoding: data, as: UTF8.self)
            case .utf16(let littleEndian):
                let units = data.withUnsafeBytes { bytes in
                    stride(from: 0, to: bytes.count - 1, by: 2).map { offset in
                        let first = UInt16(bytes[offset])
                        let second = UInt16(bytes[offset + 1])
                        return littleEndian ? first | (second << 8) : (first << 8) | second
                    }
                }
                return String(decoding: units, as: UTF16.self)
            }
        }
    }
}

/// Runs a Spotlight query with mdfind in the background.
enum SpotlightSearch {
    static func run(_ query: String, onlyIn folder: String, limit: Int = 3000) async -> [URL] {
        let execution = Execution()
        let worker = Task.detached(priority: .userInitiated) { search(query, folder, limit: limit, execution: execution) }
        return await withTaskCancellationHandler { await worker.value } onCancel: {
            worker.cancel()
            execution.cancel()
        }
    }

    nonisolated private static func search(_ query: String, _ folder: String, limit: Int, execution: Execution) -> [URL] {
        guard !Task.isCancelled else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-0"] + (folder.isEmpty ? [] : ["-onlyin", folder]) + [query]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        if !execution.register(process), process.isRunning { process.terminate() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard !Task.isCancelled else { return [] }
        return data.split(separator: 0).prefix(limit).compactMap { chunk in
            String(data: Data(chunk), encoding: .utf8).map { URL(fileURLWithPath: $0) }
        }
    }

    nonisolated private final class Execution: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var process: Process?

        func register(_ process: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else { return false }
            self.process = process
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let process = self.process
            lock.unlock()
            if let process, process.isRunning { process.terminate() }
        }
    }
}

@Observable
final class SavedSearchStore {
    static let shared = SavedSearchStore(defaults: .standard, shortcuts: .shared)
    private static let largeFilesAddedKey = "savedSearches.largeFilesAdded"

    private let defaults: UserDefaults
    private let shortcuts: ShortcutPreferences
    private let storage: VersionedDefaultsStore<SavedSearch>
    private(set) var items: [SavedSearch]

    init(defaults: UserDefaults, shortcuts: ShortcutPreferences) {
        self.defaults = defaults
        self.shortcuts = shortcuts
        let storage = VersionedDefaultsStore<SavedSearch>(defaults: defaults, key: "savedSearches.records")
        self.storage = storage
        items = storage.load(importing: "savedSearches.v1") { searches in
            searches.map { search in
                var migrated = search
                migrated.selectedTags = search.selectedTags
                return migrated
            }
        }
    }

    func addLargeFilesSearchOnce() {
        guard !defaults.bool(forKey: Self.largeFilesAddedKey) else { return }
        let search = SavedSearch(name: L10n.text("Large Files"), groups: ["files"], recursive: true,
                                 usesCurrentFolder: true, sort: SearchSort(column: "size", ascending: false))
        let alreadyAdded = items.contains { item in
            var candidate = search
            candidate.id = item.id
            return item == candidate
        }
        if !alreadyAdded, !persist(items + [search]) { return }
        defaults.set(true, forKey: Self.largeFilesAddedKey)
    }

    func item(_ id: UUID) -> SavedSearch? { items.first { $0.id == id } }

    func save(_ search: SavedSearch) {
        var updated = items
        if let i = updated.firstIndex(where: { $0.id == search.id }) {
            updated[i] = search
        } else {
            updated.append(search)
        }
        persist(updated)
    }

    func remove(_ id: UUID) {
        guard let search = item(id) else { return }
        guard persist(items.filter { $0.id != id }) else { return }
        shortcuts.set([], for: CommandCatalog.savedSearch(search))
    }

    @discardableResult
    private func persist(_ updated: [SavedSearch]) -> Bool {
        guard storage.save(updated) else { return false }
        items = updated
        return true
    }
}

// MARK: - Dialog

/// Places search controls at their natural width and wraps them to the next row.
private struct SearchControlFlow: Layout {
    var spacing: CGFloat

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[Int]] {
        var rows: [[Int]] = [[]]
        var x: CGFloat = 0
        for i in subviews.indices {
            let w = subviews[i].sizeThatFits(.unspecified).width
            if x > 0, x + w > width { rows.append([]); x = 0 }
            rows[rows.count - 1].append(i)
            x += w + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rs = rows(subviews, width: width)
        var height: CGFloat = 0
        var maxW: CGFloat = 0
        for r in rs {
            let hs = r.map { subviews[$0].sizeThatFits(.unspecified).height }
            height += (hs.max() ?? 0)
            maxW = max(maxW, r.map { subviews[$0].sizeThatFits(.unspecified).width }.reduce(0, +) + spacing * CGFloat(max(r.count - 1, 0)))
        }
        height += spacing * CGFloat(max(rs.count - 1, 0))
        return CGSize(width: proposal.width ?? maxW, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for r in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            let sizes = r.map { subviews[$0].sizeThatFits(.unspecified) }
            let rowHeight = sizes.map(\.height).max() ?? 0
            for (i, size) in zip(r, sizes) {
                let origin = CGPoint(x: x, y: y + (rowHeight - size.height) / 2)
                subviews[i].place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += rowHeight + spacing
        }
    }
}

/// Toggle button of the Kind row: accent text and border when on.
private struct ChipToggle: View {
    let title: String
    @Binding var isOn: Bool
    let scale: CGFloat

    var body: some View {
        Text(title)
            .foregroundStyle(isOn ? Color.filetor : Color.primary)
            .padding(.horizontal, 12 * scale)
            .padding(.vertical, 5 * scale)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isOn ? Color.filetor : Color.primary.opacity(0.18)))
            .contentShape(Rectangle())
            .onTapGesture { isOn.toggle() }
    }
}

struct SavedSearchSheet: View {
    let app: AppModel
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @State private var draft: SavedSearch
    @State private var count = ""

    init(app: AppModel, initial: SavedSearch) {
        self.app = app
        _draft = State(initialValue: initial)
    }

    private var s: CGFloat { UIScale.value(textSize) }
    private var isEditing: Bool { SavedSearchStore.shared.item(draft.id) != nil }
    private var sources: [MetadataSourceDefinition] { app.active.metadataSources.sources }
    private var previewQuery: SavedSearch? {
        guard draft.validMetadataFilters(features: .indexed, sources: sources),
              var query = draft.resolved(in: app.active.searchScopeDirectory) else { return nil }
        query.name = ""
        query.sort = nil
        return query
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? L10n.text("Edit Saved Search") : L10n.text("New Saved Search")).font(.system(size: 22 * s))

            SearchFilterRow(L10n.text("Name"), scale: s) {
                TextField(draft.suggestedName, text: $draft.name).textFieldStyle(PathsTextFieldStyle(scale: s))
            }
            SearchScopeFields(draft: $draft, scale: s)
            SearchFilterRow(draft.searchContents == true ? L10n.text("Contents contain") : L10n.text("Name contains"), scale: s) {
                TextField("", text: $draft.nameContains).textFieldStyle(PathsTextFieldStyle(scale: s))
            }
            SearchFilterFields(draft: $draft, s: s, sources: sources)

            Text(draft.isEmpty ? L10n.text("Set at least one condition.") : count)
                .font(.system(size: 12 * s)).foregroundStyle(.secondary)
                .padding(.leading, 122 * s)

            HStack(spacing: 12) {
                Spacer()
                Button(L10n.text("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Save")) {
                    var result = draft.using(.indexed)
                    let typed = result.name.trimmingCharacters(in: .whitespaces)
                    result.name = typed.isEmpty ? result.suggestedName : typed
                    SavedSearchStore.shared.save(result)
                    app.active.showSaved(result)
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(draft.isEmpty || previewQuery == nil)
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 560 * s)
        .task(id: previewQuery) {
            guard let query = previewQuery, !query.isEmpty else { count = ""; return }
            count = L10n.text("Searching…")
            try? await Task.sleep(for: .milliseconds(450))
            if Task.isCancelled { return }
            var matches = 0
            let root = URL(fileURLWithPath: query.folder.isEmpty ? "/" : query.folder, isDirectory: true)
            for await batch in app.active.fileSearch(query, in: root) {
                if Task.isCancelled { return }
                if let error = batch.error { count = error; return }
                matches += batch.items.count
            }
            if Task.isCancelled { return }
            let limit = query.folder.isEmpty ? 3000 : SavedSearch.folderResultLimit
            count = matches >= limit ? L10n.format("%@+ items found now", "\(limit)") : L10n.count("%lld items found now", matches)
        }
    }
}

private struct SearchFilterRow<Content: View>: View {
    let title: String
    let scale: CGFloat
    @ViewBuilder let content: () -> Content

    init(_ title: String, scale: CGFloat, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.scale = scale
        self.content = content
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(.secondary).frame(width: 110 * scale, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct SearchContentsToggle: View {
    @Binding var searchContents: Bool?

    var body: some View {
        Toggle(L10n.text("By contents"), isOn: Binding(
            get: { searchContents == true },
            set: { searchContents = $0 ? true : nil }
        ))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(L10n.text("Search by file contents"))
    }
}

private struct SearchScopeFields: View {
    @Binding var draft: SavedSearch
    let scale: CGFloat
    var features: FileSearchFeatures = .indexed

    var body: some View {
        SearchFilterRow(L10n.text("Search in"), scale: scale) {
            SearchControlFlow(spacing: 8 * scale) {
                Picker(L10n.text("Search in"), selection: Binding(
                    get: { draft.searchesWholeMac },
                    set: { wholeMac in
                        draft.folder = ""
                        draft.usesCurrentFolder = wholeMac ? nil : true
                    }
                )) {
                    Text(L10n.text("This Folder")).tag(false)
                    Text(L10n.text("This Mac")).tag(true)
                }
                .neutralMenuStyle()
                .labelsHidden()
                .fixedSize()
                .help(draft.folder.isEmpty ? L10n.text(draft.searchesWholeMac ? "This Mac" : "This Folder") : draft.folder)
                Toggle(L10n.text("Subfolders"), isOn: Binding(
                    get: { !draft.searchesWholeMac && draft.includesSubfolders },
                    set: { draft.recursive = $0 }
                ))
                .fixedSize(horizontal: true, vertical: false)
                .disabled(draft.searchesWholeMac)
                .accessibilityLabel(L10n.text("Include subfolders"))
                if features.contains(.contents) {
                    SearchContentsToggle(searchContents: $draft.searchContents)
                }
            }
        }
    }
}

private struct SearchFilterFields: View {
    private enum Extra: String, CaseIterable, Identifiable {
        case extensions, modified, size, tags

        var id: Self { self }
        var title: String {
            switch self {
            case .extensions: L10n.text("Extensions")
            case .modified: L10n.text("Modified")
            case .size: L10n.text("Size (MB)")
            case .tags: L10n.text("Tags")
            }
        }

        var feature: FileSearchFeatures {
            switch self {
            case .extensions: .extensions
            case .modified: .modified
            case .size: .size
            case .tags: .tags
            }
        }
    }

    @Binding var draft: SavedSearch
    let s: CGFloat
    var features: FileSearchFeatures = .indexed
    var sources: [MetadataSourceDefinition] = []
    @State private var added = Set<Extra>()

    private var sortControls: some View {
        let fields: [(id: String, title: String)] = [("name", L10n.text("Name")), ("folder", L10n.text("Folder"))]
            + FileTableView.Coordinator.optionalColumns
        return SearchFilterRow(L10n.text("Sort by"), scale: s) {
            HStack(spacing: 8 * s) {
                Picker(L10n.text("Sort by"), selection: Binding(
                    get: { draft.sort?.column ?? "" },
                    set: { column in
                        draft.sort = column.isEmpty ? nil : SearchSort(column: column, ascending: column != "size")
                    }
                )) {
                    Text(L10n.text("Pane Order")).tag("")
                    ForEach(fields, id: \.id) { field in Text(field.title).tag(field.id) }
                    if features.contains(.metadata) {
                        ForEach(sources) { source in
                            Section(source.name) {
                                ForEach(source.fields) { field in
                                    Text(field.name).tag(source.columnID(for: field))
                                }
                            }
                        }
                    }
                }
                .neutralMenuStyle()
                .labelsHidden()
                if draft.sort != nil {
                    Picker(L10n.text("Sort Direction"), selection: Binding(
                        get: { draft.sort?.ascending ?? true },
                        set: { draft.sort?.ascending = $0 }
                    )) {
                        Text(L10n.text("Ascending")).tag(true)
                        Text(L10n.text("Descending")).tag(false)
                    }
                    .neutralMenuStyle()
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
    }

    private func groupBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { draft.groups.contains(key) },
            set: { on in
                if on { if !draft.groups.contains(key) { draft.groups.append(key) } } else { draft.groups.removeAll { $0 == key } }
            })
    }

    private var tagChoices: [String] {
        let store = TagStore.shared
        let known = store.all.map(\.name)
        return known + draft.selectedTags.filter { name in
            !known.contains { store.matches($0, name) }
        }
    }

    private func tagBinding(_ name: String) -> Binding<Bool> {
        let store = TagStore.shared
        return Binding(
            get: { draft.selectedTags.contains { store.matches($0, name) } },
            set: { selected in
                var tags = draft.selectedTags
                tags.removeAll { store.matches($0, name) }
                if selected { tags.append(name) }
                draft.selectedTags = tags
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if features.contains(.sort) { sortControls }
            if features.contains(.kind) { kindFilter }
            ForEach(availableExtras.filter { added.contains($0) || hasValue($0) }) { extra in extraRow(extra) }
            ForEach(MetadataConditionGroup.group(draft.metadataFilters)) { metadataRow($0) }
            if !draft.activeMetadataFilters.isEmpty, !canAddMetadata {
                Text(L10n.text("Metadata filters are available for folder searches on mounted file systems."))
                    .foregroundStyle(.secondary)
            }
            if !availableExtras.isEmpty || canAddMetadata { addCondition }
        }
    }

    private var kindFilter: some View {
        let selected = SearchGroup.all.filter { draft.groups.contains($0.key) }.map(\.title)
        return SearchFilterRow(L10n.text("Kind"), scale: s) {
            Menu {
                ForEach(SearchGroup.all, id: \.key) { group in
                    Toggle(group.title, isOn: groupBinding(group.key))
                }
            } label: {
                Text(selected.isEmpty ? L10n.text("Any") : selected.joined(separator: ", ")).lineLimit(1)
            }
            .neutralMenuStyle()
            .accessibilityLabel(L10n.text("Kind"))
        }
    }

    private var availableExtras: [Extra] { Extra.allCases.filter { features.contains($0.feature) } }
    private var canAddMetadata: Bool { features.contains(.metadata) && !draft.searchesWholeMac }

    private func metadataRow(_ group: MetadataConditionGroup) -> some View {
        let source = sources.first { $0.id == group.id.sourceID }
        let fields = source.map { MetadataSearchField.options(in: $0).filter { $0.field.id == group.id.fieldID } } ?? []
        return SearchFilterRow(fields.first?.field.name ?? group.conditions.first?.label ?? "", scale: s) {
            HStack(spacing: 8 * s) {
                Group {
                    if let source, let field = fields.first {
                        switch field.kind {
                        case .text:
                            metadataText(field, source: source, group: group)
                        case .date:
                            SearchDatePeriodFields(title: field.field.name, s: s,
                                                   period: metadataPeriod(field, source: source, group: group))
                        case .integer, .decimal:
                            if field.field.type == .dimensions {
                                VStack(alignment: .leading, spacing: 6 * s) {
                                    ForEach(fields) { axis in
                                        HStack(spacing: 8 * s) {
                                            Text(L10n.text(axis.part == .width ? "Width (px)" : "Height (px)"))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 102 * s, alignment: .leading)
                                            metadataNumbers(axis, source: source, group: group)
                                        }
                                    }
                                }
                            } else {
                                metadataNumbers(field, source: source, group: group)
                            }
                        }
                    } else {
                        Text(L10n.text("Unavailable field")).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                removeButton { draft.metadataFilters.removeAll { $0.fieldKey == group.id } }
            }
        }
    }

    private func metadataText(_ field: MetadataSearchField, source: MetadataSourceDefinition,
                              group: MetadataConditionGroup) -> some View {
        let condition = Binding(
            get: { draft.metadataFilters.first { $0.fieldKey == group.id } ?? field.condition(in: source) },
            set: { updateMetadata(group.id, part: field.part, with: [$0], placeholder: field.condition(in: source)) }
        )
        return HStack(spacing: 8 * s) {
            Picker(L10n.text("Comparison"), selection: condition.comparison) {
                ForEach(field.comparisons, id: \.self) { Text($0.title).tag($0) }
            }
            .neutralMenuStyle()
            .labelsHidden()
            .fixedSize()
            TextField(L10n.text("Value"), text: condition.text)
                .textFieldStyle(PathsTextFieldStyle(scale: s))
                .accessibilityLabel(field.label)
        }
    }

    private func metadataNumbers(_ field: MetadataSearchField, source: MetadataSourceDefinition,
                                 group: MetadataConditionGroup) -> some View {
        let bounds = Binding(get: {
            MetadataConditionGroup(id: group.id, conditions: draft.metadataFilters.filter { $0.fieldKey == group.id })
                .bounds(for: field.part)
        }, set: {
            updateMetadata(group.id, part: field.part, with: field.conditions(in: source, bounds: $0),
                           placeholder: field.condition(in: source))
        })
        let minimum = L10n.text("Min")
        let maximum = L10n.text("Max")
        let unit = field.numericUnit
        return HStack(spacing: 8 * s) {
            TextField(minimum, text: bounds.lower)
                .accessibilityLabel(Text(L10n.format("Min %@", field.label)))
            rangeSeparator
            TextField(maximum, text: bounds.upper)
                .accessibilityLabel(Text(L10n.format("Max %@", field.label)))
            if let unit { Text(unit).foregroundStyle(.secondary) }
        }
        .textFieldStyle(PathsTextFieldStyle(scale: s))
    }

    private func metadataPeriod(_ field: MetadataSearchField, source: MetadataSourceDefinition,
                                group: MetadataConditionGroup) -> Binding<SearchDatePeriod> {
        Binding(get: {
            let clauses = draft.metadataFilters.filter { $0.fieldKey == group.id }
            let bounds = MetadataConditionGroup(id: group.id, conditions: clauses).bounds(for: field.part)
            let days = clauses.first { $0.comparison == .recentDays }.flatMap { Int($0.text) } ?? 0
            return SearchDatePeriod(days: days, from: MetadataSearchDate.date(bounds.lower),
                                    through: MetadataSearchDate.date(bounds.upper))
        }, set: { period in
            let clauses = period.days > 0
                ? [field.condition(in: source, comparison: .recentDays, value: String(period.days))]
                : field.conditions(in: source, bounds: .init(lower: period.from.map(MetadataSearchDate.string) ?? "",
                                                            upper: period.through.map(MetadataSearchDate.string) ?? ""))
            updateMetadata(group.id, part: field.part, with: clauses, placeholder: field.condition(in: source))
        })
    }

    private func updateMetadata(_ id: MetadataSearchCondition.FieldID, part: MetadataSearchCondition.Part,
                                with replacements: [MetadataSearchCondition], placeholder: MetadataSearchCondition) {
        var filters = draft.metadataFilters
        let position = filters.firstIndex { $0.fieldKey == id } ?? filters.endIndex
        filters.removeAll { $0.fieldKey == id && ($0.part == part || $0.isEmpty) }
        let preservesOtherPart = filters.contains { $0.fieldKey == id }
        filters.insert(contentsOf: replacements.isEmpty && !preservesOtherPart ? [placeholder] : replacements,
                       at: position)
        draft.metadataFilters = filters
    }

    private var addCondition: some View {
        Menu {
            ForEach(availableExtras) { extra in
                Button(extra.title) { added.insert(extra) }
                .disabled(added.contains(extra) || hasValue(extra))
            }
            if canAddMetadata {
                Section(L10n.text("Metadata")) {
                    ForEach(sources) { source in
                        let fields = MetadataSearchField.options(in: source).filter { $0.part != .height }
                        if !fields.isEmpty {
                            Menu(source.name) {
                                ForEach(fields) { field in
                                    let condition = field.condition(in: source)
                                    Button(field.field.name) { draft.metadataFilters.append(condition) }
                                        .disabled(draft.metadataFilters.contains { $0.fieldKey == condition.fieldKey })
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            Label(L10n.text("Add Condition"), systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func hasValue(_ extra: Extra) -> Bool {
        switch extra {
        case .extensions: !draft.extensionList.isEmpty
        case .modified: draft.days > 0 || draft.modifiedAfter != nil || draft.modifiedBefore != nil
        case .size: draft.minBytes != nil || draft.maxBytes != nil
        case .tags: !draft.selectedTags.isEmpty
        }
    }

    private func extraRow(_ extra: Extra) -> some View {
        SearchFilterRow(extra.title, scale: s) {
            HStack(spacing: 8 * s) {
                extraControl(extra).frame(maxWidth: .infinity, alignment: .leading)
                removeButton { remove(extra) }
            }
        }
    }

    @ViewBuilder private func extraControl(_ extra: Extra) -> some View {
        switch extra {
        case .extensions:
            TextField(L10n.text("psd, ai, svg"), text: $draft.extensions).textFieldStyle(PathsTextFieldStyle(scale: s))
        case .modified:
            SearchDatePeriodFields(title: extra.title, s: s, period: Binding(
                get: { SearchDatePeriod(days: draft.days, from: draft.modifiedAfter,
                                        through: draft.modifiedBefore?.addingTimeInterval(-1)) },
                set: { period in
                    let calendar = Calendar.current
                    draft.days = period.days
                    draft.modifiedAfter = period.from
                    draft.modifiedBefore = period.through.flatMap {
                        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0))
                    }
                }
            ))
        case .size:
            HStack(spacing: 8 * s) {
                SearchSizeField(title: L10n.text("Min"), scale: s, bytes: $draft.minBytes)
                rangeSeparator
                SearchSizeField(title: L10n.text("Max"), scale: s, bytes: $draft.maxBytes)
            }
        case .tags:
            SearchControlFlow(spacing: 6) {
                ForEach(tagChoices, id: \.self) { name in ChipToggle(title: name, isOn: tagBinding(name), scale: s) }
            }
        }
    }

    private func remove(_ extra: Extra) {
        added.remove(extra)
        switch extra {
        case .extensions: draft.extensions = ""
        case .modified:
            draft.days = 0
            draft.modifiedAfter = nil
            draft.modifiedBefore = nil
        case .size:
            draft.minBytes = nil
            draft.maxBytes = nil
        case .tags: draft.selectedTags = []
        }
    }

    private func removeButton(_ remove: @escaping () -> Void) -> some View {
        Button(action: remove) { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.text("Remove Condition"))
    }

    private var rangeSeparator: some View {
        Text("–").foregroundStyle(.secondary).accessibilityHidden(true)
    }
}

private struct SearchDatePeriod {
    var days = 0
    var from: Date?
    var through: Date?
}

private struct SearchDatePeriodFields: View {
    private enum PeriodBound {
        case from, through

        var title: String { self == .from ? L10n.text("From") : L10n.text("Through") }
    }

    let title: String
    let s: CGFloat
    @Binding var period: SearchDatePeriod
    @State private var showsPeriod = false
    @State private var editingBound: PeriodBound?

    var body: some View {
        let custom = showsPeriod || period.from != nil || period.through != nil
        HStack(spacing: 6 * s) {
            Picker(title, selection: Binding(
                get: { custom ? -1 : period.days },
                set: { choice in
                    showsPeriod = choice == -1
                    period = SearchDatePeriod(days: showsPeriod ? 0 : choice)
                    editingBound = nil
                }
            )) {
                Text(L10n.text("Any")).tag(0)
                Text(L10n.text("7 days")).tag(7)
                Text(L10n.text("30 days")).tag(30)
                Text(L10n.text("1 year")).tag(365)
                Text(L10n.text("Period")).tag(-1)
            }
            .neutralMenuStyle()
            .labelsHidden()
            .fixedSize()
            if custom {
                periodField(.from)
                Text("–").foregroundStyle(.secondary).accessibilityHidden(true)
                periodField(.through)
            }
        }
    }

    private func periodField(_ bound: PeriodBound) -> some View {
        let date = bound == .from ? period.from : period.through
        let formatted = date?.formatted(date: .numeric, time: .omitted)
        let shape = RoundedRectangle(cornerRadius: 7)
        return HStack(spacing: 0) {
            Button {
                editingBound = editingBound == bound ? nil : bound
            } label: {
                HStack(spacing: 4 * s) {
                    Text(formatted ?? bound.title)
                        .foregroundStyle(formatted == nil ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if formatted == nil {
                        Image(systemName: "calendar").foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 7 * s)
                .padding(.trailing, formatted == nil ? 10 * s : 0)
                .padding(.vertical, 6 * s)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(L10n.format("%@ date", "\(bound.title)")))
            .accessibilityValue(Text(formatted ?? L10n.text("Any date")))
            if date != nil {
                Button {
                    showsPeriod = true
                    if bound == .from { period.from = nil } else { period.through = nil }
                    if editingBound == bound { editingBound = nil }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 24 * s, height: 24 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(L10n.format("Clear %@ date", "\(bound.title.lowercased())")))
                .help(L10n.format("Clear %@ date", "\(bound.title.lowercased())"))
            }
        }
        .frame(maxWidth: .infinity)
        .background(shape.fill(Color(nsColor: .textBackgroundColor)))
        .overlay(shape.strokeBorder(Color.primary.opacity(editingBound == bound ? 0.38 : 0.18)).allowsHitTesting(false))
        .popover(isPresented: Binding(
            get: { editingBound == bound },
            set: { showing in
                if showing { editingBound = bound }
                else if editingBound == bound { editingBound = nil }
            }
        ), arrowEdge: .top) {
            dateEditor(bound, initialDate: date)
        }
    }

    private func dateEditor(_ bound: PeriodBound, initialDate: Date?) -> some View {
        let calendar = Calendar.current
        let minimum = bound == .through ? period.from.map { calendar.startOfDay(for: $0) } : nil
        let maximum = bound == .from ? period.through.map { calendar.startOfDay(for: $0) } : nil
        return SearchDateCalendar(
            title: L10n.format("%@ date", "\(bound.title)"),
            initialDate: calendar.startOfDay(for: initialDate ?? minimum ?? maximum ?? .now),
            minimum: minimum,
            maximum: maximum
        ) { date in
            let day = calendar.startOfDay(for: date)
            if bound == .from {
                period.from = day
            } else {
                period.through = day
            }
            editingBound = nil
        }
        .fixedSize()
        .padding(7 * s)
    }
}

private struct SearchDateCalendar: NSViewRepresentable {
    let title: String
    let initialDate: Date
    let minimum: Date?
    let maximum: Date?
    let choose: (Date) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(choose: choose) }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.isBezeled = false
        picker.isBordered = false
        picker.backgroundColor = .clear
        picker.drawsBackground = false
        picker.focusRingType = .none
        picker.cell?.focusRingType = .none
        picker.setAccessibilityLabel(title)
        picker.minDate = minimum
        picker.maxDate = maximum
        var date = initialDate
        if let minimum { date = max(date, minimum) }
        if let maximum { date = min(date, maximum) }
        picker.dateValue = date
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.chooseDate(_:))
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.choose = choose
        if picker.minDate != minimum { picker.minDate = minimum }
        if picker.maxDate != maximum { picker.maxDate = maximum }
    }

    final class Coordinator: NSObject {
        var choose: (Date) -> Void

        init(choose: @escaping (Date) -> Void) { self.choose = choose }

        @objc func chooseDate(_ picker: NSDatePicker) { choose(picker.dateValue) }
    }
}

private struct SearchSizeField: View {
    let title: String
    let scale: CGFloat
    @Binding var bytes: Int64?
    @State private var text: String

    init(title: String, scale: CGFloat, bytes: Binding<Int64?>) {
        self.title = title
        self.scale = scale
        _bytes = bytes
        _text = State(initialValue: bytes.wrappedValue.map { (Double($0) / 1_000_000).formatted(.number.grouping(.never)) } ?? "")
    }

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(PathsTextFieldStyle(scale: scale))
            .accessibilityLabel(Text(L10n.format("%@ file size in megabytes", "\(title)")))
            .onChange(of: text) { _, value in
                let normalized = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                guard !normalized.isEmpty else { bytes = nil; return }
                if let size = Double(normalized), size >= 0, size < Double(Int64.max) / 1_000_000 {
                    bytes = Int64(size * 1_000_000)
                }
            }
    }
}

struct SearchOptionsPopover: View {
    let app: AppModel
    let pane: PaneModel
    let scale: CGFloat
    let showsAI: Bool
    let close: () -> Void
    @State private var draft: SavedSearch
    @State private var historyVersion = 0

    init(app: AppModel, pane: PaneModel, scale: CGFloat, showsAI: Bool, close: @escaping () -> Void) {
        self.app = app
        self.pane = pane
        self.scale = scale
        self.showsAI = showsAI
        self.close = close
        _draft = State(initialValue: pane.displayedSearch ?? pane.currentSearch)
    }

    var body: some View {
        let _ = historyVersion
        let features = pane.searchFeatures
        let sources = pane.metadataSources.sources
        let validMetadata = draft.validMetadataFilters(features: features, sources: sources)
        let canSave = features.contains(.savedSearches)
        let suggestions = canSave ? SearchHistory.suggestions(includeAI: showsAI) : []
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Search Options")).font(.headline)
            if features.contains(.wholeMac) {
                SearchScopeFields(draft: $draft, scale: scale, features: features)
            } else if features.contains(.subfolders) {
                Toggle(L10n.text("Subfolders"), isOn: Binding(
                    get: { draft.includesSubfolders },
                    set: { draft.recursive = $0 }
                ))
            }
            SearchFilterFields(draft: $draft, s: scale, features: features, sources: sources)
                .id(draft.id)
            if let firstSuggestion = suggestions.first {
                Divider()
                VStack(alignment: .leading, spacing: 6 * scale) {
                    Text(L10n.text(firstSuggestion.isRecent ? "Recent Searches" : "Suggested Searches"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    SuggestionFlow(spacing: 6 * scale) {
                        ForEach(suggestions, id: \.self) { suggestion in
                            suggestionButton(suggestion)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            HStack {
                Button(L10n.text("Clear")) {
                    pane.clearSearch()
                    close()
                    app.focusContent(of: pane)
                }
                .buttonStyle(PathsButtonStyle(scale: scale))
                Spacer()
                if canSave {
                    Button(L10n.text("Save")) {
                        var query = draft.using(features)
                        query.id = UUID()
                        query.name = ""
                        if !query.searchesWholeMac {
                            query.folder = ""
                            query.usesCurrentFolder = true
                        }
                        close()
                        app.savedSearchDialog = query
                    }
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    .help(L10n.text("Create a saved search in the sidebar"))
                    .accessibilityLabel(L10n.text("Save Search to Sidebar"))
                    .disabled(draft.isEmpty || !validMetadata)
                }
                Button(L10n.text("Apply")) { apply(draft) }
                    .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!validMetadata)
            }
        }
        .font(.system(size: 13 * scale))
        .padding(16)
    }

    private func suggestionButton(_ suggestion: SearchHistory.Suggestion) -> some View {
        let isAI = suggestion.kind == .ai
        return Button {
            if let query = suggestion.query {
                apply(query, replaying: suggestion)
            } else if isAI {
                close()
                pane.askAI(suggestion.text)
            } else {
                apply(SavedSearch(folder: pane.browsingDirectory.path,
                                  nameContains: suggestion.text,
                                  recursive: pane.searchSubfolders), replaying: suggestion)
            }
        } label: {
            HStack(spacing: 4 * scale) {
                if isAI {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.filetor)
                        .accessibilityHidden(true)
                }
                Text(suggestion.text)
                    .lineLimit(1)
                    .frame(maxWidth: 250 * scale, alignment: .leading)
            }
        }
        .buttonStyle(PathsButtonStyle(scale: scale))
        .accessibilityLabel(Text(isAI ? L10n.format("AI Search: %@", "\(suggestion.text)") : suggestion.text))
        .help(suggestion.text)
        .contextMenu {
            if suggestion.isRecent {
                let command = CommandCatalog["removeSearchSuggestion"]
                Button(command.title) {
                    if command.perform(in: CommandContext(app: app, sourcePane: pane, searchSuggestion: suggestion)) {
                        historyVersion += 1
                    }
                }
            }
        }
    }

    private func apply(_ query: SavedSearch, replaying suggestion: SearchHistory.Suggestion? = nil) {
        let aiPrompt = suggestion?.kind == .ai ? suggestion?.text : nil
        pane.applySearch(query, aiPrompt: aiPrompt)
        if pane.searchFeatures.contains(.savedSearches) {
            SearchHistory.record(pane.currentSearch, kind: aiPrompt == nil ? .files : .ai, prompt: aiPrompt)
        }
        close()
        app.focusContent(of: pane)
    }
}
