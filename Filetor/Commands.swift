import SwiftUI
import AppKit
import CryptoKit

// MARK: - Report model (Find Duplicates, Compare Folders)

nonisolated struct ReportRow: Identifiable, Sendable {
    let id = UUID()
    var text: String
    var url: URL?
    var trashable = false
}

nonisolated struct ReportSection: Identifiable, Sendable {
    let id = UUID()
    var title: String
    var rows: [ReportRow]
}

nonisolated struct Report: Sendable {
    var title: String
    var summary: String
    var sections: [ReportSection]
}

// MARK: - Folder analysis (runs off the main thread)

nonisolated enum FolderAnalysis {
    struct Entry { let url: URL; let size: Int64; let date: Date }

    static let rowLimit = 300

    static func scan(_ root: URL) -> [String: Entry] {
        var out: [String: Entry] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return out }
        let base = root.standardizedFileURL.path
        for case let url as URL in en {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.path
            let rel = full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : url.lastPathComponent
            out[rel] = Entry(url: url, size: Int64(v.fileSize ?? 0), date: v.contentModificationDate ?? .distantPast)
        }
        return out
    }

    static func hash(_ url: URL) -> String? {
        guard let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.close() }
        var h = SHA256()
        while true {
            guard let d = try? f.read(upToCount: 1 << 20), !d.isEmpty else { break }
            h.update(data: d)
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func rows(_ items: [(String, URL)], trashable: Bool = false) -> [ReportRow] {
        var list = items.prefix(rowLimit).map { ReportRow(text: $0.0, url: $0.1, trashable: trashable) }
        if items.count > rowLimit { list.append(ReportRow(text: L10n.format("… and %@ more", "\(items.count - rowLimit)"))) }
        return list
    }

    static func duplicates(_ root: URL) -> Report {
        let files = scan(root)
        var bySize: [Int64: [String]] = [:]
        for (rel, e) in files where e.size > 0 { bySize[e.size, default: []].append(rel) }

        var sections: [ReportSection] = []
        var wasted: Int64 = 0
        for (size, rels) in bySize where rels.count > 1 {
            var byHash: [String: [String]] = [:]
            for rel in rels {
                if let h = hash(files[rel]!.url) { byHash[h, default: []].append(rel) }
            }
            for (_, group) in byHash where group.count > 1 {
                let sorted = group.sorted()
                wasted += size * Int64(sorted.count - 1)
                let sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                sections.append(ReportSection(
                    title: L10n.format("%@ · %@ · %@ copies", "\(URL(filePath: sorted[0]).lastPathComponent)", "\(sizeText)", "\(sorted.count)"),
                    rows: sorted.map { ReportRow(text: $0, url: files[$0]!.url, trashable: true) }))
            }
        }
        sections.sort { $0.title < $1.title }
        let name = root.lastPathComponent.isEmpty ? "/" : root.lastPathComponent
        if sections.isEmpty {
            return Report(title: L10n.text("Find Duplicates"), summary: L10n.format("No duplicate files found in %@.", "\(name)"), sections: [])
        }
        let w = ByteCountFormatter.string(fromByteCount: wasted, countStyle: .file)
        return Report(title: L10n.text("Find Duplicates"),
                      summary: L10n.format("%@ groups of identical files in %@. Removing the extra copies frees %@.", "\(sections.count)", "\(name)", "\(w)"),
                      sections: sections)
    }

    static func compare(_ left: URL, _ right: URL) -> Report {
        let l = scan(left), r = scan(right)
        var leftOnly: [(String, URL)] = [], rightOnly: [(String, URL)] = [], different: [(String, URL)] = []
        var same = 0
        for (rel, e) in l {
            if let o = r[rel] {
                if e.size != o.size || abs(e.date.timeIntervalSince(o.date)) > 2 { different.append((rel, e.url)) } else { same += 1 }
            } else {
                leftOnly.append((rel, e.url))
            }
        }
        for (rel, e) in r where l[rel] == nil { rightOnly.append((rel, e.url)) }
        let sort: ((String, URL), (String, URL)) -> Bool = { $0.0 < $1.0 }
        var sections: [ReportSection] = []
        if !leftOnly.isEmpty { sections.append(ReportSection(title: L10n.format("Only in left pane (%@)", "\(leftOnly.count)"), rows: rows(leftOnly.sorted(by: sort)))) }
        if !rightOnly.isEmpty { sections.append(ReportSection(title: L10n.format("Only in right pane (%@)", "\(rightOnly.count)"), rows: rows(rightOnly.sorted(by: sort)))) }
        if !different.isEmpty { sections.append(ReportSection(title: L10n.format("Different size or date (%@)", "\(different.count)"), rows: rows(different.sorted(by: sort)))) }
        let summary = sections.isEmpty
            ? L10n.format("The folders match: %@ files are the same.", "\(same)")
            : L10n.format("%@ files are the same.", "\(same)")
        return Report(title: L10n.text("Compare Folders"), summary: summary, sections: sections)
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

    func open(_ urls: Set<URL>, with appURL: URL) {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return }
        NSWorkspace.shared.open(Array(urls), withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    func findDuplicates() {
        guard let root = active.fileDirectory, root.isFileURL else { return }
        report = Report(title: L10n.text("Find Duplicates"), summary: L10n.text("Scanning…"), sections: [])
        Task {
            let result = await Task.detached { FolderAnalysis.duplicates(root) }.value
            if report != nil { report = result }
        }
    }

    func compareFolders() {
        guard dual else {
            alert = L10n.text("Open the second pane to compare folders.")
            return
        }
        guard let (left, right) = filePaneDirectories, left.isFileURL, right.isFileURL else { return }
        report = Report(title: L10n.text("Compare Folders"), summary: L10n.text("Comparing…"), sections: [])
        Task {
            let result = await Task.detached { FolderAnalysis.compare(left, right) }.value
            if report != nil { report = result }
        }
    }

    func trashFromReport(_ row: ReportRow) {
        guard let url = row.url else { return }
        trash([url])
        guard var r = report else { return }
        for i in r.sections.indices { r.sections[i].rows.removeAll { $0.id == row.id } }
        r.sections.removeAll { $0.rows.count < 2 && $0.title.contains("copies") }
        report = r
    }
}

// MARK: - Result panel

struct ReportPanel: View {
    let app: AppModel
    @Environment(\.closePanel) private var close
    @AppStorage("textSize") private var textSize = 1
    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        let report = app.report
        VStack(alignment: .leading, spacing: 14) {
            Text(report?.title ?? "").font(.system(size: 22 * s))
            Text(report?.summary ?? "").foregroundStyle(.secondary)
            if let sections = report?.sections, !sections.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14 * s) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 4 * s) {
                                Text(section.title).fontWeight(.semibold)
                                ForEach(section.rows) { row in
                                    HStack(spacing: 8) {
                                        Text(row.text).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        if let url = row.url {
                                            Button(L10n.text("Show")) { app.active.navigate(to: url.deletingLastPathComponent()); close() }
                                                .buttonStyle(.plain).foregroundStyle(Color.filetor)
                                            if row.trashable {
                                                Button(L10n.text("Trash")) { app.trashFromReport(row) }
                                                    .buttonStyle(.plain).foregroundStyle(Color.filetor)
                                            }
                                        }
                                    }
                                    .font(.system(size: 12.5 * s))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 380 * s)
            }
            HStack {
                if report?.title == L10n.text("Compare Folders"), report?.sections.isEmpty == false {
                    Button(L10n.text("Synchronize…")) { close(); app.synchronize() }
                        .buttonStyle(PathsButtonStyle(scale: s, prominent: false))
                }
                Spacer()
                Button(L10n.text("Done")) { close() }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .background { Button("") { close() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0) }
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 640 * s)
    }
}

