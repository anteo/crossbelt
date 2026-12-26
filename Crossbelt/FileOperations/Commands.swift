import SwiftUI
import AppKit

// MARK: - Folder analysis (runs off the main thread)

nonisolated struct FolderScanScope: Equatable, Sendable {
    var includesSubfolders = true
    var includesHidden = false
}

nonisolated enum FolderAnalysis {
    struct Entry {
        let url: URL
        let size: Int64
        let date: Date
        var providerVersion: String? = nil
        var copyMetadata: ReviewedFileCopy.Metadata {
            ReviewedFileCopy.Metadata(size: size, modified: date, providerVersion: providerVersion)
        }
    }

    static func scan(_ root: URL, scope: FolderScanScope, tolerateErrors: Bool = false,
                     onFolder: ((String) -> Void)? = nil) throws -> [String: Entry] {
        var entries: [String: Entry] = [:]
        var keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        if onFolder != nil { keys.insert(.isDirectoryKey) }
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !scope.includesHidden { options.insert(.skipsHiddenFiles) }
        if !scope.includesSubfolders { options.insert(.skipsSubdirectoryDescendants) }
        var scanError: Error?
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                               options: options, errorHandler: { _, error in
            if !tolerateErrors { scanError = error }
            return tolerateErrors
        }) else { throw CocoaError(.fileReadUnknown) }
        let base = root.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isRegularFile == true || values.isDirectory == true else { continue }
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(prefix) else { continue }
                let relativePath = String(path.dropFirst(prefix.count))
                if values.isDirectory == true {
                    onFolder?(relativePath)
                    continue
                }
                entries[relativePath] = Entry(
                    url: url, size: Int64(values.fileSize ?? 0), date: values.contentModificationDate ?? .distantPast
                )
            } catch {
                if !tolerateErrors { throw error }
            }
        }
        if let scanError { throw scanError }
        return entries
    }
}

// MARK: - Commands

extension AppModel {
    func chooseFolderAndTransfer(_ urls: Set<URL>, move: Bool) {
        guard allowsTransfer(Array(urls), to: nil, move: move) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = move ? L10n.text("Move") : L10n.text("Copy")
        panel.message = move ? L10n.text("Choose the folder to move the selection to") : L10n.text("Choose the folder to copy the selection to")
        if let directory = active.fileDirectory, directory.isFileURL { panel.directoryURL = directory }
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        dropTransfer(Array(urls), into: dir, move: move)
    }

    func openApps(for urls: Set<URL>) -> [URL] {
        guard urls.allSatisfy(\.isFileURL), let first = urls.sorted(by: { $0.path < $1.path }).first else { return [] }
        return Array(NSWorkspace.shared.urlsForApplications(toOpen: first).prefix(25))
    }

    func open(_ items: [FileItem], with appURL: URL) {
        Task {
            do {
                var urls: [URL] = []
                for item in items {
                    if let native = fileSystems.nativeURL(at: item.url) { urls.append(native) }
                    else { urls.append(try await remoteCopy(for: item).url) }
                }
                _ = try await NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: .init())
            } catch is CancellationError {
                return
            } catch {
                alert = error.localizedDescription
            }
        }
    }
}

// MARK: - Synchronize

nonisolated enum SyncAction: Hashable, Sendable {
    case toRight, toLeft, trash, skip

    var title: String {
        switch self {
        case .toRight: L10n.text("Copy to Right")
        case .toLeft: L10n.text("Copy to Left")
        case .trash: L10n.text("Move to Trash")
        case .skip: L10n.text("Skip")
        }
    }

    var symbol: String {
        switch self {
        case .toRight: "arrow.right"
        case .toLeft: "arrow.left"
        case .trash: "trash"
        case .skip: "minus"
        }
    }
}

nonisolated enum SyncDirection: String, CaseIterable, Sendable {
    case both = "Both ways", leftToRight = "Left to right", rightToLeft = "Right to left"
}

nonisolated struct SyncOrphan: Sendable {
    let item: FileMutationItem
    let size: Int64
    let date: Date
    let missingCounterpart: URL

    func verify(using fileSystems: FileSystems) async throws {
        do {
            if let native = fileSystems.nativeURL(at: missingCounterpart) {
                _ = try native.resourceValues(forKeys: [.isRegularFileKey])
            } else {
                _ = try await fileSystems.item(at: missingCounterpart)
            }
            throw changedSinceComparison
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // The other side is still missing.
        }
        try item.verify()
        let current = try URL(fileURLWithPath: item.url.path).resourceValues(
            forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        )
        guard current.isRegularFile == true, current.fileSize.map(Int64.init) == size,
              current.contentModificationDate == date else { throw changedSinceComparison }
    }

    private var changedSinceComparison: NSError {
        NSError(domain: "Crossbelt.Sync", code: 1, userInfo: [
            NSLocalizedDescriptionKey: L10n.text("This file or its counterpart changed after comparison.")
        ])
    }
}

nonisolated struct SyncRow: Identifiable, Sendable {
    enum HistoryChange: Equatable, Sendable {
        case modifiedOnLeft, modifiedOnRight, deleted, conflict

        var reviewMessage: String? {
            switch self {
            case .deleted: L10n.text("One copy was removed since the last synchronization.")
            case .conflict: L10n.text("Both copies changed since the last synchronization.")
            case .modifiedOnLeft, .modifiedOnRight: nil
            }
        }
    }

    let rel: String
    let left: FolderAnalysis.Entry?
    let right: FolderAnalysis.Entry?
    var leftReadError: DirectoryWalkError? = nil
    var rightReadError: DirectoryWalkError? = nil
    var orphan: SyncOrphan? = nil
    var action: SyncAction = .skip
    var historyChange: HistoryChange? = nil
    var isUnreadableFolder: Bool { leftReadError != nil || rightReadError != nil }
    var id: String { isUnreadableFolder ? rel + "/" : rel }
}

nonisolated struct SyncPlanSummary {
    struct Amount {
        private(set) var count = 0
        private(set) var bytes: Int64 = 0

        mutating func add(_ size: Int64?) {
            count += 1
            let (total, overflow) = bytes.addingReportingOverflow(max(0, size ?? 0))
            bytes = overflow ? .max : total
        }

        var sizeSuffix: String {
            guard count > 0 else { return "" }
            return " (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))"
        }
    }

    private(set) var toRight = Amount()
    private(set) var toLeft = Amount()
    private(set) var trash = Amount()
    private(set) var skipped = 0
    private(set) var unreadable = 0

    var hasActions: Bool { toRight.count + toLeft.count + trash.count > 0 }

    init(_ rows: [SyncRow]) {
        for row in rows {
            if row.isUnreadableFolder {
                unreadable += 1
                continue
            }
            switch row.action {
            case .toRight: toRight.add(row.left?.size)
            case .toLeft: toLeft.add(row.right?.size)
            case .trash: trash.add((row.left ?? row.right)?.size)
            case .skip: skipped += 1
            }
        }
    }
}

