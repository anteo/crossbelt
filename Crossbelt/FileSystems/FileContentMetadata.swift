import Foundation
import os

nonisolated enum FileMetadataField: String, CaseIterable, Codable, Hashable, Sendable {
    case captureDate = "Capture Date"
    case dimensions = "Dimensions"
    case cameraModel = "Camera Model"
    case title = "Track Title"
    case artist = "Artist"
    case album = "Album"
    case trackNumber = "Track Number"
    case duration = "Duration"

    var title: String { L10n.text(rawValue) }
    var columnID: String { "metadata." + rawValue }

    var scriptKey: String {
        switch self {
        case .captureDate: "captureDate"
        case .dimensions: "dimensions"
        case .cameraModel: "cameraModel"
        case .title: "title"
        case .artist: "artist"
        case .album: "album"
        case .trackNumber: "trackNumber"
        case .duration: "duration"
        }
    }
}

nonisolated enum MetadataValue: Equatable, Sendable {
    case text(String), integer(Int64), unsignedInteger(UInt64), decimal(Double), boolean(Bool)
    case date(String), localDateTime(String), dateTime(String)
    case duration(Int64), byteSize(Int64), dimensions(width: Int64, height: Int64)
    case enumeration(String), list([Self]), object([String: Self]), null
}

nonisolated struct FileMetadataValue: Equatable, Sendable {
    let value: MetadataValue
    let display: String
    let filename: String

    init(_ display: String, filename: String? = nil, value: MetadataValue? = nil) {
        self.value = value ?? .text(display)
        self.display = display
        self.filename = filename ?? display
    }
}

enum FileMetadataSortKey {
    case text(String), integer(Int64), decimal(Double), instant(Date), dimensions(Int64, Int64)

    init?(_ field: FileMetadataValue, type: MetadataSourceValueType) {
        guard field.value != .null, !field.display.isEmpty else { return nil }
        if type == .json {
            self = .text(field.display)
            return
        }
        switch field.value {
        case .integer(let value), .duration(let value), .byteSize(let value): self = .integer(value)
        case .decimal(let value): self = .decimal(value)
        case .boolean(let value): self = .integer(value ? 1 : 0)
        case .date(let value): self = .text(value)
        case .localDateTime(let value):
            guard let date = Self.instant(value + "Z") else { return nil }
            self = .instant(date)
        case .dateTime(let value):
            guard let date = Self.instant(value) else { return nil }
            self = .instant(date)
        case .dimensions(let width, let height): self = .dimensions(width, height)
        default: self = .text(field.display)
        }
    }

