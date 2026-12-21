import Foundation

@MainActor
final class RemoteFileCopies {
    static let shared = RemoteFileCopies()

    private enum Entry {
        case downloading(Task<RemoteFileCopy, Error>)
        case ready(RemoteFileCopy)
    }

    private var entries: [FileReference: Entry] = [:]
    private var finishing: [URL: Task<Void, Never>] = [:]
    private var closing = false
    private let workspace: LocalFileWorkspace

    init(workspace: LocalFileWorkspace = .shared) {
        self.workspace = workspace
    }

    func copy(for item: FileItem, using systems: FileSystems, archiveTransfers: TransferManager? = nil, saved: @escaping (URL) -> Void,
              report: @escaping (String) -> Void) async throws -> LocalFileWorkspace.ExportedCopy {
        guard !closing, let root = item.reference.root, systems.handles(item.url), finishing[root] == nil else {
            throw CocoaError(.fileReadNoSuchFile)
        }

        let download: Task<RemoteFileCopy, Error>
        switch entries[item.reference] {
        case .ready(let local):
            return local.copy
        case .downloading(let pending):
            download = pending
        case nil:
            download = Task {
                do {
                    let editor = systems.remoteEditor(for: item)
                    let (copy, snapshot) = try await systems.stageRemoteFile(item, in: workspace)
                    try Task.checkCancellation()
                    let local = try RemoteFileCopy(copy: copy, snapshot: snapshot, editor: editor, workspace: workspace, archiveTransfers: archiveTransfers,
                                                   saved: saved, report: report)
                    entries[item.reference] = .ready(local)
                    return local
                } catch {
                    if !Task.isCancelled { entries[item.reference] = nil }
                    throw error
                }
            }
            entries[item.reference] = .downloading(download)
        }
        let local = try await download.value
        try Task.checkCancellation()
        guard case .ready(let cached) = entries[item.reference], cached === local, systems.handles(item.url) else {
            throw CancellationError()
        }
        return local.copy
    }

    @discardableResult
    func finish(at root: URL) -> Task<Void, Never>? {
        if let pending = finishing[root] { return pending }
        let matching = entries.keys.filter { $0.root == root }
        var copies: [RemoteFileCopy] = []
        for reference in matching {
            switch entries.removeValue(forKey: reference) {
            case .downloading(let download): download.cancel()
            case .ready(let local): copies.append(local)
            case nil: break
            }
        }
        guard !copies.isEmpty else { return nil }
        let task = Task {
            await withTaskGroup(of: Void.self) { group in
                for local in copies {
                    group.addTask { await local.finish() }
                }
            }
            finishing[root] = nil
        }
        finishing[root] = task
        return task
    }

    func finishAll() async {
        closing = true
        let roots = Set(entries.keys.compactMap(\.root))
        for root in roots { finish(at: root) }
        let pending = Array(finishing.values)
        for task in pending { await task.value }
    }
}

@MainActor
private final class RemoteFileCopy {
    let copy: LocalFileWorkspace.ExportedCopy
    private let editor: (any RemoteFileEditor)?
    private let workspace: LocalFileWorkspace
    private weak var archiveTransfers: TransferManager?
    private let saved: (URL) -> Void
    private let report: (String) -> Void
    private var snapshot: FileMutationItem
    private var synchronized: CopiedFileVersion.Metadata
    private var observed: CopiedFileVersion.Metadata?
    private var attempted: CopiedFileVersion.Metadata?
    private var lastError: String?
    private var watcher: Task<Void, Never>?
    private var upload: Task<Void, Never>?

    init(copy: LocalFileWorkspace.ExportedCopy, snapshot: FileMutationItem, editor: (any RemoteFileEditor)?, workspace: LocalFileWorkspace,
         archiveTransfers: TransferManager?, saved: @escaping (URL) -> Void, report: @escaping (String) -> Void) throws {
        self.copy = copy
        self.snapshot = snapshot
        self.editor = editor
        self.workspace = workspace
        self.archiveTransfers = archiveTransfers
        self.saved = saved
        self.report = report
        synchronized = try CopiedFileVersion.metadata(at: copy.url)
        if editor != nil {
            watcher = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(500)) }
                    catch { return }
                    guard let self else { return }
                    self.poll()
                }
            }
        }
    }

    private func poll() {
        guard upload == nil, let metadata = try? CopiedFileVersion.metadata(at: copy.url) else {
            observed = nil
            return
        }
        let stable = observed == metadata
        observed = metadata
        guard stable, metadata != synchronized, metadata != attempted else { return }
        upload = Task { await synchronize(metadata) }
    }

    private func synchronize(_ metadata: CopiedFileVersion.Metadata) async {
        defer { upload = nil }
        guard let editor else { return }
        attempted = metadata
        do {
            let version = try await Self.readVersion(at: copy.url)
            guard version.metadata == metadata else { return }
            let digest = version.checksum.base64EncodedString()
            let previousDigest = snapshot.version?.split(separator: "|").last.map { String($0) }
            if previousDigest != digest {
                let operation = try workspace.begin()
                defer { operation.end() }
                if let archiveTransfers {
                    let title = L10n.format("Saving %@ to archive", "\(snapshot.url.lastPathComponent)")
                    snapshot = try await archiveTransfers.trackOperation(title) {
                        try await editor.replaceFile(snapshot, with: copy.url, version: version)
                    }
                } else {
                    snapshot = try await editor.replaceFile(snapshot, with: copy.url, version: version)
                }
                saved(snapshot.url)
            }
            synchronized = metadata
            lastError = nil
        } catch {
            // An editor may save again while a previous version is being uploaded.
            guard (try? CopiedFileVersion.metadata(at: copy.url)) == metadata else { return }
            let message = error.localizedDescription
            if lastError != message {
                lastError = message
                if snapshot.url.scheme == ArchiveFileSystem.scheme {
                    report(L10n.format("Couldn’t save %@ to the archive. %@ The local copy is at %@.",
                                       "\(snapshot.url.lastPathComponent)", "\(message)", "\(copy.url.path)"))
                } else {
                    report(L10n.format("Couldn’t upload %@. %@ The local copy is at %@.", "\(snapshot.url.lastPathComponent)", "\(message)", "\(copy.url.path)"))
                }
            }
        }
    }

    func finish() async {
        watcher?.cancel()
        watcher = nil
        await upload?.value
        guard editor != nil, let metadata = try? CopiedFileVersion.metadata(at: copy.url), metadata != synchronized else { return }
        if metadata != attempted { await synchronize(metadata) }
        guard let latest = try? CopiedFileVersion.metadata(at: copy.url), latest != synchronized else { return }
        do {
            let location = try copy.recover()
            report(L10n.format("Unsynced changes to %@ were saved locally at %@.", "\(snapshot.url.lastPathComponent)", "\(location.path)"))
        } catch {
            report(L10n.format("Couldn’t recover unsynced changes to %@. %@", "\(snapshot.url.lastPathComponent)", "\(error.localizedDescription)"))
        }
    }

    @concurrent
    nonisolated private static func readVersion(at url: URL) async throws -> CopiedFileVersion {
        try CopiedFileVersion(at: url, cancelled: { Task.isCancelled })
    }
}