nonisolated extension FolderAnalysis {
    struct Comparison: Sendable {
        var rows: [SyncRow]
        var same: Int
        var leftFolders: Set<String>
        var rightFolders: Set<String>
        var newMatches: [String: SyncHistory.Record]
    }

    struct ComparisonListing: Sendable {
        var files: [String: Entry] = [:]
        var readErrors: [String: DirectoryWalkError] = [:]
        var folders: Set<String> = []
    }

    private static func hasUnreadableParent(_ path: String, among unreadablePaths: Set<String>) -> Bool {
        guard !unreadablePaths.isEmpty else { return false }
        var prefix = path[...]
        while let separator = prefix.lastIndex(of: "/") {
            prefix = prefix[..<separator]
            if unreadablePaths.contains(String(prefix)) { return true }
        }
        return false
    }

    @concurrent
    static func compare(_ leftRoot: URL, _ rightRoot: URL, scope: FolderScanScope,
                        using fileSystems: FileSystems, pair: SyncFolderPair? = nil,
                        history: SyncHistory? = nil) async throws -> Comparison {
        let previous: [String: SyncHistory.Record]
        if let pair, let history { previous = try await history.records(for: pair) }
        else { previous = [:] }
        let features = fileSystems.synchronizationFeatures(at: leftRoot).intersection(fileSystems.synchronizationFeatures(at: rightRoot))
        let preferScan = features.contains(.directoryScan)
        let left = try await fileSystems.comparisonListing(at: leftRoot, scope: scope, preferScan: preferScan)
        let right = try await fileSystems.comparisonListing(at: rightRoot, scope: scope, preferScan: preferScan)
        let unreadable = Set(left.readErrors.keys).union(right.readErrors.keys)
        var same = 0
        var newMatches: [String: SyncHistory.Record] = [:]
        var rows = unreadable.map {
            SyncRow(rel: $0, left: nil, right: nil, leftReadError: left.readErrors[$0], rightReadError: right.readErrors[$0])
        }
        for rel in Set(left.files.keys).union(right.files.keys) {
            try Task.checkCancellation()
            guard !hasUnreadableParent(rel, among: unreadable) else { continue }
            let l = left.files[rel], r = right.files[rel]
            let change: SyncRow.HistoryChange?
            if let pair, let stored = previous[rel] {
                change = try historyChange(left: l, right: r, pair: pair, stored: stored)
                if change == nil {
                    same += 1
                    continue
                }
            } else if let l, let r, l.size == r.size, abs(l.date.timeIntervalSince(r.date)) <= 2,
                      preferScan || (l.date != .distantPast && r.date != .distantPast) {
                if let pair, l.date != .distantPast, r.date != .distantPast {
                    newMatches[rel] = pair.record(left: l.copyMetadata, right: r.copyMetadata)
                }
                same += 1
                continue
            } else {
                change = nil
            }
            var row = SyncRow(rel: rel, left: l, right: r, historyChange: change)
            if features.contains(.nativeTransfers) || change == .deleted, let entry = l ?? r, l == nil || r == nil,
               fileSystems.allows(.trash, at: entry.url), let native = fileSystems.nativeURL(at: entry.url),
               let item = try? FileMutationItem(exporting: native) {
                let otherRoot = l == nil ? leftRoot : rightRoot
                row.orphan = SyncOrphan(item: item, size: entry.size, date: entry.date,
                                       missingCounterpart: otherRoot.appending(path: rel, directoryHint: .notDirectory))
            }
            rows.append(row)
        }
        return Comparison(rows: rows.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending },
                          same: same, leftFolders: left.folders, rightFolders: right.folders, newMatches: newMatches)
    }

    private static func historyChange(left: Entry?, right: Entry?, pair: SyncFolderPair,
                                      stored: SyncHistory.Record) throws -> SyncRow.HistoryChange? {
        guard let left, let right else { return .deleted }
        let saved = pair.sides(of: stored)
        let leftMatches = try saved.left.matchesHistory(left.copyMetadata)
            || matchesChecksum(left, on: pair.left, saved: saved.left, checksum: stored.checksum)
        let rightMatches = try saved.right.matchesHistory(right.copyMetadata)
            || matchesChecksum(right, on: pair.right, saved: saved.right, checksum: stored.checksum)
        switch (leftMatches, rightMatches) {
        case (true, true): return nil
        case (false, false): return .conflict
        case (false, true): return .modifiedOnLeft
        case (true, false): return .modifiedOnRight
        }
    }

    private static func matchesChecksum(_ entry: Entry, on folder: SyncFolderIdentity,
                                        saved: ReviewedFileCopy.Metadata, checksum: Data?) throws -> Bool {
        guard folder.isLocal, let checksum, entry.size == saved.size else { return false }
        let version = try? CopiedFileVersion(at: entry.url, cancelled: { Task.isCancelled })
        try Task.checkCancellation()
        guard let version, version.checksum == checksum else { return false }
        let current = FileItem(url: URL(fileURLWithPath: entry.url.path), access: nil)
        return entry.copyMetadata.matches(current) && (try? CopiedFileVersion.metadata(at: entry.url)) == version.metadata
    }
}

@Observable
final class SyncSession {
    let leftRoot: URL
    let rightRoot: URL
    let canSynchronize: Bool
    let synchronizationFeatures: SynchronizationFeatures
    var usesNativeTransfers: Bool { synchronizationFeatures.contains(.nativeTransfers) }
    let historyPair: SyncFolderPair?
    private let fileSystems: FileSystems
    private let foldersOverlap: Bool
    var savedActions: [SyncHistory.ChoiceKey: SyncAction] = [:]
    // A nil value explicitly clears the saved choice for that key.
    private var draftActions: [SyncHistory.ChoiceKey: SyncAction?] = [:]
    private var draftTrash: Set<String> = []
    var actionChanges: [SyncHistory.ChoiceKey: SyncAction?] {
        draftActions.filter { savedActions[$0.key] != $0.value }
    }
    var scope = FolderScanScope()
    var direction = SyncDirection.both {
        didSet {
            if direction == .both { trashOrphans = false }
        }
    }
    var addsFiles = true
    var updatesFiles = true
    var trashOrphans = false
    var rows: [SyncRow] = []
    var leftFolders: Set<String> = []
    var rightFolders: Set<String> = []
    var same = 0
    var newMatches: [String: SyncHistory.Record] = [:]
    var savingHistory = false
    var loadedScope: FolderScanScope?
    var error: String?
    var loading: Bool { loadedScope != scope }
    var canTrashOrphans: Bool { usesNativeTransfers && canSynchronize && direction != .both && !foldersOverlap }

    init(left: URL, right: URL, canSynchronize: Bool, fileSystems: FileSystems, historyPair: SyncFolderPair? = nil) {
        leftRoot = left
        rightRoot = right
        self.canSynchronize = canSynchronize
        self.fileSystems = fileSystems
        self.historyPair = historyPair
        synchronizationFeatures = fileSystems.synchronizationFeatures(at: left).intersection(fileSystems.synchronizationFeatures(at: right))
        if canSynchronize, let leftPath = fileSystems.nativeURL(at: left), let rightPath = fileSystems.nativeURL(at: right) {
            let l = leftPath.resolvingSymlinksInPath().pathComponents
            let r = rightPath.resolvingSymlinksInPath().pathComponents
            foldersOverlap = l.starts(with: r) || r.starts(with: l)
        } else {
            foldersOverlap = false
        }
    }

    func choices(for row: SyncRow) -> [SyncAction] {
        guard canSynchronize, !row.isUnreadableFolder else { return [.skip] }
        switch (row.left, row.right) {
        case (let left?, nil):
            if direction == .rightToLeft { return orphanChoices(row) }
            return missingFileChoices(row, source: left, destination: rightRoot, copy: .toRight)
        case (nil, let right?):
            if direction == .leftToRight { return orphanChoices(row) }
            return missingFileChoices(row, source: right, destination: leftRoot, copy: .toLeft)
        case (let left?, let right?):
            guard updatesFiles else { return [.skip] }
            var actions: [SyncAction] = []
            if canCopy(left, into: rightRoot) { actions.append(.toRight) }
            if canCopy(right, into: leftRoot) { actions.append(.toLeft) }
            return actions + [.skip]
        default:
            return [.skip]
        }
    }

    private func canCopy(_ entry: FolderAnalysis.Entry, into root: URL) -> Bool {
        fileSystems.allowsTransfer([entry.url], to: root, move: false)
    }