    func compare(to other: Self) -> ComparisonResult {
        switch (self, other) {
        case (.text(let lhs), .text(let rhs)): lhs.localizedStandardCompare(rhs)
        case (.integer(let lhs), .integer(let rhs)): Self.compare(lhs, rhs)
        case (.decimal(let lhs), .decimal(let rhs)): Self.compare(lhs, rhs)
        case (.instant(let lhs), .instant(let rhs)): Self.compare(lhs, rhs)
        case (.dimensions(let width, let height), .dimensions(let otherWidth, let otherHeight)):
            width == otherWidth ? Self.compare(height, otherHeight) : Self.compare(width, otherWidth)
        default: .orderedSame
        }
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    private static let dateFormatter = ISO8601DateFormatter()
    private static let fractionalDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func instant(_ text: String) -> Date? {
        let formatter = text.contains(".") ? fractionalDateFormatter : dateFormatter
        return formatter.date(from: text)
    }
}

typealias FileContentMetadata = [FileMetadataField: FileMetadataValue]

nonisolated enum BuiltInMetadataSource: CaseIterable, Hashable, Sendable {
    case photo, audio

    var fields: Set<FileMetadataField> {
        switch self {
        case .photo: [.captureDate, .dimensions, .cameraModel]
        case .audio: [.title, .artist, .album, .trackNumber, .duration]
        }
    }
}

nonisolated protocol FileMetadataProvider: FileSystemProvider {
    func metadataSource(at reference: FileReference) -> BuiltInMetadataSource?
    func readFileMetadata(at reference: FileReference, source: BuiltInMetadataSource) async -> FileContentMetadata?
}

nonisolated struct FileMetadataExtractor: Sendable {
    typealias Fields = [String: FileMetadataValue]
    typealias Results = [URL: Fields]
    typealias Update = (url: URL, fields: Fields)
    typealias ReadResult = (url: URL, fields: Fields?)

    enum ID: Hashable, Sendable {
        case native(root: URL, source: BuiltInMetadataSource)
        case script(UUID, revision: Int, helpers: String)
    }

    let id: ID
    // Omit failed reads. Nil fields mark a file outside the source's scope.
    let read: @Sendable ([FileItem], @Sendable (ReadResult) async -> Void) async -> Void
}

nonisolated enum FileMetadataPriority: Sendable {
    case visible, background
}

actor FileMetadataCache {
    nonisolated private struct Key: Hashable, Sendable {
        let source: FileMetadataExtractor.ID
        let url: URL
        let created: Date
        let modified: Date
        let size: Int64
        let providerVersion: String?

        init(_ item: FileItem, source: FileMetadataExtractor.ID) {
            self.source = source
            url = Self.standardURL(item.url)
            created = item.created
            modified = item.modified
            size = item.size
            providerVersion = item.providerVersion
        }

        static func standardURL(_ url: URL) -> URL { url.isFileURL ? url.standardizedFileURL : url }
    }

    private struct Request {
        let priority: FileMetadataPriority
        let output: AsyncStream<FileMetadataExtractor.Update>.Continuation
        let activity: AsyncStream<Void>.Continuation?
        var waiting: [Key: [URL]]
        var deferredStart: Task<Void, Never>?
        var reading = false
    }

    private struct InFlight {
        let batchID: UUID
        var requests: Set<UUID>
    }

    private struct PendingBatch: Sendable {
        let id: UUID
        let files: [(key: Key, item: FileItem)]
        let extractor: FileMetadataExtractor
    }

    private struct ActiveBatch {
        let keys: [Key]
        let task: Task<Void, Never>
    }

    nonisolated private enum CachedResult: Sendable {
        case fields(FileMetadataExtractor.Fields)
        case skipped

        var fields: FileMetadataExtractor.Fields? {
            if case .fields(let fields) = self { return fields }
            return nil
        }
    }

    nonisolated private struct Storage: Sendable {
        private struct Entry: Sendable {
            let result: CachedResult
            var older: Key?
            var newer: Key?
        }

        private var entries: [Key: Entry] = [:]
        private var oldest: Key?
        private var newest: Key?

        mutating func access(_ key: Key) -> CachedResult? {
            guard let entry = entries[key] else { return nil }
            if key != newest {
                remove(key)
                append(key, result: entry.result)
            }
            return entry.result
        }

        mutating func insert(_ result: CachedResult, for key: Key) {
            remove(key)
            if entries.count >= 2_048, let oldest { remove(oldest) }
            append(key, result: result)
        }

        mutating func invalidate(paths: Set<URL>) {
            for key in entries.keys.filter({ paths.contains($0.url) }) { remove(key) }
        }

        private mutating func append(_ key: Key, result: CachedResult) {
            entries[key] = Entry(result: result, older: newest)
            if let newest { entries[newest]?.newer = key }
            else { oldest = key }
            newest = key
        }

        private mutating func remove(_ key: Key) {
            guard let entry = entries.removeValue(forKey: key) else { return }
            if let older = entry.older { entries[older]?.newer = entry.newer }
            else { oldest = entry.newer }
            if let newer = entry.newer { entries[newer]?.older = entry.older }
            else { newest = entry.older }
        }
    }

    private let cached = OSAllocatedUnfairLock(initialState: Storage())
    private var inFlight: [Key: InFlight] = [:]
    private var requests: [UUID: Request] = [:]
    private var pending: [PendingBatch] = []
    private var active: [UUID: ActiveBatch] = [:]

    nonisolated func readyFields(for item: FileItem, source: FileMetadataExtractor.ID) -> FileMetadataExtractor.Fields? {
        let key = Key(item, source: source)
        return cached.withLock { $0.access(key).map { $0.fields ?? [:] } }
    }

    func invalidate(_ urls: Set<URL>) {
        let paths = Set(urls.map(Key.standardURL))
        cached.withLock { $0.invalidate(paths: paths) }
        for key in inFlight.keys.filter({ paths.contains($0.url) }) {
            if let flight = inFlight.removeValue(forKey: key) { deliver(nil, for: key, to: flight.requests) }
        }
        for id in requests.keys.filter({ requests[$0]?.deferredStart != nil }) {
            let keys = requests[id]?.waiting.keys.filter { paths.contains($0.url) } ?? []
            for key in keys { deliver(nil, for: key, to: [id]) }
        }
    }

    func metadata(for items: [FileItem], using extractor: FileMetadataExtractor,
                  priority: FileMetadataPriority) async -> FileMetadataExtractor.Results {
        var results: FileMetadataExtractor.Results = [:]
        for await update in updates(for: items, using: extractor, priority: priority) {
            results[update.url] = update.fields
        }
        return Task.isCancelled ? [:] : results
    }

    /// Activity yields once when the request starts or joins a running batch, then finishes with the request.
    func updates(for items: [FileItem], using extractor: FileMetadataExtractor,
                 priority: FileMetadataPriority, debounceMisses: Bool = false,
                 cancelUnsharedReads: Bool = false,
                 activity: AsyncStream<Void>.Continuation? = nil) -> AsyncStream<FileMetadataExtractor.Update> {
        let (stream, output) = AsyncStream<FileMetadataExtractor.Update>.makeStream()
        guard !Task.isCancelled else {
            output.finish()
            activity?.finish()
            return stream
        }
        let requestID = UUID()
        var waiting: [Key: [URL]] = [:]
        var missing: [(key: Key, item: FileItem)] = []
        var seen = Set<URL>()
        for item in items where seen.insert(item.url).inserted {
            let key = Key(item, source: extractor.id)
            if let result = cached.withLock({ $0.access(key) }) {
                if let fields = result.fields { output.yield((item.url, fields)) }
                continue
            }
            if waiting[key] == nil {
                if inFlight[key] != nil {
                    inFlight[key]?.requests.insert(requestID)
                } else {
                    missing.append((key, item))
                }
            }
            waiting[key, default: []].append(item.url)
        }
        guard !waiting.isEmpty else {
            output.finish()
            activity?.finish()
            return stream
        }
        output.onTermination = { [weak self] termination in
            if case .cancelled = termination { Task { await self?.cancel(requestID, cancelUnsharedReads: cancelUnsharedReads) } }
        }
        requests[requestID] = Request(priority: priority, output: output, activity: activity, waiting: waiting)
        if activity != nil, waiting.keys.contains(where: { key in
            guard let flight = inFlight[key] else { return false }
            return active[flight.batchID] != nil
        }) {
            announceReading(to: requestID)
        }
        if debounceMisses, !missing.isEmpty {
            let candidates = missing
            requests[requestID]?.deferredStart = Task {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                startDeferredReads(candidates, using: extractor, requestID: requestID)
            }
        } else {
            enqueue(missing, using: extractor, requestID: requestID)
        }
        startPending()
        return stream
    }

    private func startDeferredReads(_ candidates: [(key: Key, item: FileItem)], using extractor: FileMetadataExtractor,
                                    requestID: UUID) {
        requests[requestID]?.deferredStart = nil
        let missing = candidates.filter { key, _ in
            guard requests[requestID]?.waiting[key] != nil else { return false }
            if let result = cached.withLock({ $0.access(key) }) {
                deliver(result.fields, for: key, to: [requestID])
                return false
            }
            if let flight = inFlight[key] {
                inFlight[key]?.requests.insert(requestID)
                if active[flight.batchID] != nil { announceReading(to: requestID) }
                return false
            }
            return true
        }
        enqueue(missing, using: extractor, requestID: requestID)
        startPending()
    }

    private func enqueue(_ missing: [(key: Key, item: FileItem)], using extractor: FileMetadataExtractor, requestID: UUID) {
        let batchSize = 16
        for start in stride(from: 0, to: missing.count, by: batchSize) {
            let files = Array(missing[start..<min(start + batchSize, missing.count)])
            let id = UUID()
            for (key, _) in files { inFlight[key] = InFlight(batchID: id, requests: [requestID]) }
            pending.append(PendingBatch(id: id, files: files, extractor: extractor))
        }
    }

    private func cancel(_ requestID: UUID, cancelUnsharedReads: Bool) {
        guard let request = requests.removeValue(forKey: requestID) else { return }
        request.activity?.finish()
        request.deferredStart?.cancel()
        let batches = cancelUnsharedReads ? Set(request.waiting.keys.compactMap { inFlight[$0]?.batchID }) : []
        for key in request.waiting.keys { inFlight[key]?.requests.remove(requestID) }
        pending = pending.filter { batch in
            var needed = false
            for (key, _) in batch.files {
                guard let flight = inFlight[key], flight.batchID == batch.id else { continue }
                if flight.requests.isEmpty { inFlight[key] = nil }
                else { needed = true }
            }
            return needed
        }
        guard cancelUnsharedReads else { return }
        for id in batches {
            guard let batch = active[id] else { continue }
            let remaining = batch.keys.filter { inFlight[$0]?.batchID == id }
            guard remaining.allSatisfy({ inFlight[$0]?.requests.isEmpty == true }) else { continue }
            for key in remaining { inFlight[key] = nil }
            batch.task.cancel()
        }
    }

    private func startPending() {
        while active.count < 4, !pending.isEmpty {
            let visible = pending.firstIndex { batch in
                batch.files.contains { key, _ in
                    guard let flight = inFlight[key], flight.batchID == batch.id else { return false }
                    return flight.requests.contains { requests[$0]?.priority == .visible }
                }
            }
            // Leave room for a newly visible row while background batches are reading.
            guard visible != nil || active.count < 3 else { return }
            let batch = pending.remove(at: visible ?? pending.startIndex)
            let files = batch.files.filter { inFlight[$0.key]?.batchID == batch.id }
            guard !files.isEmpty else { continue }
            let keys = files.map(\.key)
            let keysByURL = Dictionary(grouping: keys, by: \.url)
            let task = Task.detached(priority: .utility) {
                await batch.extractor.read(files.map(\.item)) { update in
                    let keys = keysByURL[Key.standardURL(update.url)] ?? []
                    await self.publish(update.fields, for: keys, batchID: batch.id)
                }
                await self.finish(keys, batchID: batch.id)
            }
            active[batch.id] = ActiveBatch(keys: keys, task: task)
            for id in Set(keys.flatMap { inFlight[$0]?.requests ?? [] }) { announceReading(to: id) }
        }
    }

    private func announceReading(to id: UUID) {
        guard let request = requests[id], let activity = request.activity, !request.reading else { return }
        requests[id]?.reading = true
        activity.yield(())
    }

    private func publish(_ fields: FileMetadataExtractor.Fields?, for keys: [Key], batchID: UUID) {
        let result = fields.map(CachedResult.fields) ?? .skipped
        for key in keys {
            guard let flight = inFlight[key], flight.batchID == batchID else { continue }
            inFlight[key] = nil
            cached.withLock { $0.insert(result, for: key) }
            deliver(fields, for: key, to: flight.requests)
        }
    }

    private func finish(_ keys: [Key], batchID: UUID) {
        for key in keys {
            guard let flight = inFlight[key], flight.batchID == batchID else { continue }
            inFlight[key] = nil
            deliver(nil, for: key, to: flight.requests)
        }
        active[batchID] = nil
        startPending()
    }

    private func deliver(_ fields: FileMetadataExtractor.Fields?, for key: Key, to recipients: Set<UUID>) {
        for id in recipients {
            guard let urls = requests[id]?.waiting.removeValue(forKey: key) else { continue }
            if let fields {
                for url in urls { requests[id]?.output.yield((url, fields)) }
            }
            if requests[id]?.waiting.isEmpty == true, let request = requests.removeValue(forKey: id) {
                request.deferredStart?.cancel()
                request.activity?.finish()
                request.output.finish()
            }
        }
    }
}