// MARK: - Synchronize

nonisolated struct SyncSide: Sendable {
    let url: URL
    let size: Int64
    let date: Date
}

nonisolated enum SyncAction: Sendable { case toRight, toLeft, skip }

nonisolated enum SyncDirection: String, CaseIterable, Sendable {
    case both = "Both ways", leftToRight = "Left to right", rightToLeft = "Right to left"
}

nonisolated struct SyncRow: Identifiable, Sendable {
    let rel: String
    let left: SyncSide?
    let right: SyncSide?
    var action: SyncAction = .skip
    var id: String { rel }
    var isOneSided: Bool { left == nil || right == nil }

    func defaultAction(_ d: SyncDirection) -> SyncAction {
        switch (left, right) {
        case (.some, nil): return d == .rightToLeft ? .skip : .toRight
        case (nil, .some): return d == .leftToRight ? .skip : .toLeft
        case (let l?, let r?):
            if abs(l.date.timeIntervalSince(r.date)) <= 2 { return .skip }
            let leftNewer = l.date > r.date
            switch d {
            case .both: return leftNewer ? .toRight : .toLeft
            case .leftToRight: return leftNewer ? .toRight : .skip
            case .rightToLeft: return leftNewer ? .skip : .toLeft
            }
        default: return .skip
        }
    }

    /// The actions a click on the pill cycles through.
    var choices: [SyncAction] {
        if left != nil && right != nil { return [.toRight, .toLeft, .skip] }
        return left != nil ? [.toRight, .skip] : [.toLeft, .skip]
    }
}