    private func missingFileChoices(_ row: SyncRow, source: FolderAnalysis.Entry,
                                    destination: URL, copy: SyncAction) -> [SyncAction] {
        var choices: [SyncAction] = []
        if addsFiles && canCopy(source, into: destination) { choices.append(copy) }
        if direction == .both, row.historyChange == .deleted, !foldersOverlap,
           let orphan = row.orphan, orphan.item.identity != nil, fileSystems.allows(.trash, at: orphan.item.url) {
            choices.append(.trash)
        }
        return choices + [.skip]
    }

    private func orphanChoices(_ row: SyncRow) -> [SyncAction] {
        canTrashOrphans && trashOrphans && row.orphan?.item.identity != nil ? [.trash, .skip] : [.skip]
    }

    func applyOptions() {
        for index in rows.indices {
            let row = rows[index]
            let allowed = choices(for: row)
            if draftTrash.contains(row.id), allowed.contains(.trash) {
                rows[index].action = .trash
            } else {
                let choice = customAction(for: .init(path: row.rel, isFolder: false)) ?? inheritedAction(for: row.rel)
                rows[index].action = resolvedAction(choice, for: row, allowed: allowed)
            }
        }
    }

    private func defaultAction(for row: SyncRow, allowed: [SyncAction]) -> SyncAction {
        let toRight = direction != .rightToLeft && allowed.contains(.toRight)
        let toLeft = direction != .leftToRight && allowed.contains(.toLeft)
        switch row.historyChange {
        case .modifiedOnLeft: return toRight ? .toRight : .skip
        case .modifiedOnRight: return toLeft ? .toLeft : .skip
        case .deleted:
            if direction == .leftToRight && toRight { return .toRight }
            if direction == .rightToLeft && toLeft { return .toLeft }
            return .skip
        case .conflict: return .skip
        case nil: break
        }
        guard let left = row.left, let right = row.right else { return allowed.first ?? .skip }
        if !synchronizationFeatures.contains(.suggestDateOnlyUpdates)
            && (left.size == right.size || left.date == .distantPast || right.date == .distantPast) {
            return .skip
        }
        let difference = left.date.timeIntervalSince(right.date)
        if difference > 2 && toRight { return .toRight }
        if difference < -2 && toLeft { return .toLeft }
        return .skip
    }

    private func resolvedAction(_ choice: (action: SyncAction, saved: Bool)?, for row: SyncRow,
                                allowed: [SyncAction]) -> SyncAction {
        guard let choice else { return defaultAction(for: row, allowed: allowed) }
        if choice.saved, choice.action != .skip {
            if row.historyChange == .deleted || row.historyChange == .conflict {
                return defaultAction(for: row, allowed: allowed)
            }
            if (choice.action == .toRight && direction == .rightToLeft)
                || (choice.action == .toLeft && direction == .leftToRight) { return .skip }
        }
        return allowed.contains(choice.action) ? choice.action : .skip
    }

    func setAction(_ action: SyncAction, for id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id && !$0.isUnreadableFolder }) else { return }
        let row = rows[index]
        let allowed = choices(for: row)
        guard allowed.contains(action) else { return }
        let key = SyncHistory.ChoiceKey(path: row.rel, isFolder: false)
        if action == .trash {
            draftTrash.insert(id)
            draftActions.removeValue(forKey: key)
        } else {
            draftTrash.remove(id)
            let fallback = resolvedAction(inheritedAction(for: row.rel), for: row, allowed: allowed)
            draftActions.updateValue(action == fallback ? nil : action, forKey: key)
        }
        rows[index].action = action
    }

    func setFolderAction(_ action: SyncAction, for path: String) {
        let prefix = path + "/"
        guard scope.includesSubfolders, canSynchronize, action != .trash else { return }
        let descendants = rows.filter { !$0.isUnreadableFolder && $0.rel.hasPrefix(prefix) }
        guard descendants.contains(where: { choices(for: $0).contains(action) }) else { return }
        let inherited = inheritedAction(for: path)
        let differs = descendants.contains { row in
            let allowed = choices(for: row)
            let fallback = resolvedAction(inherited, for: row, allowed: allowed)
            return (allowed.contains(action) ? action : .skip) != fallback
        }
        for key in Set(savedActions.keys).union(draftActions.keys) where key.path.hasPrefix(prefix) {
            draftActions.updateValue(nil, forKey: key)
        }
        draftTrash = draftTrash.filter { !$0.hasPrefix(prefix) }
        draftActions.updateValue(differs ? action : nil, forKey: .init(path: path, isFolder: true))
        applyOptions()
    }

    func hasFolderOverride(_ path: String) -> Bool {
        customAction(for: .init(path: path, isFolder: true)) != nil
    }

    func resetFolderAction(_ path: String) {
        draftActions.updateValue(nil, forKey: .init(path: path, isFolder: true))
        applyOptions()
    }

    private func customAction(for key: SyncHistory.ChoiceKey) -> (action: SyncAction, saved: Bool)? {
        if let edited = draftActions[key] { return edited.map { ($0, false) } }
        return savedActions[key].map { ($0, true) }
    }

    private func inheritedAction(for path: String) -> (action: SyncAction, saved: Bool)? {
        guard scope.includesSubfolders, !draftActions.isEmpty || !savedActions.isEmpty else { return nil }
        var parent = path[...]
        while let separator = parent.lastIndex(of: "/") {
            parent = parent[..<separator]
            if let choice = customAction(for: .init(path: String(parent), isFolder: true)) { return choice }
        }
        return nil
    }

    func count(_ action: SyncAction) -> Int { rows.filter { $0.action == action }.count }

    func reviewedCopies(history: SyncHistory? = nil) -> [ReviewedFileCopy] {
        rows.compactMap { row in
            guard row.action == .toRight || row.action == .toLeft, choices(for: row).contains(row.action) else { return nil }
            let toRight = row.action == .toRight
            guard let source = toRight ? row.left : row.right else { return nil }
            let root = toRight ? rightRoot : leftRoot
            let destination = toRight ? row.right : row.left
            let historyCopy = if let history, let historyPair {
                SyncHistory.Copy(store: history, pair: historyPair, path: row.rel, toRight: toRight)
            } else { nil as SyncHistory.Copy? }
            return ReviewedFileCopy(source: source.url, sourceMetadata: source.copyMetadata,
                                    destination: destination?.url ?? root.appending(path: row.rel, directoryHint: .notDirectory),
                                    destinationRoot: root, destinationMetadata: destination?.copyMetadata, history: historyCopy)
        }
    }
}

extension AppModel {
    private func syncFolderIdentity(_ folder: URL) -> SyncFolderIdentity? {
        if let identity = fileSystems.synchronizationIdentity(at: folder) { return identity }
        guard let native = fileSystems.nativeURL(at: folder),
              let mount = connectionSessions.containing(native, preferSaved: connections), mount.provider == nil,
              let address = SavedConnection.historyAddress(mount.connection.address),
              let path = FileReference.relativePath(of: native, under: mount.root) else { return nil }
        return SyncFolderIdentity.mounted(address, path: path)
    }

    func compareFolders() {
        guard let (left, right) = comparisonDirectories else { return }
        let canSynchronize: Bool
        let usesWritableFolders = groups.allSatisfy { $0.current.fileWriteDirectory != nil }
            && [left, right].contains { fileSystems.allows(.createFile, at: $0) }
        if let nativeLeft = fileSystems.nativeURL(at: left), let nativeRight = fileSystems.nativeURL(at: right) {
            canSynchronize = usesWritableFolders
                && nativeLeft.resolvingSymlinksInPath().standardizedFileURL != nativeRight.resolvingSymlinksInPath().standardizedFileURL
        } else {
            canSynchronize = usesWritableFolders
                && FileReference.relativePath(of: left, under: right) == nil
                && FileReference.relativePath(of: right, under: left) == nil
        }
        let pair = if let leftFolder = syncFolderIdentity(left), let rightFolder = syncFolderIdentity(right) {
            SyncFolderPair(left: leftFolder, right: rightFolder)
        } else { nil as SyncFolderPair? }
        let session = SyncSession(left: left, right: right, canSynchronize: canSynchronize, fileSystems: fileSystems, historyPair: pair)
        session.scope.includesHidden = active.showHidden
        sync = session
    }

