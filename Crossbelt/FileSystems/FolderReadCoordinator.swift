import Foundation

actor FolderReadCoordinator {
    nonisolated private struct Read: Sendable {
        let id = UUID()
        let hidden: Bool
        let unlessUnchanged: Int?
        let started: ContinuousClock.Instant
        let task: Task<FolderListing?, Never>
    }

    nonisolated private struct Directory: Hashable {
        let root: URL
        let path: String
    }

    private var active: [Directory: Read] = [:]

    /// An obsolete subscriber stops publishing, while the filesystem read retains its slot until it finishes.
    func read(_ url: URL, using fileSystems: FileSystems, hidden: Bool, unlessUnchanged: Int? = nil, notBefore: ContinuousClock.Instant? = nil,
              priority: TaskPriority) async -> FolderListing? {
        let reference = FileReference(url)
        guard let root = reference.root else {
            return FolderListing(items: [], signature: 0, error: CocoaError(.featureUnsupported).localizedDescription)
        }
        let key = Directory(root: root, path: reference.path)
        while !Task.isCancelled {
            let request: Read
            if let running = active[key] {
                request = running
            } else {
                request = Read(hidden: hidden, unlessUnchanged: unlessUnchanged, started: .now,
                               task: Task.detached(priority: priority) {
                    do {
                        return try await fileSystems.list(url, hidden: hidden, unlessUnchanged: unlessUnchanged)
                    } catch {
                        return FolderListing(items: [], signature: 0, error: error.localizedDescription)
                    }
                })
                active[key] = request
            }
            let listing = await request.task.value
            if active[key]?.id == request.id { active[key] = nil }
            guard !Task.isCancelled else { return nil }
            guard request.hidden == hidden, notBefore.map({ request.started >= $0 }) ?? true else { continue }
            if let listing {
                return listing.error == nil && listing.signature == unlessUnchanged ? nil : listing
            }
            if request.unlessUnchanged == unlessUnchanged { return nil }
        }
        return nil
    }
}
