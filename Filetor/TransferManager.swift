import SwiftUI
import Observation

@Observable
final class TransferJob: Identifiable {
    let id = UUID()
    let title: String
    let control = TransferControl()
    var fraction: Double = 0
    var currentName = ""
    var isFinished = false
    /// One entry per item of a copy or move (empty for other kinds of jobs).
    var files: [TransferFile] = []
    var doneBytes: Int64 = 0
    var totalBytes: Int64 = 0
    /// Smoothed bytes per second.
    var speed: Double = 0
    var move = false
    /// The user stopped the transfer (or chose Stop in a conflict).
    var wasCancelled = false
    @ObservationIgnored var conflict: ConflictChoice?
    @ObservationIgnored var items: [(src: URL, dstDir: URL)] = []
    @ObservationIgnored var worker: Task<[String], Never>?

    init(title: String) { self.title = title }

    var failedFiles: [TransferFile] { files.filter { $0.state == .failed } }
    var retryableFailures: [TransferFile] { failedFiles.filter(\.failureCanRetry) }
}

final class ConflictRequest: Identifiable {
    let id = UUID()
    let jobID: UUID
    let info: ConflictInfo
    let continuation: CheckedContinuation<ConflictAnswer, Never>
    init(jobID: UUID, info: ConflictInfo, continuation: CheckedContinuation<ConflictAnswer, Never>) {
        self.jobID = jobID
        self.info = info
        self.continuation = continuation
    }
}

@Observable
final class TransferManager {
    var jobs: [TransferJob] = []
    private var queue: [ConflictRequest] = []
    private let fileSystems: FileSystems

    init(fileSystems: FileSystems) { self.fileSystems = fileSystems }

    var onStart: (() -> Void)?
    var onFinished: ((Set<FileReference>) -> Void)?
    var onError: ((String) -> Void)?
    var onCompleted: ((_ move: Bool, _ records: [TransferRecord], _ batch: UUID?) -> Void)?

    var pending: ConflictRequest? { queue.first }
    var hasActive: Bool { jobs.contains { !$0.isFinished } }
    /// A finished transfer that left failed items stays in the list until it is retried or dismissed.
    var hasFailed: Bool { jobs.contains { $0.isFinished && !$0.failedFiles.isEmpty } }
    var showsIndicator: Bool { hasActive || hasFailed }
    var overall: Double {
        let active = jobs.filter { !$0.isFinished }
        guard !active.isEmpty else { return 0 }
        return active.map(\.fraction).reduce(0, +) / Double(active.count)
    }