    func loadComparison(_ session: SyncSession, scope: FolderScanScope) async {
        session.loadedScope = nil
        session.error = nil
        do {
            let actions: [SyncHistory.ChoiceKey: SyncAction]
            if let pair = session.historyPair { actions = try await syncHistory.choices(for: pair) }
            else { actions = [:] }
            let comparison = try await FolderAnalysis.compare(session.leftRoot, session.rightRoot, scope: scope,
                                                              using: fileSystems, pair: session.historyPair, history: syncHistory)
            guard !Task.isCancelled, sync === session, session.scope == scope else { return }
            session.rows = comparison.rows
            session.leftFolders = comparison.leftFolders
            session.rightFolders = comparison.rightFolders
            session.same = comparison.same
            session.newMatches = comparison.newMatches
            session.savedActions = actions
            session.applyOptions()
            session.loadedScope = scope
        } catch {
            guard !Task.isCancelled, sync === session, session.scope == scope else { return }
            session.rows = []
            session.newMatches = [:]
            session.error = error.localizedDescription
            session.loadedScope = scope
        }
    }

    func runSync(_ session: SyncSession) {
        guard sync === session, session.canSynchronize, !session.loading, !session.savingHistory, session.error == nil else { return }
        let matches = session.newMatches
        let choices = session.actionChanges
        if let pair = session.historyPair, !matches.isEmpty || !choices.isEmpty {
            session.savingHistory = true
            Task {
                defer { session.savingHistory = false }
                do {
                    try await syncHistory.save(matches, for: pair, observed: .distantPast, choices: choices)
                    guard sync === session else { return }
                    session.newMatches = [:]
                    startSync(session)
                } catch {
                    alert = L10n.format("Could not save synchronization history. %@", error.localizedDescription)
                }
            }
        } else {
            startSync(session)
        }
    }

    private func startSync(_ session: SyncSession) {
        let copies = session.reviewedCopies(history: syncHistory)
        let orphans = session.rows.compactMap { row -> SyncOrphan? in
            guard row.action == .trash, session.choices(for: row).contains(.trash) else { return nil }
            return row.orphan
        }
        if !session.usesNativeTransfers {
            sync = nil
            let batch = orphans.isEmpty ? nil : UUID()
            if let batch { syncBatches[batch] = SyncBatchState(remaining: copies.isEmpty ? 1 : 2) }
            transfers.start(items: copies.map { (src: $0.source, dstDir: $0.destinationDirectory) }, move: false, batch: batch,
                            reviewedCopies: Dictionary(uniqueKeysWithValues: copies.map { ($0.source, $0) }))
            if let batch { trashSyncOrphans(orphans, batch: batch) }
            return
        }
        func items(_ action: SyncAction) -> [(src: URL, dstDir: URL)] {
            var out: [(src: URL, dstDir: URL)] = []
            for row in session.rows where row.action == action {
                guard let src = action == .toRight ? row.left?.url : row.right?.url else { continue }
                let root = action == .toRight ? session.rightRoot : session.leftRoot
                let dir = root.appending(path: row.rel).deletingLastPathComponent()
                do { try fileSystems.prepareNativeTransferDirectory(dir) }
                catch { alert = error.localizedDescription; continue }
                out.append((src: src, dstDir: dir))
            }
            return out
        }
        let right = items(.toRight), left = items(.toLeft)
        sync = nil
        let parts = [!right.isEmpty, !left.isEmpty, !orphans.isEmpty].filter { $0 }.count
        guard parts > 0 else { return }
        let batch = UUID()
        syncBatches[batch] = SyncBatchState(remaining: parts)
        func reviewed(to root: URL) -> [URL: ReviewedFileCopy] {
            guard session.historyPair != nil else { return [:] }
            return Dictionary(uniqueKeysWithValues: copies.filter { $0.destinationRoot == root }.map { ($0.source, $0) })
        }
        transfers.start(items: right, move: false, conflict: .replace, batch: batch, reviewedCopies: reviewed(to: session.rightRoot))
        transfers.start(items: left, move: false, conflict: .replace, batch: batch, reviewedCopies: reviewed(to: session.leftRoot))
        if !orphans.isEmpty { trashSyncOrphans(orphans, batch: batch) }
    }
}

struct SyncPanel: View {
    let app: AppModel
    var body: some View {
        if let session = app.sync { SyncContent(app: app, session: session) }
    }
}

struct SyncContent: View {
    let app: AppModel
    @Bindable var session: SyncSession
    @Environment(\.closePanel) private var close
    @AppStorage("textSize") private var textSize = 1
    @State private var showsTrashConfirmation = false
    @State private var collapsedFolders: Set<String> = []
    private var s: CGFloat { UIScale.value(textSize) }
    private var showsSyncControls: Bool { session.canSynchronize || session.usesNativeTransfers }

