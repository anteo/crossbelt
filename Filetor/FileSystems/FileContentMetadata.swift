import Foundation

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

    init?(columnID: String) {
        guard columnID.hasPrefix("metadata.") else { return nil }
        self.init(rawValue: String(columnID.dropFirst("metadata.".count)))
    }
}

nonisolated struct FileMetadataValue: Equatable, Sendable {
    let display: String
    let filename: String

    init(_ display: String, filename: String? = nil) {
        self.display = display
        self.filename = filename ?? display
    }
}

typealias FileContentMetadata = [FileMetadataField: FileMetadataValue]

nonisolated protocol FileMetadataProvider: FileSystemProvider {
    func fileMetadataFields(at reference: FileReference) -> Set<FileMetadataField>
    func readFileMetadata(at reference: FileReference) async -> FileContentMetadata
}

actor FileMetadataCache {
    nonisolated private struct Version: Hashable {
        let url: URL
        let created: Date
        let modified: Date
        let size: Int64
        let providerVersion: String?

        init(_ item: FileItem) {
            url = Self.standardURL(item.url)
            created = item.created
            modified = item.modified
            size = item.size
            providerVersion = item.providerVersion
        }

        static func standardURL(_ url: URL) -> URL { url.isFileURL ? url.standardizedFileURL : url }
    }

    private var cached: [Version: FileContentMetadata] = [:]
    private var running: [Version: Task<FileContentMetadata, Never>] = [:]
    private var invalidated: Set<Version> = []

    func invalidate(_ urls: Set<URL>) {
        let paths = Set(urls.map(Version.standardURL))
        cached = cached.filter { !paths.contains($0.key.url) }
        invalidated.formUnion(running.keys.filter { paths.contains($0.url) })
    }

    func metadata(for item: FileItem, using provider: any FileMetadataProvider) async -> FileContentMetadata {
        let version = Version(item)
        while !Task.isCancelled {
            if let result = cached[version] { return result }
            if let task = running[version] {
                let stale = invalidated.contains(version)
                let result = await task.value
                if stale { continue }
                return result
            }
            // Share a small pool of reads between both file lists and the rename preview.
            if running.count >= 4, let task = running.values.first {
                _ = await task.value
                continue
            }
            let task = Task.detached(priority: .utility) {
                let result = await provider.readFileMetadata(at: item.reference)
                await self.finish(result, for: version)
                return result
            }
            running[version] = task
            return await task.value
        }
        return [:]
    }

    private func finish(_ metadata: FileContentMetadata, for version: Version) {
        running[version] = nil
        guard invalidated.remove(version) == nil else { return }
        if cached.count >= 2_048, let old = cached.keys.first { cached[old] = nil }
        cached[version] = metadata
    }
}
