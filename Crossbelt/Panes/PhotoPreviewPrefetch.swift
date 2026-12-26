import Darwin
import Foundation
import UniformTypeIdentifiers

/// Shares a single background reader between Gallery View and the Quick Look panel.
@MainActor
final class PhotoPreviewPrefetch {
    static let shared = PhotoPreviewPrefetch()

    nonisolated struct Photo: Hashable, Sendable {
        let url: URL
        let size: Int64
        let modified: Date
        let created: Date

        init?(_ item: FileItem) {
            guard item.url.isFileURL, !item.isDirectory, !item.isLink, item.hasKnownSize, item.size > 0,
                  UTType(filenameExtension: item.url.pathExtension)?.conforms(to: .image) == true else { return nil }
            url = item.url
            size = item.size
            modified = item.modified
            created = item.created
        }
    }

    struct Plan: Hashable {
        let current: Photo
        let neighbors: [Photo]

        init?(current: FileItem, in items: [FileItem]) {
            guard let photo = Photo(current), let index = items.firstIndex(where: { $0.url == current.url }) else { return nil }
            self.current = photo
            neighbors = (1...3).flatMap { [index + $0, index - $0] }.compactMap { position in
                items.indices.contains(position) ? Photo(items[position]) : nil
            }
        }
    }

    enum Use: Sendable { case gallery, quickLook }
    typealias NetworkVolume = @Sendable (URL) async -> URL?

    /// A preview can keep an evicted copy open. Charge its bytes until the preview releases it.
    private struct Entry {
        weak var retained: LocalFileWorkspace.ExportedCopy?
        var cached: LocalFileWorkspace.ExportedCopy?

        init(_ copy: LocalFileWorkspace.ExportedCopy) {
            retained = copy
            cached = copy
        }
    }

    private let workspace: LocalFileWorkspace
    private let byteLimit: Int64
    private let delay: Duration
    private let networkVolume: NetworkVolume
    private var entries: [Photo: Entry] = [:]
    private var lru: [Photo] = []
    private var warmed: [Photo: ContinuousClock.Instant] = [:]
    private var inFlight: Task<Void, Never>?

    init(workspace: LocalFileWorkspace = .shared, byteLimit: Int64 = 384 * 1024 * 1024,
         delay: Duration = .milliseconds(200), networkVolume: @escaping NetworkVolume = PhotoPreviewPrefetch.mountedNetworkVolume) {
        self.workspace = workspace
        self.byteLimit = byteLimit
        self.delay = delay
        self.networkVolume = networkVolume
    }

    func cachedCopy(for item: FileItem) -> LocalFileWorkspace.ExportedCopy? {
        guard let photo = Photo(item), let copy = entries[photo]?.retained else { return nil }
        if entries[photo]?.cached != nil {
            lru.removeAll { $0 == photo }
            lru.append(photo)
        }
        return copy
    }

    func prefetch(_ plan: Plan, for use: Use) async {
        guard !plan.neighbors.isEmpty else { return }
        do { try await Task.sleep(for: delay) } catch { return }
        guard let volume = await networkVolume(plan.current.url) else { return }
        for photo in plan.neighbors where photo.size <= byteLimit {
            while let pending = inFlight, !Task.isCancelled {
                await pending.value
            }
            guard !Task.isCancelled else { return }
            if use == .gallery {
                if entries[photo]?.retained != nil { continue }
            } else if let lastRead = warmed[photo], lastRead.duration(to: .now) < .seconds(20) {
                continue
            }

            let job = Task {
                defer { inFlight = nil }
                guard await networkVolume(photo.url) == volume, !Task.isCancelled else { return }
                if use == .gallery, !makeRoom(for: photo.size) { return }
                do {
                    let copy = try await Self.read(photo, savingIn: use == .gallery ? workspace : nil)
                    try Task.checkCancellation()
                    if let copy {
                        entries[photo] = Entry(copy)
                        lru.append(photo)
                    }
                    warmed = warmed.filter { $0.value.duration(to: .now) < .seconds(20) }
                    warmed[photo] = .now
                } catch {
                    // Speculative reads are optional. Quick Look still loads the original on demand.
                }
            }
            inFlight = job
            await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        }
    }

    private func makeRoom(for size: Int64) -> Bool {
        entries = entries.filter { $0.value.retained != nil }
        var bytes = entries.keys.reduce(Int64(0)) { $0 + $1.size }
        while bytes > byteLimit - size || lru.count >= 7 {
            guard !lru.isEmpty else { return false }
            let oldest = lru.removeFirst()
            entries[oldest]?.cached = nil
            if entries[oldest]?.retained == nil {
                entries.removeValue(forKey: oldest)
                bytes -= oldest.size
            }
        }
        return true
    }

    @concurrent nonisolated static func mountedNetworkVolume(at url: URL) async -> URL? {
        let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey])
        guard values?.volumeIsLocal == false else { return nil }
        return values?.volume
    }

    @concurrent nonisolated private static func read(_ photo: Photo, savingIn workspace: LocalFileWorkspace?) async throws
        -> LocalFileWorkspace.ExportedCopy? {
        try Task.checkCancellation()
        let descriptor = photo.url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1
        }
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let source = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? source.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        let start = try CopiedFileVersion.Metadata(info)
        let modified = Double(start.modified.seconds) + Double(start.modified.nanoseconds) / 1e9
        guard start.size == photo.size, abs(modified - photo.modified.timeIntervalSince1970) < 0.001 else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let operation = try workspace?.beginExport()
        defer { operation?.end() }
        var copy: LocalFileWorkspace.ExportedCopy?
        if let workspace, let operation {
            let url = try operation.exportFile(named: photo.url.lastPathComponent)
            copy = LocalFileWorkspace.ExportedCopy(url: url, owner: workspace)
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let destination = try copy.map { try FileHandle(forWritingTo: $0.url) }
        defer { try? destination?.close() }
        var remaining = photo.size
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try source.read(upToCount: Int(min(remaining, 1 << 20))), !chunk.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try destination?.write(contentsOf: chunk)
            remaining -= Int64(chunk.count)
        }
        guard fstat(descriptor, &info) == 0, try CopiedFileVersion.Metadata(info) == start,
              try CopiedFileVersion.metadata(at: photo.url) == start else { throw CocoaError(.fileReadCorruptFile) }
        if let copy {
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: copy.url.path)
        }
        return copy
    }
}