    private func columns(_ left: some View, _ action: some View, _ right: some View) -> some View {
        HStack(spacing: 12 * s) {
            left.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            action.frame(width: 102 * s)
            right.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fileColumns(_ name: some View, depth: Int = 0, size: String, modified: String) -> some View {
        HStack(spacing: 9 * s) {
            name.lineLimit(1)
                .padding(.leading, CGFloat(depth) * 14 * s)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Text(size).lineLimit(1).frame(width: 62 * s, alignment: .trailing)
            Text(modified).lineLimit(1).frame(width: 94 * s, alignment: .trailing)
        }
        .padding(.horizontal, 9 * s)
    }

    private var fileHeader: some View {
        fileColumns(Text(L10n.text("Name")), size: L10n.text("Size"), modified: L10n.text("Modified"))
    }

    private func folder(_ title: String, _ url: URL) -> some View {
        HStack(spacing: 9 * s) {
            Image(systemName: "folder.fill")
                .font(.system(size: 21 * s))
                .foregroundStyle(Color.crossbelt)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3 * s) {
                Text(title).fontWeight(.semibold)
                if let native = app.fileSystems.nativeURL(at: url) {
                    FilePathText(url: native, lines: 1).font(.system(size: 12 * s))
                } else {
                    let reference = FileReference(url)
                    let connection = app.connectionSessions.active.values.first { $0.root == reference.root }
                    let path = (connection?.connection.title ?? "") + reference.path
                    Text(path)
                        .font(.system(size: 12 * s))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                }
            }
        }
        .padding(9 * s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func file(_ entry: FolderAnalysis.Entry?, error: DirectoryWalkError?, path: String,
                      depth: Int, paneIndex: Int) -> some View {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return Group {
            if let error {
                fileColumns(HStack(spacing: 6 * s) {
                    Image(systemName: "folder.fill").foregroundStyle(Color.crossbelt).accessibilityHidden(true)
                    Text(name).truncationMode(.middle).foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.red).accessibilityHidden(true)
                }, depth: depth, size: "", modified: "")
                .accessibilityElement(children: .combine)
                .accessibilityHint(error.reason)
                .help(error.reason)
            } else if let entry {
                fileColumns(Text(name).truncationMode(.middle).foregroundStyle(.primary).help(path), depth: depth,
                            size: ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file),
                            modified: entry.date == .distantPast
                                ? "—" : entry.date.formatted(.dateTime.day().month(.abbreviated).year()))
                .foregroundStyle(.secondary)
            } else {
                fileColumns(Text("—").foregroundStyle(.tertiary), depth: depth, size: "", modified: "")
                    .accessibilityHidden(true)
            }
        }
        .contextMenu {
            if let url = entry?.url ?? error?.directory {
                Button(L10n.text("Show in Folder")) {
                    let pane = app.groups[paneIndex].current
                    pane.navigate(to: FileReference(url).parentDirectory, selecting: url)
                    app.activate(pane)
                    close()
                }
            }
        }
    }

    private func difference(_ row: SyncRow) -> some View {
        let label = if row.isUnreadableFolder { L10n.text("Unreadable") }
            else if row.left == nil { L10n.text("Right only") }
            else if row.right == nil { L10n.text("Left only") }
            else { L10n.text("Different") }
        return Text(label).foregroundStyle(.secondary)
    }

    private func actionControl(_ row: SyncRow) -> some View {
        let choices = session.choices(for: row)
        let canTrash = choices.contains(.trash)
        let left: SyncAction = canTrash && row.left != nil ? .trash : .toLeft
        let right: SyncAction = canTrash && row.right != nil ? .trash : .toRight
        return actionButtons([left, .skip, right], choices: Set(choices), selected: row.action,
                             enabled: choices.count > 1, skipHelp: row.historyChange?.reviewMessage) {
            session.setAction($0, for: row.id)
        }
    }

    private func actionButtons(_ ordered: [SyncAction], choices: Set<SyncAction>, selected: SyncAction?,
                               enabled: Bool = true, skipHelp: String? = nil,
                               perform: @escaping (SyncAction) -> Void) -> some View {
        HStack(spacing: 2 * s) {
            ForEach(ordered, id: \.self) { action in
                Group {
                    if choices.contains(action) {
                        let isSelected = action == selected
                        let color = action == .trash ? Color.red : action == .skip ? .primary : .crossbelt
                        Button {
                            perform(action)
                        } label: {
                            Image(systemName: action.symbol)
                                .font(.system(size: 12 * s, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? color : .secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(isSelected ? color.opacity(0.18) : Color.primary.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 4 * s))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(action == .skip ? skipHelp ?? action.title : action.title)
                        .accessibilityLabel(action.title)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    } else {
                        Color.clear.accessibilityHidden(true)
                    }
                }
                .frame(width: 27 * s, height: 23 * s)
            }
        }
        .disabled(!enabled)
    }

    @ViewBuilder
    private func folderName(_ folder: SyncTree.Folder, depth: Int, exists: Bool, disclosure: Bool) -> some View {
        if exists {
            let collapsed = collapsedFolders.contains(folder.path)
            let name = folder.path.split(separator: "/").last.map(String.init) ?? folder.path
            let label = HStack(spacing: 6 * s) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9 * s, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10 * s)
                    .opacity(disclosure ? 1 : 0)
                    .accessibilityHidden(true)
                Image(systemName: "folder.fill").foregroundStyle(Color.crossbelt).accessibilityHidden(true)
                Text(name).fontWeight(.semibold).truncationMode(.middle)
            }
            fileColumns(Group {
                if disclosure {
                    Button {
                        if collapsed { collapsedFolders.remove(folder.path) }
                        else { collapsedFolders.insert(folder.path) }
                    } label: { label.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.format(collapsed ? "Expand %@" : "Collapse %@", folder.path))
                } else {
                    label
                }
            }, depth: depth, size: "", modified: "")
            .help(folder.path)
        } else {
            Color.clear.frame(height: 0).accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func resultRow(_ item: SyncTree.Item) -> some View {
        switch item.contents {
        case .folder(let folder):
            columns(folderName(folder, depth: item.depth, exists: folder.existsOnLeft, disclosure: true), Group {
                if session.canSynchronize {
                    actionButtons([.toLeft, .skip, .toRight], choices: folder.choices, selected: folder.selectedAction) {
                        session.setFolderAction($0, for: folder.path)
                    }
                } else {
                    Color.clear.frame(height: 0).accessibilityHidden(true)
                }
            }, folderName(folder, depth: item.depth, exists: folder.existsOnRight, disclosure: !folder.existsOnLeft))
            .padding(.vertical, 3 * s)
            .background(Color.primary.opacity(0.045))
            .contextMenu {
                if session.canSynchronize && session.hasFolderOverride(folder.path) {
                    Button(L10n.text("Use Default Action")) { session.resetFolderAction(folder.path) }
                }
            }
        case .file(let row):
            columns(file(row.left, error: row.leftReadError, path: row.rel, depth: item.depth, paneIndex: 0), Group {
                if row.isUnreadableFolder || !showsSyncControls { difference(row) }
                else { actionControl(row) }
            }, file(row.right, error: row.rightReadError, path: row.rel, depth: item.depth, paneIndex: 1))
            .padding(.vertical, 3 * s)
        }
    }

    private var direction: some View {
        Picker(L10n.text("Direction"), selection: $session.direction) {
            ForEach(SyncDirection.allCases, id: \.self) { Text(L10n.text($0.rawValue)).tag($0) }
        }
        .pickerStyle(.segmented)
        .controlSize(UIScale.controlSize(s))
        .fixedSize()
        .disabled(!session.canSynchronize)
    }

    private var options: some View {
        HStack(spacing: 14 * s) {
            HStack(spacing: 12 * s) {
                Toggle(L10n.text("Subfolders"), isOn: $session.scope.includesSubfolders)
                Toggle(L10n.text("Hidden files"), isOn: $session.scope.includesHidden)
            }
            if showsSyncControls {
                Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 16 * s)
                HStack(spacing: 12 * s) {
                    Toggle(L10n.text("Add missing files"), isOn: $session.addsFiles)
                        .disabled(!session.canSynchronize)
                    Toggle(L10n.text("Update existing files"), isOn: $session.updatesFiles)
                        .disabled(!session.canSynchronize)
                    if session.usesNativeTransfers {
                        Toggle(L10n.text("Delete orphaned files"), isOn: $session.trashOrphans)
                            .disabled(!session.canTrashOrphans)
                            .help(L10n.text("Available for one-way synchronization between separate folders."))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12 * s))
        .fixedSize(horizontal: false, vertical: true)
        .padding(9 * s)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7 * s))
        .toggleStyle(PathsCheckboxStyle(scale: s))
    }

    private var results: some View {
        ScrollView {
            if session.loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L10n.text("Comparing…")) }
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24 * s)
            } else if let error = session.error {
                VStack(spacing: 8 * s) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 23 * s))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(L10n.text("Could not compare folders")).fontWeight(.semibold)
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(24 * s)
            } else if session.rows.isEmpty {
                Text(L10n.text(session.usesNativeTransfers ? "The folders are already in sync." : "No differences in file size or date."))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24 * s)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(SyncTree(session: session, collapsed: collapsedFolders).items) { item in
                        resultRow(item).font(.system(size: 12 * s))
                        Divider()
                    }
                }
            }
        }
        .frame(height: 276 * s)
    }

    var body: some View {
        let scope = session.scope
        let plan = SyncPlanSummary(session.rows)
        let trash = plan.trash.count
        let savesChoices = session.historyPair != nil && !session.actionChanges.isEmpty
        let confirmTitle = if plan.hasActions { L10n.text("Synchronize") }
            else if savesChoices { L10n.text("Save Choices") }
            else if !session.newMatches.isEmpty { L10n.text("Save Sync History") }
            else { L10n.text("Synchronize") }
        VStack(alignment: .leading, spacing: 12 * s) {
            HStack {
                Text(L10n.text("Compare Folders")).font(.system(size: 22 * s))
                Spacer()
                if showsSyncControls { direction }
            }
            options
            columns(folder(L10n.text("Left Folder"), session.leftRoot),
                    Color.clear.frame(height: 0).accessibilityHidden(true),
                    folder(L10n.text("Right Folder"), session.rightRoot))
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7 * s))
            VStack(spacing: 5 * s) {
                columns(fileHeader, Text(L10n.text(showsSyncControls ? "Action" : "Difference")), fileHeader)
                    .font(.system(size: 11 * s, weight: .medium))
                    .foregroundStyle(.secondary)
                Divider()
                results
            }
            HStack(alignment: .center, spacing: 12 * s) {
                VStack(alignment: .leading, spacing: 3 * s) {
                    if !session.loading && session.error == nil {
                        if plan.unreadable > 0 { Text(L10n.text("Comparison is incomplete.")) }
                        Text(L10n.format("Matching files: %lld of %lld", Int64(session.same),
                                         Int64(session.same + session.rows.count - plan.unreadable)))
                        if showsSyncControls, session.rows.count > plan.unreadable {
                            if !session.usesNativeTransfers && trash == 0 {
                                Text(L10n.format("%@ right%@ · %@ left%@ · %@ skipped",
                                                 plan.toRight.count.formatted(), plan.toRight.sizeSuffix,
                                                 plan.toLeft.count.formatted(), plan.toLeft.sizeSuffix, plan.skipped.formatted()))
                            } else {
                                Text(L10n.format("%@ right%@ · %@ left%@ · %@ to Trash%@ · %@ skipped",
                                                 plan.toRight.count.formatted(), plan.toRight.sizeSuffix,
                                                 plan.toLeft.count.formatted(), plan.toLeft.sizeSuffix,
                                                 trash.formatted(), plan.trash.sizeSuffix, plan.skipped.formatted()))
                            }
                        }
                    }
                }
                .font(.system(size: 12 * s))
                .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.text("Done")) { close() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                if showsSyncControls {
                    Button(confirmTitle) {
                        if trash > 0 { showsTrashConfirmation = true }
                        else { app.runSync(session) }
                    }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                    .disabled(!session.canSynchronize || session.loading || session.error != nil
                              || (!plan.hasActions && !savesChoices && session.newMatches.isEmpty))
                }
            }
        }
        .font(.system(size: 13 * s))
        .padding(24 * s)
        .frame(width: 820 * s)
        .task(id: scope) { await app.loadComparison(session, scope: scope) }
        .onChange(of: session.direction) { session.applyOptions() }
        .onChange(of: session.addsFiles) { session.applyOptions() }
        .onChange(of: session.updatesFiles) { session.applyOptions() }
        .onChange(of: session.trashOrphans) { session.applyOptions() }
        .disabled(showsTrashConfirmation || session.savingHistory)
        .floatingPanel(isPresented: $showsTrashConfirmation) {
            CrossbeltDialog(title: L10n.text("Move orphaned files to Trash?"), confirmTitle: L10n.text("Synchronize"),
                          kind: .destructive, confirm: {
                showsTrashConfirmation = false
                app.runSync(session)
            }) {
                Text(L10n.format("Files to move to Trash: %@", "\(trash)"))
            }
        }
    }
}