nonisolated extension FolderAnalysis {
    static func syncRows(_ leftRoot: URL, _ rightRoot: URL) -> [SyncRow] {
        let l = scan(leftRoot), r = scan(rightRoot)
        var rows: [SyncRow] = []
        for rel in Set(l.keys).union(r.keys) {
            let le = l[rel].map { SyncSide(url: $0.url, size: $0.size, date: $0.date) }
            let re = r[rel].map { SyncSide(url: $0.url, size: $0.size, date: $0.date) }
            if let a = le, let b = re, a.size == b.size, abs(a.date.timeIntervalSince(b.date)) <= 2 { continue }
            rows.append(SyncRow(rel: rel, left: le, right: re))
        }
        return rows.sorted { $0.rel.localizedStandardCompare($1.rel) == .orderedAscending }
    }
}

@Observable
final class SyncSession {
    let leftRoot: URL
    let rightRoot: URL
    var rows: [SyncRow] = []
    var loading = true
    var direction = SyncDirection.both

    init(left: URL, right: URL) { leftRoot = left; rightRoot = right }

    func applyDirection() {
        for i in rows.indices { rows[i].action = rows[i].defaultAction(direction) }
    }

    func cycle(_ id: String) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        let c = rows[i].choices
        let at = c.firstIndex(of: rows[i].action) ?? c.count - 1
        rows[i].action = c[(at + 1) % c.count]
    }

    func count(_ a: SyncAction) -> Int { rows.filter { $0.action == a }.count }
}

extension AppModel {
    func synchronize() {
        guard dual else {
            alert = L10n.text("Open the second pane to synchronize folders.")
            return
        }
        guard let (left, right) = localSyncDirectories else { return }
        guard left.standardizedFileURL != right.standardizedFileURL else {
            alert = L10n.text("Both panes show the same folder.")
            return
        }
        let session = SyncSession(left: left, right: right)
        sync = session
        Task {
            let rows = await Task.detached { FolderAnalysis.syncRows(left, right) }.value
            guard sync === session else { return }
            session.rows = rows
            session.applyDirection()
            session.loading = false
        }
    }