    func start(items: [(src: URL, dstDir: URL)], move: Bool, conflict: ConflictChoice? = nil, batch: UUID? = nil) {
        guard !items.isEmpty else { return }
        let verb = move ? "Moving" : "Copying"
        let what = items.count == 1 ? items[0].src.lastPathComponent : "\(items.count) items"
        let folders = Set(items.map { FileReference($0.dstDir) })
        let title = folders.count == 1 ? "\(verb) \(what) to \(items[0].dstDir.lastPathComponent)" : "\(verb) \(what)"
        let job = TransferJob(title: title)
        job.move = move
        job.conflict = conflict
        job.items = items
        jobs.append(job)
        onStart?()

        let engine = TransferEngine(fileSystems: fileSystems, move: move, control: job.control, preset: conflict) { [weak self, weak job] info in
            guard let self, let job else { return ConflictAnswer(choice: .stop, applyToAll: false) }
            return await self.askUser(info, for: job)
        }
        let pairs = items
        let portable = pairs.contains { !$0.src.isFileURL || !$0.dstDir.isFileURL }
        let worker = Task.detached(priority: .userInitiated) { await engine.run(items: pairs) }
        job.worker = worker

        Task { [weak self] in
            // Poll shared progress while the engine works in the background.
            let poller = Task { @MainActor in
                var lastDone: Int64 = 0
                var lastTime = Date()
                while !Task.isCancelled {
                    let s = job.control.snapshot
                    if portable {
                        // Count each top-level item once, including folders still being measured.
                        let completed = s.files.reduce(0.0) { count, file in
                            switch file.state {
                            case .done, .failed, .cancelled: return count + 1
                            case .active:
                                return file.sizeIsEstimated ? count : count + min(Double(file.done) / Double(max(1, file.size)), 1)
                            case .waiting: return count
                            }
                        }
                        job.fraction = completed / Double(max(1, s.files.count))
                    } else {
                        job.fraction = min(Double(s.done) / Double(max(1, s.total)), 1)
                    }
                    job.currentName = s.name
                    job.doneBytes = s.done
                    job.totalBytes = s.total
                    if job.files != s.files { job.files = s.files }
                    let now = Date()
                    let dt = now.timeIntervalSince(lastTime)
                    if dt >= 0.5 {
                        let instant = Double(s.done - lastDone) / dt
                        job.speed = job.speed == 0 ? instant : job.speed * 0.7 + instant * 0.3
                        lastDone = s.done
                        lastTime = now
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let failures = await worker.value
            job.worker = nil
            poller.cancel()
            let last = job.control.snapshot
            job.files = last.files
            job.doneBytes = last.done
            job.totalBytes = last.total
            job.speed = 0
            job.fraction = 1
            job.wasCancelled = job.control.cancelled
            job.isFinished = true
            var affected = Set(folders)
            if move { affected.formUnion(pairs.map { FileReference($0.src.deletingLastPathComponent()) }) }
            self?.onFinished?(affected)
            if !engine.records.isEmpty || batch != nil { self?.onCompleted?(move, engine.records, batch) }
            if !failures.isEmpty {
                self?.onError?(failures.joined(separator: "\n"))
            }
            // A transfer with failed items stays in the list so it can be retried.
            // A cancelled one stays a few seconds, so the list says what was already copied.
            if job.failedFiles.isEmpty {
                try? await Task.sleep(for: .seconds(job.wasCancelled ? 6 : 1))
                self?.jobs.removeAll { $0.id == job.id }
            }
        }
    }

    func cancel(_ job: TransferJob) {
        job.control.cancelled = true
        job.worker?.cancel()
        if let index = queue.firstIndex(where: { $0.jobID == job.id }) {
            let request = queue.remove(at: index)
            request.continuation.resume(returning: ConflictAnswer(choice: .stop, applyToAll: false))
        }
    }

    func dismiss(_ job: TransferJob) {
        jobs.removeAll { $0.id == job.id }
    }

    /// Retry starts a fresh attempt, so keep partial outcomes in the original job.
    func retry(_ job: TransferJob) {
        guard job.isFinished else { return }
        let retryIDs = Set(job.retryableFailures.map(\.id))
        let again = job.items.enumerated().filter { retryIDs.contains($0.offset) }.map(\.element)
        guard !again.isEmpty else { return }
        job.files.removeAll { retryIDs.contains($0.id) }
        if job.failedFiles.isEmpty { dismiss(job) }
        start(items: again, move: job.move, conflict: job.conflict)
    }

    private func askUser(_ info: ConflictInfo, for job: TransferJob) async -> ConflictAnswer {
        guard !job.control.cancelled else { return ConflictAnswer(choice: .stop, applyToAll: false) }
        return await withCheckedContinuation { cont in
            queue.append(ConflictRequest(jobID: job.id, info: info, continuation: cont))
        }
    }

    func answer(_ request: ConflictRequest, choice: ConflictChoice, applyToAll: Bool) {
        guard queue.first === request else { return }
        let req = queue.removeFirst()
        req.continuation.resume(returning: ConflictAnswer(choice: choice, applyToAll: applyToAll))
    }
}

// MARK: - Views

struct ConflictSheet: View {
    let request: ConflictRequest
    let manager: TransferManager
    @State private var applyToAll = false

    private func describe(isDir: Bool, size: Int64, date: Date?) -> String {
        let s = isDir ? "Folder" : ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        let d = date?.formatted(date: .abbreviated, time: .shortened) ?? ""
        return d.isEmpty ? s : "\(s), \(d)"
    }

    private func itemRow(_ label: String, url: URL, isDirectory: Bool, size: Int64, date: Date?) -> some View {
        HStack(spacing: 8) {
            FileDialogIcon(file: url, isDirectory: isDirectory, iconURL: url)
            Text(label + ": " + describe(isDir: isDirectory, size: size, date: date))
        }
    }

    var body: some View {
        let i = request.info
        VStack(alignment: .leading, spacing: 12) {
            Text("\"\(i.name)\" already exists in this location.")
                .font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                itemRow("Existing", url: i.dst, isDirectory: i.dstIsDir, size: i.dstSize, date: i.dstDate)
                itemRow("New", url: i.src, isDirectory: i.srcIsDir, size: i.srcSize, date: i.srcDate)
            }
            .foregroundStyle(.secondary)

            if i.canReplace && !i.replacementIsUndoable {
                Text("Replacing this item cannot be undone.")
                    .foregroundStyle(.secondary)
            }

            Toggle("Apply to all", isOn: $applyToAll)

            HStack {
                Button("Stop") { manager.answer(request, choice: .stop, applyToAll: false) }
                Spacer()
                Button("Skip") { manager.answer(request, choice: .skip, applyToAll: applyToAll) }
                Button("Keep Both") { manager.answer(request, choice: .keepBoth, applyToAll: applyToAll) }
                if i.srcIsDir && i.dstIsDir {
                    Button("Merge") { manager.answer(request, choice: .merge, applyToAll: applyToAll) }
                }
                if i.canReplace {
                    Button("Replace") { manager.answer(request, choice: .replace, applyToAll: applyToAll) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled()
    }
}

/// The transfer list as a card in the top right corner of the window (under the toolbar indicator).
struct TransfersOverlay: View {
    let app: AppModel
    @AppStorage("textSize") private var textSize = 1

    var body: some View {
        let toolbarHeight = CustomToolbar.height(scale: UIScale.value(textSize), showLabels: app.toolbarModel.showLabels)
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.001)
                .onTapGesture { app.showTransfers = false }
            TransferList(manager: app.transfers) { app.showTransfers = false }
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
            .padding(.top, toolbarHeight + 4)
            .padding(.trailing, 14)
        }
    }
}

struct TransferList: View {
    let manager: TransferManager
    let close: () -> Void
    @AppStorage("textSize") private var textSize = 1
    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        let jobs = manager.jobs.filter { !$0.isFinished } + manager.jobs.filter(\.isFinished)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transfers").font(.system(size: 14 * s, weight: .medium))
                Spacer(minLength: 8)
                Text(summary).font(.system(size: 12 * s)).foregroundStyle(.secondary)
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 10 * s, weight: .semibold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Hide Transfers")
                    .help("Hide Transfers")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            ForEach(jobs.prefix(5)) { job in
                Divider()
                TransferJobView(job: job, manager: manager)
            }
            if manager.jobs.count > 5 {
                Divider()
                Text("\(manager.jobs.count - 5) more transfers")
                    .font(.system(size: 12 * s))
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
        }
        .frame(width: 380 * s)
    }

    private var summary: String {
        let active = manager.jobs.filter { !$0.isFinished }.count
        let failed = manager.jobs.filter { $0.isFinished && !$0.failedFiles.isEmpty }.count
        var parts: [String] = []
        if active > 0 { parts.append("\(active) active") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: ", ")
    }
}

private func formatBytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

private struct ThinBar: View {
    let value: Double
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 2).fill(Color.primary.opacity(0.1))
                RoundedRectangle(cornerRadius: height / 2).fill(Color.filetor)
                    .frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: height)
    }
}