// MARK: - Undo for copy and move

extension AppModel {
    func recordTransferUndo(move: Bool, records: [TransferRecord], batch: UUID? = nil,
                            stackChange: (stack: AppModel, removal: UndoStep.DropStackRemoval)? = nil) {
        if let batch { recordBatchPart(batch, records: records); return }
        guard !records.isEmpty else { return }
        let verb = move ? L10n.text("Move") : L10n.text("Copy")
        let title = records.count == 1 ? "\(verb) \"\(records[0].dst.lastPathComponent)\"" : L10n.format("%@ %@ items", "\(verb)", "\(records.count)")
        let work = Self.transferUndoWork(records)
        let stackMove = stackChange.map { change in
            let entriesByPath = Dictionary(grouping: change.removal.entries.map(\.element)) { $0.standardizedFileURL.path }
            var sources: [ObjectIdentifier: [URL]] = [:]
            for (record, action) in zip(records, work.actions) where record.moved {
                var location = record.src.standardizedFileURL
                var matching: [URL] = []
                // Folder merges record the individual children that were moved.
                while location.path != "/" {
                    matching.append(contentsOf: entriesByPath[location.path] ?? [])
                    location.deleteLastPathComponent()
                }
                if !matching.isEmpty { sources[ObjectIdentifier(action)] = matching }
            }
            return UndoStep.DropStackMove(stack: change.stack, removal: change.removal, sources: sources)
        }
        pushUndo(title, retryOnFailure: true, work: work, dropStackMove: stackMove)
    }

    /// Once the last copy or Trash job finishes, the whole run is pushed as one step.
    func recordBatchPart(_ id: UUID, records: [TransferRecord] = [],
                         trashed: [(original: URL, trashed: URL, identity: FileObjectIdentity?)] = []) {
        guard var b = syncBatches[id] else { return }
        b.records.append(contentsOf: records)
        b.trashed.append(contentsOf: trashed)
        b.remaining -= 1
        if b.remaining > 0 { syncBatches[id] = b; return }
        syncBatches[id] = nil
        let total = b.records.count + b.trashed.count
        guard total > 0 else { return }
        let title = total == 1 ? L10n.text("Synchronize 1 item") : L10n.format("Synchronize %@ items", "\(total)")
        let actions = Self.transferUndoWork(b.records).actions + Self.trashUndoWork(b.trashed).actions
        pushUndo(title, retryOnFailure: true, work: FileUndoWork(actions: actions))
    }