    func runSync(_ session: SyncSession) {
        func items(_ action: SyncAction) -> [(src: URL, dstDir: URL)] {
            var out: [(src: URL, dstDir: URL)] = []
            for row in session.rows where row.action == action {
                guard let src = action == .toRight ? row.left?.url : row.right?.url else { continue }
                let root = action == .toRight ? session.rightRoot : session.leftRoot
                let dir = root.appending(path: row.rel).deletingLastPathComponent()
                do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
                catch { alert = error.localizedDescription; continue }
                out.append((src: src, dstDir: dir))
            }
            return out
        }
        let right = items(.toRight), left = items(.toLeft)
        sync = nil
        // Both directions are one undo step.
        let batch = UUID()
        syncBatches[batch] = SyncBatchState(remaining: (right.isEmpty ? 0 : 1) + (left.isEmpty ? 0 : 1))
        transfers.start(items: right, move: false, conflict: .replace, batch: batch)
        transfers.start(items: left, move: false, conflict: .replace, batch: batch)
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
    private var s: CGFloat { UIScale.value(textSize) }

    private func size(_ side: SyncSide?) -> String {
        side.map { ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file) } ?? "--"
    }
    private func date(_ side: SyncSide?) -> String {
        side.map { $0.date.formatted(.dateTime.day().month(.abbreviated).year()) } ?? "--"
    }
    private func arrow(_ a: SyncAction) -> String {
        switch a {
        case .toRight: return "→"
        case .toLeft: return "←"
        case .skip: return L10n.text("Skip")
        }
    }

    private func columns(_ path: some View, _ ls: some View, _ ld: some View, _ act: some View,
                         _ rs: some View, _ rd: some View) -> some View {
        HStack(spacing: 10) {
            path.frame(maxWidth: .infinity, alignment: .leading)
            ls.frame(width: 70 * s, alignment: .trailing)
            ld.frame(width: 110 * s, alignment: .leading)
            act.frame(width: 88 * s)
            rs.frame(width: 70 * s, alignment: .trailing)
            rd.frame(width: 110 * s, alignment: .leading)
        }
    }

    private func section(_ title: String, _ rows: [SyncRow]) -> some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            if !rows.isEmpty {
                Text("\(title) (\(rows.count))").fontWeight(.semibold).padding(.vertical, 4 * s)
                ForEach(rows) { row in
                    columns(
                        Text(row.rel).lineLimit(1).truncationMode(.middle),
                        Text(size(row.left)),
                        Text(date(row.left)).foregroundStyle(.secondary),
                        Button { session.cycle(row.id) } label: {
                            Text(arrow(row.action))
                                .frame(minWidth: 52 * s)
                                .padding(.vertical, 2 * s)
                                .background(row.action == .skip ? Color.primary.opacity(0.07) : Color.filetor.opacity(0.16),
                                            in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain),
                        Text(size(row.right)),
                        Text(date(row.right)).foregroundStyle(.secondary)
                    )
                    .font(.system(size: 12.5 * s))
                }
            }
        }
    }

    var body: some View {
        let toRight = session.count(.toRight), toLeft = session.count(.toLeft)
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Synchronize")).font(.system(size: 22 * s))
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.format("Left: %@", "\(session.leftRoot.path)"))
                Text(L10n.format("Right: %@", "\(session.rightRoot.path)"))
            }
            .font(.system(size: 12.5 * s))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)

            HStack {
                Text(L10n.text("Direction"))
                Picker("", selection: Binding(get: { session.direction },
                                              set: { session.direction = $0; session.applyDirection() })) {
                    ForEach(SyncDirection.allCases, id: \.self) { Text(L10n.text($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            if session.loading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L10n.text("Comparing…")).foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 80 * s)
            } else if session.rows.isEmpty {
                Text(L10n.text("The folders are already in sync.")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80 * s)
            } else {
                columns(Text(L10n.text("Path")), Text(L10n.text("Left size")), Text(L10n.text("Left modified")), Text(L10n.text("Action")),
                        Text(L10n.text("Right size")), Text(L10n.text("Right modified")))
                    .font(.system(size: 12 * s))
                    .foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2 * s) {
                        section(L10n.text("Only on one side"), session.rows.filter(\.isOneSided))
                        section(L10n.text("Different"), session.rows.filter { !$0.isOneSided })
                    }
                }
                .frame(height: 320 * s)
                Text(L10n.text("Newer files replace older ones, and replaced files are moved to the Trash. Nothing is deleted."))
                    .font(.system(size: 12 * s))
                    .foregroundStyle(.secondary)
            }

            HStack {
                if !session.loading && !session.rows.isEmpty {
                    Text(L10n.format("%@ copy to the right, %@ copy to the left, %@ skipped", "\(toRight)", "\(toLeft)", "\(session.count(.skip))"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.text("Cancel")) { close() }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: false))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Synchronize")) { app.runSync(session) }
                    .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.loading || toRight + toLeft == 0)
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 860 * s)
    }
}