private struct TransferJobView: View {
    let job: TransferJob
    let manager: TransferManager
    @AppStorage("textSize") private var textSize = 1
    private var s: CGFloat { UIScale.value(textSize) }

    /// A stopped transfer without failures shows only its title and one line of text.
    private var isCancelledOnly: Bool { job.isFinished && job.wasCancelled && failed == 0 }

    private var failed: Int { job.failedFiles.count }
    private var doneCount: Int { job.files.filter { $0.state == .done }.count }

    /// Failed, running, the last two finished and the next three waiting items, in their own order.
    private var visibleFiles: [TransferFile] {
        let waiting = job.files.filter { $0.state == .waiting }
        let finished = job.files.filter { $0.state == .done }
        var ids = Set(job.files.filter { $0.state == .failed || $0.state == .active || $0.state == .cancelled }.map(\.id))
        ids.formUnion(finished.suffix(2).map(\.id))
        ids.formUnion(waiting.prefix(3).map(\.id))
        return job.files.filter { ids.contains($0.id) }
    }

    private var hiddenWaiting: Int {
        max(job.files.filter { $0.state == .waiting }.count - 3, 0)
    }

    private var timeLeft: String {
        guard job.speed > 1, job.totalBytes > job.doneBytes, !hasIncompleteByteTotal else { return "" }
        let seconds = Double(job.totalBytes - job.doneBytes) / job.speed
        if seconds < 60 { return "<1 min" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) m"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(job.title)
                    .font(.system(size: 14 * s, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if job.isFinished {
                    if failed > 0 {
                        if !job.retryableFailures.isEmpty {
                            Button("Retry") { manager.retry(job) }
                                .buttonStyle(.link)
                                .font(.system(size: 12 * s))
                        }
                        Button { manager.dismiss(job) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Dismiss")
                    }
                } else {
                    Button { manager.cancel(job) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Cancel")
                }
            }
            if !job.isFinished {
                ThinBar(value: job.fraction)
                    .padding(.vertical, 2)
            }
            if !job.files.isEmpty {
                HStack(spacing: 8) {
                    if job.isFinished {
                        if failed > 0 {
                            Text("\(failed) of \(job.files.count) failed").foregroundStyle(.red)
                        } else if job.wasCancelled {
                            Text("Cancelled, \(doneCount) of \(job.files.count) files \(job.move ? "moved" : "copied")")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Finished").foregroundStyle(.secondary)
                        }
                    } else {
                        Text(activeSummary)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(activeSummary)
                        Text(job.speed > 1 ? formatBytes(Int64(job.speed)) + "/s" : "")
                            .frame(width: 76 * s, alignment: .trailing)
                        Text(timeLeft)
                            .frame(width: 56 * s, alignment: .trailing)
                            .help(timeLeft.isEmpty ? "" : "\(timeLeft) left")
                    }
                }
                .font(.system(size: 12 * s))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .monospacedDigit()
                .frame(height: 17 * s, alignment: .leading)
                if !isCancelledOnly {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(visibleFiles) { file in
                            TransferFileRow(file: file, move: job.move)
                        }
                        if hiddenWaiting > 0 {
                            Text("\(hiddenWaiting) more waiting")
                                .font(.system(size: 12 * s))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 26)
                                .padding(.vertical, 3)
                        }
                    }
                    .padding(.top, 4)
                }
            } else if !job.isFinished || job.wasCancelled {
                Text(job.wasCancelled ? "Cancelled" : job.currentName)
                    .font(.system(size: 12 * s))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(12)
    }

    private var activeSummary: String {
        let files = "\(doneCount)/\(job.files.count) files"
        if job.files.contains(where: { $0.state == .active && $0.sizeIsEstimated }) {
            return job.files.count == 1 ? "Calculating size…" : "\(files) · Calculating size…"
        }
        guard job.totalBytes > 0 else { return job.files.count == 1 ? "Preparing…" : files }
        let done = job.doneBytes > 0 ? formatBytes(job.doneBytes) : "0 B"
        let bytes = hasIncompleteByteTotal ? "\(done) transferred" : "\(done) of \(formatBytes(job.totalBytes))"
        return job.files.count == 1 ? bytes : "\(files) · \(bytes)"
    }

    private var hasIncompleteByteTotal: Bool {
        job.files.contains { file in
            (file.state == .waiting && file.size == 0) || (file.state == .active && file.sizeIsEstimated)
        }
    }
}

private struct TransferFileRow: View {
    let file: TransferFile
    let move: Bool
    @AppStorage("textSize") private var textSize = 1
    private var s: CGFloat { UIScale.value(textSize) }

    private var trailing: String {
        switch file.state {
        case .active:
            if file.sizeIsEstimated { return file.done > 0 ? formatBytes(file.done) : "" }
            return file.size > 0 ? "\(Int(min(Double(file.done) / Double(file.size), 1) * 100))%" : ""
        case .failed:
            return move ? "Not moved" : "Not copied"
        case .cancelled:
            return "Cancelled"
        case .waiting:
            return file.size > 0 ? formatBytes(file.size) : ""
        case .done:
            return formatBytes(file.size)
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch file.state {
        case .done:
            Image(systemName: "checkmark").font(.system(size: 12 * s)).foregroundStyle(.secondary)
        case .active:
            ProgressView().controlSize(.mini)
        case .waiting:
            Circle().stroke(Color.primary.opacity(0.3), lineWidth: 1).frame(width: 11, height: 11)
        case .failed:
            Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
        case .cancelled:
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            icon.frame(width: 18, height: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(file.state == .waiting || file.state == .cancelled ? Color.secondary : Color.primary)
                if file.state == .active {
                    ThinBar(value: Double(file.done) / Double(max(file.size, 1)), height: 3)
                }
                if file.state == .failed, let message = file.message {
                    Text(message).font(.system(size: 12 * s)).foregroundStyle(.red)
                }
            }
            Spacer(minLength: 8)
            Text(trailing)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12 * s))
        .padding(.vertical, 3)
    }
}