    nonisolated static func transferUndoWork(_ records: [TransferRecord], trash: @escaping (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) -> FileUndoWork {
        let fm = FileManager.default
        var recs = records
        var applied = Set(records.indices)
        var previousAtDestination: [URL: Int] = [:]
        let operations = records.indices.map { i in
            let record = records[i]
            let previous = previousAtDestination.updateValue(i, forKey: record.dst)
            // A re-created predecessor has a new identity. Accept it only if this replacement
            // originally displaced that predecessor, and it has actually been applied again.
            let predecessor: Int? = previous.flatMap { index in
                guard let backupIdentity = record.backup?.identity, records[index].destinationIdentity == backupIdentity else { return nil }
                return index
            }
            return FileUndoWork.Operation(describe: { undoing in
                let receipt = recs[i]
                guard undoing else { return FileErrorItem(receipt.src, expected: receipt.sourceIdentity) }
                return FileErrorItem(receipt.dst, expected: receipt.copiedFileVersion == nil ? receipt.destinationIdentity : nil)
            }, undo: {
                let r = recs[i]
                if let version = r.copiedFileVersion {
                    do {
                        try version.undoCopy(at: r.dst, from: r.src, trash: trash)
                        applied.remove(i)
                        return nil
                    } catch { return error.localizedDescription }
                }
                guard let identity = r.destinationIdentity, FileObjectIdentity(at: r.dst) == identity else {
                    return r.moved ? L10n.text("The moved item could not be verified.") : L10n.text("The copy could not be verified.")
                }
                do {
                    if let backup = r.backup {
                        try FileObjectIdentity.require(backup.identity, at: backup.url)
                        try TransferEngine.undoReplacement(r, backup: backup)
                    } else if r.moved {
                        if fm.fileExists(atPath: r.src.path) {
                            return L10n.format("\"%@\" already exists.", "\(r.src.lastPathComponent)")
                        }
                        try fm.createDirectory(at: r.src.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.moveItem(at: r.dst, to: r.src)
                    } else {
                        do { try trash(r.dst) }
                        catch let error as CocoaError where error.code == .featureUnsupported {
                            return L10n.text("This volume has no Trash. The copy was left in place.")
                        }
                    }
                    if r.moved { recs[i].sourceIdentity = FileObjectIdentity(at: r.src) }
                    applied.remove(i)
                    return nil
                } catch { return error.localizedDescription }
            }, redo: {
                let r = recs[i]
                do {
                    try FileObjectIdentity.require(r.sourceIdentity, at: r.src, message: L10n.text("The source item could not be verified."))
                    if let backup = r.backup {
                        let latestIdentity = predecessor.flatMap { applied.contains($0) ? recs[$0].destinationIdentity : nil }
                        try FileObjectIdentity.require(latestIdentity ?? backup.identity, at: r.dst)
                        recs[i].backup = try TransferEngine.replace(r.src, at: r.dst, move: r.moved) {
                            try TransferEngine.copyTree($0, to: $1, moving: r.moved)
                        }
                    } else if r.moved {
                        try fm.moveItem(at: r.src, to: r.dst)
                    } else {
                        try TransferEngine.copyTree(r.src, to: r.dst)
                    }
                    recs[i].destinationIdentity = FileObjectIdentity(at: r.dst)
                    if r.copiedFileVersion != nil {
                        recs[i].copiedFileVersion = try? CopiedFileVersion(at: r.dst)
                    }
                    applied.insert(i)
                    return nil
                } catch { return error.localizedDescription }
            })
        }
        return FileUndoWork(operations: operations)
    }
}

// MARK: - Optimize images

extension AppModel {
    func optimizeImages(_ urls: Set<URL>) {
        let images = urls.filter { FileTools.isImage($0) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !images.isEmpty else { alert = L10n.text("Select one or more image files."); return }
        optimizeURLs = images
    }

    func runOptimize(_ urls: [URL], options: OptimizeOptions) {
        let job = TransferJob(
            title: urls.count == 1 ? L10n.format("Optimizing %@", "\(urls[0].lastPathComponent)") : L10n.format("Optimizing %@ images", "\(urls.count)"),
            canCancel: false
        )
        transfers.enqueue(job)
        Task {
            var done: [OptimizedItem] = []
            var errors: [String] = []
            for (i, url) in urls.enumerated() {
                job.currentName = url.lastPathComponent
                let r = await Task.detached(priority: .userInitiated) { FileTools.optimize(url, options: options) }.value
                if let item = r.item { done.append(item) }
                if let e = r.error { errors.append(e) }
                job.fraction = Double(i + 1) / Double(urls.count)
            }
            job.isFinished = true
            if !done.isEmpty { recordOptimizeUndo(done) }
            refresh()
            if !errors.isEmpty { alert = errors.joined(separator: "\n") }
            try? await Task.sleep(for: .seconds(1))
            transfers.jobs.removeAll { $0.id == job.id }
        }
    }

    private func recordOptimizeUndo(_ done: [OptimizedItem]) {
        let title = done.count == 1 ? L10n.format("Optimize \"%@\"", "\(done[0].original.lastPathComponent)") : L10n.format("Optimize %@ images", "\(done.count)")
        pushUndo(title, work: Self.optimizeUndoWork(done))
    }

    nonisolated private static func optimizeUndoWork(_ done: [OptimizedItem]) -> FileUndoWork {
        let fm = FileManager.default
        func exchange(_ active: URL, with parked: URL?, restoringTo target: URL) throws -> URL {
            guard let saved = try trashWithResult(active) else {
                throw PartialTransferError(message: L10n.format("The Trash did not return a location for %@.", "\(active.lastPathComponent)"))
            }
            if let parked {
                do {
                    try fm.moveItem(at: parked, to: target)
                } catch let restoreError {
                    do { try fm.moveItem(at: saved, to: active) }
                    catch {
                        throw PartialTransferError(message: L10n.format("%@\n%@ is still at %@.", "\(restoreError.localizedDescription)", "\(active.lastPathComponent)", "\(saved.path)"))
                    }
                    throw restoreError
                }
            }
            return saved
        }
        return FileUndoWork(operations: done.map { item in
            var originalInTrash = item.trashedOriginal
            var resultInTrash: URL?
            return FileUndoWork.Operation(describe: { undoing in
                FileErrorItem(item.result, reading: undoing ? item.result : resultInTrash)
            }, undo: {
                do {
                    resultInTrash = try exchange(item.result, with: originalInTrash, restoringTo: item.original)
                    return nil
                } catch { return error.localizedDescription }
            }, redo: {
                guard let resultInTrash else { return L10n.text("The optimized file could not be located in the Trash.") }
                do {
                    if originalInTrash != nil {
                        originalInTrash = try exchange(item.original, with: resultInTrash, restoringTo: item.result)
                    } else {
                        try fm.moveItem(at: resultInTrash, to: item.result)
                    }
                    return nil
                } catch { return error.localizedDescription }
            })
        })
    }
}

struct OptimizeSheet: View {
    let app: AppModel
    let urls: [URL]
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("optimizeSize") private var sizeChoice = 0
    @AppStorage("optimizeCustom") private var custom = 2048
    @AppStorage("optimizeQuality") private var quality = 0.8
    @AppStorage("optimizeSRGB") private var srgb = true
    @AppStorage("optimizeStrip") private var strip = true
    @AppStorage("optimizePalette") private var palette = false
    @AppStorage("optimizeReplace") private var replace = 0

    private var s: CGFloat { UIScale.value(textSize) }

    private var maxSide: Int? {
        switch sizeChoice {
        case 1: return 1920
        case 2: return 1280
        case 3: return max(16, custom)
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16 * s) {
            Text(urls.count == 1 ? L10n.text("Optimize Image") : L10n.format("Optimize %@ Images", "\(urls.count)")).font(.system(size: 22 * s))

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("Size (longest side, never enlarged)")).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    SegmentedChoice(options: [L10n.text("Original"), "1920", "1280", L10n.text("Custom")], selection: $sizeChoice, scale: s, accent: true)
                    if sizeChoice == 3 {
                        TextField("", value: $custom, format: .number.grouping(.never))
                            .textFieldStyle(PathsTextFieldStyle(scale: s))
                            .frame(width: 80 * s)
                        Text(L10n.text("px")).foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.text("Quality")).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((quality * 100).rounded())) %").foregroundStyle(.secondary)
                }
                Slider(value: $quality, in: 0.3...1.0)
                Text(L10n.text("Applies to JPEG, HEIC and WebP.")).font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.text("Convert to sRGB"), isOn: $srgb)
                Toggle(L10n.text("Remove metadata"), isOn: $strip)
                Toggle(L10n.text("Reduce PNG to 256 colors"), isOn: $palette).disabled(!strip)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("Result")).foregroundStyle(.secondary)
                SegmentedChoice(options: [L10n.text("Next to original"), L10n.text("Replace")], selection: $replace, scale: s, accent: true)
                Text(replace == 0 ? L10n.text("Saved as name-web next to each original.")
                                  : L10n.text("The originals are moved to the Trash. You can undo this with ⌘Z."))
                    .font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Spacer()
                Button(L10n.text("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Optimize")) {
                    app.runOptimize(urls, options: OptimizeOptions(maxSide: maxSide, quality: quality, srgb: srgb, strip: strip, replace: replace == 1, pngPalette: palette && strip))
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .toggleStyle(PathsCheckboxStyle(scale: s))
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 460 * s)
    }
}

// MARK: - New project folder from a template

struct ProjectFolder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// 0 = folder in the project, 1 = sub-folder of the folder above it.
    var level = 0
    var on = true
}

struct ProjectTemplate: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var folders: [ProjectFolder]
    var builtIn = false
}

enum ProjectTemplates {
    static let defaults: [ProjectTemplate] = [
        ProjectTemplate(name: L10n.text("Design project"), folders: [
            ProjectFolder(name: L10n.text("01 Brief")),
            ProjectFolder(name: L10n.text("02 Research")),
            ProjectFolder(name: L10n.text("03 Design")),
            ProjectFolder(name: L10n.text("Exports"), level: 1),
            ProjectFolder(name: L10n.text("04 Assets")),
            ProjectFolder(name: L10n.text("05 Delivery")),
            ProjectFolder(name: L10n.text("06 Invoices"), on: false),
        ], builtIn: true),
        ProjectTemplate(name: L10n.text("Web project"), folders: [
            ProjectFolder(name: L10n.text("01 Brief")),
            ProjectFolder(name: L10n.text("02 Content")),
            ProjectFolder(name: L10n.text("03 Design")),
            ProjectFolder(name: L10n.text("04 Development")),
            ProjectFolder(name: L10n.text("05 Assets")),
            ProjectFolder(name: L10n.text("06 Delivery")),
            ProjectFolder(name: L10n.text("07 Invoices"), on: false),
        ], builtIn: true),
        ProjectTemplate(name: L10n.text("Empty"), folders: [], builtIn: true),
    ]