// MARK: - Undo for copy and move

extension AppModel {
    func recordTransferUndo(move: Bool, records: [TransferRecord], batch: UUID? = nil) {
        if let batch { recordBatchPart(batch, records: records); return }
        guard !records.isEmpty else { return }
        let verb = move ? L10n.text("Move") : L10n.text("Copy")
        let title = records.count == 1 ? "\(verb) \"\(records[0].dst.lastPathComponent)\"" : L10n.format("%@ %@ items", "\(verb)", "\(records.count)")
        pushUndo(title, retryOnFailure: true, work: Self.transferUndoWork(records))
    }

    /// One finished transfer of a Synchronize run. When the last one is in, the whole run is pushed as one step.
    private func recordBatchPart(_ id: UUID, records: [TransferRecord]) {
        guard var b = syncBatches[id] else { return }
        b.records.append(contentsOf: records)
        b.remaining -= 1
        if b.remaining > 0 { syncBatches[id] = b; return }
        syncBatches[id] = nil
        let total = b.records.count
        guard total > 0 else { return }
        let title = total == 1 ? L10n.text("Synchronize 1 item") : L10n.format("Synchronize %@ items", "\(total)")
        pushUndo(title, retryOnFailure: true, work: Self.transferUndoWork(b.records))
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

// MARK: - Convert dialog

struct ConvertSheet: View {
    let app: AppModel
    let urls: Set<URL>
    @Environment(\.closePanel) private var dismiss
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("convertFormat") private var format = 0

    private var s: CGFloat { UIScale.value(textSize) }
    private let formats: [(name: String, fmt: String, ext: String)] = {
        var list = [("PNG", "png", "png"), ("JPEG", "jpeg", "jpg"), ("HEIC", "heic", "heic"), ("TIFF", "tiff", "tiff")]
        if FileTools.canWriteWebP { list.append(("WebP", "webp", "webp")) }
        return list
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 16 * s) {
            Text(urls.count == 1 ? L10n.text("Convert Image") : L10n.format("Convert %@ Images", "\(urls.count)")).font(.system(size: 22 * s))
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("Format")).foregroundStyle(.secondary)
                SegmentedChoice(options: formats.map(\.name), selection: $format, scale: s, accent: true)
                Text(L10n.text("Saved next to each original. The originals stay untouched."))
                    .font(.system(size: 12 * s)).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Spacer()
                Button(L10n.text("Cancel")) { dismiss() }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Convert")) {
                    let f = formats[min(max(format, 0), formats.count - 1)]
                    app.convertImages(urls, format: f.fmt, ext: f.ext)
                    dismiss()
                }
                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .font(.system(size: 13 * s))
        .padding(28)
        .frame(width: 400 * s)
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
                    .buttonStyle(.plain).foregroundStyle(Color.filetor)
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
                .fill(isOn ? Color.filetor : Color(nsColor: .controlBackgroundColor))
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