    private static let key = "projectTemplates"

    static func load() -> [ProjectTemplate] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([ProjectTemplate].self, from: data), !list.isEmpty else { return defaults }
        return list
    }

    static func save(_ list: [ProjectTemplate]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func defaultName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        return L10n.text("Client - Project - ") + f.string(from: Date())
    }

    /// Paths of the folders to create, relative to the project folder. A sub-folder is skipped when its parent is off.
    static func plan(_ folders: [ProjectFolder]) -> [String] {
        var out: [String] = []
        var top: String?
        var topOn = true
        for f in folders {
            let n = f.name.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { continue }
            if f.level == 1, let top {
                if topOn && f.on { out.append(top + "/" + n) }
            } else {
                top = n
                topOn = f.on
                if f.on { out.append(n) }
            }
        }
        return out
    }
}

extension AppModel {
    func createProject(name: String, folders: [String]) {
        let pane = active
        guard let directory = pane.fileWriteDirectory, directory.isFileURL,
              fileSystems.allows(.createDirectory, at: directory) else { return }
        let root = directory.appending(path: name)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            for f in folders { try fm.createDirectory(at: root.appending(path: f), withIntermediateDirectories: true) }
            let steps = Self.createdSteps(root)
            pushUndo(L10n.text("New Project Folder"), retryOnFailure: true, work: steps)
            pane.addCreated(root)
        } catch {
            alert = error.localizedDescription
        }
    }
}

struct ProjectFolderSheet: View {
    let app: AppModel
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("projectTemplateIndex") private var selected = 0
    @State private var templates = ProjectTemplates.load()
    @State private var name = ProjectTemplates.defaultName()

    /// The same folder icon the file list shows.
    private static let folderIcon = NSImage(named: NSImage.folderName) ?? NSImage()

    private var s: CGFloat { UIScale.value(textSize) }
    private var idx: Int { min(max(selected, 0), templates.count - 1) }
    private var plan: [String] { ProjectTemplates.plan(templates[idx].folders) }
    private var location: URL? {
        guard let directory = app.active.fileWriteDirectory, directory.isFileURL else { return nil }
        return directory
    }

    private var problem: String? {
        guard let location else { return L10n.text("Open a folder first.") }
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return L10n.text("The name cannot be empty.") }
        if n.contains("/") || n.contains(":") { return L10n.text("The name cannot contain \"/\" or \":\".") }
        if FileManager.default.fileExists(atPath: location.appending(path: n).path) { return L10n.format("\"%@\" already exists in this folder.", "\(n)") }
        if plan.contains(where: { $0.contains(":") }) { return L10n.text("A folder name cannot contain \":\".") }
        if Set(plan).count != plan.count { return L10n.text("Two folders have the same name.") }
        return nil
    }

    private var summary: String {
        switch plan.count {
        case 0: return L10n.text("with no folders")
        case 1: return L10n.text("with 1 folder")
        default: return L10n.format("with %@ folders", "\(plan.count)")
        }
    }

    private func addTemplate() {
        var n = L10n.text("Custom")
        var i = 2
        while templates.contains(where: { $0.name == n }) { n = L10n.format("Custom %@", "\(i)"); i += 1 }
        templates.append(ProjectTemplate(name: n, folders: []))
        selected = templates.count - 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("New Project Folder")).font(.system(size: 22 * s))

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("Template")).foregroundStyle(.secondary)
                SegmentedChoice(options: templates.map(\.name) + [L10n.text("+ New")],
                                selection: Binding(get: { idx }, set: { new in
                                    if new >= templates.count { addTemplate() } else { selected = new }
                                }), scale: s, accent: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("Name")).foregroundStyle(.secondary)
                TextField("", text: $name).textFieldStyle(PathsTextFieldStyle(scale: s))
                Text(L10n.text("Replace Client and Project. The current month is added for you."))
                    .font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.text("Folders to create")).foregroundStyle(.secondary)
                    Spacer()
                    if templates[idx].builtIn {
                        Button(L10n.text("Reset template")) {
                            if var d = ProjectTemplates.defaults.first(where: { $0.name == templates[idx].name }) {
                                d.id = templates[idx].id
                                templates[idx] = d
                            }
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    } else {
                        Button(L10n.text("Delete template")) {
                            templates.remove(at: idx)
                            selected = max(0, idx - 1)
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.red)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    if templates[idx].folders.isEmpty {
                        Text(L10n.text("No folders. Only the project folder is created."))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14 * s).padding(.top, 18 * s)
                    }
                    ScrollViewReader { proxy in
                    List {
                        ForEach($templates[idx].folders) { $f in
                            HStack(spacing: 8) {
                                ProjectCheck(isOn: $f.on, scale: s)
                                Image(nsImage: Self.folderIcon)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 18 * s, height: 18 * s)
                                TextField(L10n.text("Folder name"), text: $f.name).textFieldStyle(.plain)
                                Spacer(minLength: 4)
                                Button {
                                    f.level = f.level == 0 ? 1 : 0
                                } label: {
                                    Image(systemName: f.level == 0 ? "arrow.turn.down.right" : "arrow.turn.up.left")
                                }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .help(f.level == 0 ? L10n.text("Make sub-folder") : L10n.text("Move out of sub-folder"))
                                Button {
                                    let id = f.id
                                    templates[idx].folders.removeAll { $0.id == id }
                                } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .help(L10n.text("Remove from template"))
                            }
                            .padding(.leading, f.level == 1 ? 26 * s : 0)
                            .padding(.vertical, 5 * s)
                            .padding(.horizontal, 5 * s)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        }
                        .onMove { templates[idx].folders.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 0)
                    .padding(.top, templates[idx].folders.isEmpty ? 0 : 7 * s)
                    .frame(maxHeight: .infinity)
                    .onChange(of: templates[idx].folders.count) { old, new in
                        if new > old, let last = templates[idx].folders.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                    }
                    Button(L10n.text("+ Add folder")) {
                        templates[idx].folders.append(ProjectFolder(name: L10n.text("New Folder")))
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.crossbelt)
                    .fixedSize()
                    .layoutPriority(1)
                    .padding(.leading, 38 * s).padding(.bottom, 12 * s)
                }
                .frame(height: 250 * s)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)))
                Text(L10n.text("Click a name to rename, drag to reorder."))
                    .font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("Location")).foregroundStyle(.secondary)
                Text(location.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "")
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 10 * s).padding(.vertical, 6 * s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.03)))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.15)))
                if let problem {
                    Text(problem).foregroundStyle(Color.orange)
                } else {
                    Text(LocalizedStringKey(L10n.format("Creates **%@** %@ in the active pane.",
                                                       name.trimmingCharacters(in: .whitespaces), summary)))
                        .font(.system(size: 12 * s)).foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                Spacer()
                Button(L10n.text("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Create")) {
                    app.createProject(name: name.trimmingCharacters(in: .whitespaces), folders: plan)
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 520 * s)
        .onChange(of: templates) { _, new in ProjectTemplates.save(new) }
    }
}

/// Checkbox of the project template list: filled with the accent colour when on.
private struct ProjectCheck: View {
    @Binding var isOn: Bool
    var scale: CGFloat

    var body: some View {
        Button { isOn.toggle() } label: {
            RoundedRectangle(cornerRadius: 4)
                .fill(isOn ? Color.crossbelt : Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(isOn ? 0 : 0.3), lineWidth: 1))
                .overlay {
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9 * scale, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 16 * scale, height: 16 * scale)
        }
        .buttonStyle(.plain)
    }
}
