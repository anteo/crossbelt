import SwiftUI
import Observation

@Observable
final class TransferJob: Identifiable {
    typealias Completion = (TransferJob, [TransferRecord]) -> Void

    let id = UUID()
    let title: String
    let canCancel: Bool
    let indeterminate: Bool
    let operationItemCount: Int
    let control = TransferControl()
    fileprivate(set) var showsProgress = false
    var fraction: Double = 0
    var currentName = ""
    var isFinished = false
    /// One entry per item of a copy or move (empty for other kinds of jobs).
    var files: [TransferFile] = []
    var doneBytes: Int64 = 0
    var totalBytes: Int64 = 0
    /// Smoothed bytes per second.
    var speed: Double = 0
    var activeFile: TransferFile?
    var activeFileSpeed: Double = 0
    var stageProgress: TransferStageProgress? {
        didSet { if stageProgress != nil { reportsProgressByStage = true } }
    }
    private(set) var reportsProgressByStage = false
    var move = false
    var isCancelling = false
    /// The user stopped the transfer (or chose Stop in a conflict).
    var wasCancelled = false
    @ObservationIgnored var conflict: ConflictChoice?
    @ObservationIgnored var items: [(src: URL, dstDir: URL)] = []
    @ObservationIgnored var reviewedCopies: [URL: ReviewedFileCopy] = [:]
    @ObservationIgnored var worker: Task<[String], Never>?
    @ObservationIgnored var selectResults: (([URL]) -> Void)?
    @ObservationIgnored var completion: Completion?

    init(title: String, canCancel: Bool = true, indeterminate: Bool = false, operationItemCount: Int = 0) {
        self.title = title
        self.canCancel = canCancel
        self.indeterminate = indeterminate
        self.operationItemCount = operationItemCount
    }

    var itemCount: Int { items.count }
    var doneCount: Int { files.filter { $0.state == .done }.count }
    var overallFraction: Double? {
        guard let stage = stageProgress else {
            let measuringFolder = activeFile?.sizeIsEstimated == true
            return indeterminate || measuringFolder ? nil : fraction
        }
        guard let stageFraction = stage.fraction else { return nil }
        let stageShare = stageFraction * Double(stage.itemCount ?? 1)
        if itemCount > 0 {
            if stage.itemCount == nil, activeFile?.source.hasDirectoryPath == true { return fraction }
            let completed = files.filter { $0.state != .waiting && $0.state != .active }.count
            return min(1, (Double(completed) + stageShare) / Double(itemCount))
        }
        return min(1, fraction + stageShare / Double(max(1, operationItemCount)))
    }
    var hasIncompleteByteTotal: Bool {
        files.contains { ($0.state == .waiting && $0.size == 0) || ($0.state == .active && $0.sizeIsEstimated) }
    }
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
    let archivePasswords = ArchivePasswordPrompts()
    private var queue: [ConflictRequest] = []
    private var unacknowledgedFailures = Set<UUID>()
    private let fileSystems: FileSystems

    init(fileSystems: FileSystems) { self.fileSystems = fileSystems }

    var onShowDetails: (() -> Void)?
    var onFinished: ((Set<FileReference>) -> Void)?
    var onCompleted: ((_ move: Bool, _ records: [TransferRecord], _ batch: UUID?) -> Void)?

    var pending: ConflictRequest? { queue.first }
    var pendingFailureJobs: [TransferJob] { jobs.filter { unacknowledgedFailures.contains($0.id) && !$0.failedFiles.isEmpty } }
    var runningJobs: [TransferJob] { jobs.filter { !$0.isFinished } }
    var visibleJobs: [TransferJob] { jobs.filter(\.showsProgress) }
    var detailJobs: [TransferJob] { runningJobs + jobs.filter { $0.isFinished && !$0.failedFiles.isEmpty } }
    var hasVisibleActive: Bool { jobs.contains { $0.showsProgress && !$0.isFinished } }
    /// A finished transfer that left failed items stays in the list until it is retried or dismissed.
    var hasFailed: Bool { jobs.contains { $0.isFinished && !$0.failedFiles.isEmpty } }
    var overallProgress: Double? {
        let running = runningJobs
        let fractions = running.compactMap(\.overallFraction)
        guard !running.isEmpty, fractions.count == running.count else { return nil }
        return fractions.reduce(0, +) / Double(running.count)
    }

    func enqueue(_ job: TransferJob, opensDetails: Bool = false) {
        jobs.append(job)
        Task { [weak self, weak job] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, let job, !job.isFinished, self.jobs.contains(where: { $0 === job }) else { return }
            job.showsProgress = true
            if opensDetails { self.onShowDetails?() }
        }
    }

    func trackOperation<T>(_ title: String, operation: () async throws -> T) async rethrows -> T {
        let job = TransferJob(title: title, canCancel: false, indeterminate: true)
        enqueue(job)
        defer { dismiss(job) }
        return try await ArchivePasswords.$prompts.withValue(archivePasswords) {
            try await withStageUpdates(for: job, operation: operation)
        }
    }

    func withStageUpdates<T>(for job: TransferJob, operation: () async throws -> T) async rethrows -> T {
        let control = job.control
        let poller = Task { @MainActor in
            while !Task.isCancelled {
                job.stageProgress = control.snapshot.stageProgress
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer {
            poller.cancel()
            job.stageProgress = nil
        }
        return try await TransferStageProgress.$report.withValue({ control.setStageProgress($0) }, operation: operation)
    }

    func start(items: [(src: URL, dstDir: URL)], move: Bool, conflict: ConflictChoice? = nil, batch: UUID? = nil,
               reviewedCopies: [URL: ReviewedFileCopy] = [:],
               registerUndo: (([TransferRecord]) -> Void)? = nil,
               selectResults: (([URL]) -> Void)? = nil,
               completion: TransferJob.Completion? = nil) {
        guard !items.isEmpty else { return }
        let verb = move ? L10n.text("Moving") : L10n.text("Copying")
        let what = items.count == 1 ? items[0].src.lastPathComponent : L10n.count("%lld items", items.count)
        let folders = Set(items.map { FileReference($0.dstDir) })
        let title = folders.count == 1 ? L10n.format("%@ %@ to %@", "\(verb)", "\(what)", "\(items[0].dstDir.lastPathComponent)") : "\(verb) \(what)"
        let job = TransferJob(title: title)
        job.move = move
        job.conflict = conflict
        job.items = items
        job.reviewedCopies = reviewedCopies
        job.selectResults = selectResults
        job.completion = completion
        enqueue(job, opensDetails: true)

        let engine = TransferEngine(fileSystems: fileSystems, move: move, control: job.control, preset: conflict) { [weak self, weak job] info in
            guard let self, let job else { return ConflictAnswer(choice: .stop, applyToAll: false) }
            return await self.askUser(info, for: job)
        }
        let pairs = items
        let portable = pairs.contains { !fileSystems.usesNativeTransfer(from: $0.src, to: $0.dstDir) }
        let worker = Task.detached(priority: .userInitiated) { [archivePasswords] in
            await ArchivePasswords.$prompts.withValue(archivePasswords) {
                await engine.run(items: pairs, reviewedCopies: reviewedCopies)
            }
        }
        job.worker = worker

        Task { [weak self] in
            // Poll shared progress while the engine works in the background.
            let poller = Task { @MainActor in
                var lastDone: Int64 = 0
                var lastTime = Date()
                var fileSampleDone: Int64 = 0
                var fileSampleTime = lastTime
                while !Task.isCancelled {
                    let s = job.control.snapshot
                    job.stageProgress = s.stageProgress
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
                    if s.activeFile?.id != job.activeFile?.id {
                        job.activeFileSpeed = 0
                        fileSampleDone = s.activeFile?.done ?? 0
                        fileSampleTime = now
                    } else if let file = s.activeFile {
                        let elapsed = now.timeIntervalSince(fileSampleTime)
                        if elapsed >= 0.5 {
                            let instant = Double(max(0, file.done - fileSampleDone)) / elapsed
                            job.activeFileSpeed = job.activeFileSpeed == 0 ? instant : job.activeFileSpeed * 0.7 + instant * 0.3
                            fileSampleDone = file.done
                            fileSampleTime = now
                        }
                    }
                    if job.activeFile != s.activeFile { job.activeFile = s.activeFile }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            _ = await worker.value
            job.worker = nil
            poller.cancel()
            let last = job.control.snapshot
            job.files = last.files
            job.doneBytes = last.done
            job.totalBytes = last.total
            job.speed = 0
            job.activeFile = nil
            job.activeFileSpeed = 0
            job.stageProgress = nil
            job.fraction = 1
            job.wasCancelled = job.control.cancelled
            job.isFinished = true
            var affected = Set(folders)
            if move { affected.formUnion(pairs.map { FileReference($0.src.deletingLastPathComponent()) }) }
            job.selectResults?(last.files.compactMap(\.destination))
            self?.onFinished?(affected)
            if let completion = job.completion {
                completion(job, engine.records)
            } else if let registerUndo {
                registerUndo(engine.records)
            } else if !engine.records.isEmpty || batch != nil {
                self?.onCompleted?(move, engine.records, batch)
            }
            if !job.failedFiles.isEmpty {
                self?.unacknowledgedFailures.insert(job.id)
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
        guard job.canCancel, !job.isFinished, !job.isCancelling else { return }
        job.isCancelling = true
        job.control.cancelled = true
        job.worker?.cancel()
        if let index = queue.firstIndex(where: { $0.jobID == job.id }) {
            let request = queue.remove(at: index)
            request.continuation.resume(returning: ConflictAnswer(choice: .stop, applyToAll: false))
        }
    }

    func dismiss(_ job: TransferJob) {
        jobs.removeAll { $0.id == job.id }
        unacknowledgedFailures.remove(job.id)
    }

    func dismissFinished() {
        jobs.removeAll { $0.isFinished }
        acknowledgeFailures()
    }

    func acknowledgeFailures() {
        unacknowledgedFailures.removeAll()
    }

    /// Retry starts a fresh attempt, so keep partial outcomes in the original job.
    func retry(_ job: TransferJob) {
        guard job.isFinished else { return }
        let retryIDs = Set(job.retryableFailures.map(\.id))
        let again = job.items.enumerated().filter { retryIDs.contains($0.offset) }.map(\.element)
        guard !again.isEmpty else { return }
        job.files.removeAll { retryIDs.contains($0.id) }
        if job.failedFiles.isEmpty { dismiss(job) }
        let reviewed = Dictionary(uniqueKeysWithValues: Set(again.map(\.src)).compactMap { source in
            job.reviewedCopies[source].map { (source, $0) }
        })
        start(items: again, move: job.move, conflict: job.conflict, reviewedCopies: reviewed,
              selectResults: job.selectResults, completion: job.completion)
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
        let s = isDir ? L10n.text("Folder") : ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        let d = date?.formatted(date: .abbreviated, time: .shortened) ?? ""
        return d.isEmpty ? s : "\(s), \(d)"
    }

    private func itemRow(_ role: String, url: URL, isDirectory: Bool, size: Int64, date: Date?) -> some View {
        FileDialogItemRow(file: url, isDirectory: isDirectory, iconURL: url, role: role) {
            Text(describe(isDir: isDirectory, size: size, date: date))
        }
    }

    private var applyToAllToggle: some View {
        Toggle(L10n.text("Apply to all"), isOn: $applyToAll)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var stopButton: some View {
        Button(L10n.text("Stop")) { manager.answer(request, choice: .stop, applyToAll: false) }
            .keyboardShortcut(.cancelAction)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var conflictActions: some View {
        let info = request.info
        return HStack {
            Button(L10n.text("Skip")) { manager.answer(request, choice: .skip, applyToAll: applyToAll) }
            Button(L10n.text("Keep Both")) { manager.answer(request, choice: .keepBoth, applyToAll: applyToAll) }
            if info.srcIsDir && info.dstIsDir {
                Button(L10n.text("Merge")) { manager.answer(request, choice: .merge, applyToAll: applyToAll) }
            }
            if info.canReplace {
                Button(L10n.text("Replace")) { manager.answer(request, choice: .replace, applyToAll: applyToAll) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        let i = request.info
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("An item with this name already exists."))
                .font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                itemRow(L10n.text("Existing"), url: i.dst, isDirectory: i.dstIsDir, size: i.dstSize, date: i.dstDate)
                itemRow(L10n.text("New"), url: i.src, isDirectory: i.srcIsDir, size: i.srcSize, date: i.srcDate)
            }
            .foregroundStyle(.secondary)

            if i.canReplace && !i.replacementIsUndoable {
                Text(L10n.text("Replacing this item cannot be undone."))
                    .foregroundStyle(.secondary)
            }

            Divider()
            ViewThatFits(in: .horizontal) {
                HStack {
                    stopButton
                    applyToAllToggle
                    Spacer(minLength: 12)
                    conflictActions
                }
                VStack(alignment: .leading, spacing: 10) {
                    applyToAllToggle
                    HStack {
                        stopButton
                        Spacer(minLength: 12)
                        conflictActions
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 600)
        .interactiveDismissDisabled()
    }
}

struct TransferFailureSheet: View {
    let manager: TransferManager

    var body: some View {
        let jobs = manager.pendingFailureJobs
        let failedCount = jobs.reduce(0) { $0 + $1.failedFiles.count }

        CrossbeltDialog(title: L10n.text("Transfer Errors"), confirmTitle: L10n.text("OK"),
                      kind: .message, width: 460, confirm: { manager.acknowledgeFailures() }) {
            Text(L10n.count("%lld items failed", failedCount))
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(jobs) { job in
                        if jobs.count > 1 {
                            Text(job.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        }
                        ForEach(job.failedFiles) { file in
                            Divider()
                            FileDialogItemRow(file: file.source, isDirectory: file.source.hasDirectoryPath, iconURL: nil) {
                                Text(file.message ?? L10n.text("The transfer failed."))
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
                .padding(.trailing, 10)
            }
            .frame(height: min(320, CGFloat(max(1, failedCount)) * 84))
        }
        .interactiveDismissDisabled()
    }
}

struct TransferList: View {
    let app: AppModel
    @AppStorage("textSize") private var textSize = 1
    private var s: CGFloat { UIScale.value(textSize) }
    private var manager: TransferManager { app.transfers }

    var body: some View {
        let jobs = manager.detailJobs
        let controlSpacing = 8 * s
        let textInset = 5.5 * s
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: controlSpacing) {
                HStack {
                    Text(L10n.text("Transfers")).font(.system(size: 14 * s, weight: .medium))
                    Spacer(minLength: 8)
                    Text(summary(for: jobs)).font(.system(size: 12 * s)).foregroundStyle(.secondary)
                        .padding(.trailing, textInset)
                }
                .frame(minHeight: 22 * s)
                .overlay { ToolPanelDragHandle().accessibilityHidden(true) }
                if manager.hasFailed {
                    Button(L10n.text("Dismiss All")) { manager.dismissFinished() }
                        .buttonStyle(.link)
                        .font(.system(size: 12 * s))
                        .padding(.horizontal, textInset)
                        .help(L10n.text("Dismiss finished transfers"))
                }
                HStack(spacing: controlSpacing) {
                    ToolPanelButton(symbol: "arrow.down.right.and.arrow.up.left", title: L10n.text("Move Transfers to Sidebar"),
                                    scale: s, action: app.moveTransfersToSidebar)
                        .disabled(app.transfersPinned)
                    ToolPanelButton.pin(pinned: app.transfersPinned, scale: s) { app.transfersPinned.toggle() }
                    ToolPanelButton(symbol: "xmark", title: L10n.text("Hide Transfers"), scale: s) {
                        app.closeTransfers(fromCloseButton: true)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            if jobs.isEmpty {
                Divider()
                Text(L10n.text("No active transfers."))
                    .font(.system(size: 13 * s))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(24 * s)
            } else {
                ViewThatFits(in: .vertical) {
                    transferRows(jobs)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        transferRows(jobs)
                    }
                }
            }
        }
        .frame(width: 380 * s)
    }

    private func transferRows(_ jobs: [TransferJob]) -> some View {
        VStack(spacing: 0) {
            ForEach(jobs) { job in
                Divider()
                TransferJobView(job: job, manager: manager)
            }
        }
    }

    private func summary(for jobs: [TransferJob]) -> String {
        let active = jobs.filter { !$0.isFinished }.count
        let failed = jobs.filter { $0.isFinished && !$0.failedFiles.isEmpty }.count
        var parts: [String] = []
        if active > 0 { parts.append(L10n.format("%@ active", "\(active)")) }
        if failed > 0 { parts.append(L10n.format("%@ failed", "\(failed)")) }
        return parts.joined(separator: ", ")
    }
}

private func formatBytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

private func transferIconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .accessibilityLabel(label)
    .help(label)
}

struct SidebarTransfers: View {
    let app: AppModel
    let scale: CGFloat

    var body: some View {
        let jobs = app.transfers.visibleJobs
        let running = app.transfers.runningJobs
        let failures = jobs.filter { $0.isFinished && !$0.failedFiles.isEmpty }.count

        VStack(alignment: .leading, spacing: 5 * scale) {
            HStack(spacing: 4) {
                Text(L10n.text("Transfers"))
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                transferIconButton("arrow.up.left.and.arrow.down.right", L10n.text("Expand Transfers"), action: app.expandSidebarTransfers)
            }
            if !running.isEmpty {
                overallProgress(running, fraction: app.transfers.overallProgress)
                ForEach(running.filter(\.showsProgress)) { job in
                    Divider()
                    currentProgress(job)
                }
            }
            if failures > 0 {
                Text(L10n.format("%@ failed", "\(failures)")).foregroundStyle(.red)
            }
        }
        .font(.system(size: 11 * scale))
        .monospacedDigit()
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private func overallProgress(_ active: [TransferJob], fraction: Double?) -> some View {
        let doneBytes = active.reduce(Int64(0)) { $0 + $1.doneBytes }
        let totalBytes = active.reduce(Int64(0)) { $0 + $1.totalBytes }
        let itemCount = active.reduce(0) { $0 + $1.itemCount }
        let doneCount = active.reduce(0) { $0 + $1.doneCount }
        let usesStages = active.contains { $0.reportsProgressByStage || $0.indeterminate }
        let hasByteTotal = !usesStages && totalBytes > 0 && active.allSatisfy {
            $0.totalBytes > 0 && !$0.hasIncompleteByteTotal && $0.activeFile?.size != 0
        }
        return VStack(alignment: .leading, spacing: 4 * scale) {
            HStack(spacing: 4) {
                if itemCount > 0 {
                    Text(active.count > 1
                         ? L10n.format("%@ / %@ items · %@ active", "\(doneCount)", "\(itemCount)", "\(active.count)")
                         : L10n.format("%@ / %@ items", "\(doneCount)", "\(itemCount)"))
                } else {
                    Text(L10n.format("%@ active", "\(active.count)"))
                }
                Spacer(minLength: 0)
                if let fraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            if let fraction {
                ThinBar(value: fraction)
                    .accessibilityLabel(L10n.text("Overall transfer progress"))
                    .accessibilityValue(fraction.formatted(.percent))
            }
            if hasByteTotal {
                Text("\(formatBytes(doneBytes)) / \(formatBytes(totalBytes))")
            } else if doneBytes > 0 && !usesStages {
                Text(L10n.format("%@ transferred", "\(formatBytes(doneBytes))"))
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private func currentProgress(_ job: TransferJob) -> some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            let name = job.activeFile?.name ?? (job.itemCount == 0 && !job.currentName.isEmpty ? job.currentName : job.title)
            HStack(spacing: 4) {
                Text(job.isCancelling ? L10n.text("Cancelling…") : name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(name == job.title ? name : "\(job.title)\n\(name)")
                Spacer(minLength: 0)
                if job.canCancel {
                    transferIconButton("xmark", L10n.text("Cancel Transfer")) { app.transfers.cancel(job) }
                        .accessibilityHint(job.title)
                        .disabled(job.isCancelling)
                }
            }
            if let update = job.stageProgress {
                TransferStageView(update: update)
            } else if let file = job.activeFile {
                let hasSize = file.size > 0 && !file.sizeIsEstimated
                if hasSize {
                    let fraction = Double(file.done) / Double(file.size)
                    ThinBar(value: fraction, height: 3)
                        .accessibilityLabel(L10n.text("Current item progress"))
                        .accessibilityValue(fraction.formatted(.percent))
                }
                HStack(spacing: 4) {
                    Text(hasSize ? "\(formatBytes(file.done)) / \(formatBytes(file.size))" : formatBytes(file.done))
                    Spacer(minLength: 0)
                    if job.activeFileSpeed > 1 {
                        Text("\(formatBytes(Int64(job.activeFileSpeed)))/s")
                    }
                }
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            }
        }
    }
}

private struct ThinBar: View {
    let value: Double
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 2).fill(Color.primary.opacity(0.1))
                RoundedRectangle(cornerRadius: height / 2).fill(Color.crossbelt)
                    .frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: height)
    }
}

private struct TransferStageView: View {
    let update: TransferStageProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(update.title).lineLimit(1).truncationMode(.middle).help(update.title)
                Spacer(minLength: 0)
                if let fraction = update.fraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                }
            }
            if let fraction = update.fraction {
                ThinBar(value: fraction, height: 3)
                    .accessibilityLabel(update.title)
                    .accessibilityValue(fraction.formatted(.percent))
            } else {
                ProgressView().progressViewStyle(.linear).controlSize(.mini)
            }
        }
        .foregroundStyle(.secondary)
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
    private var doneCount: Int { job.doneCount }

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
        guard job.speed > 1, job.totalBytes > job.doneBytes, !job.hasIncompleteByteTotal else { return "" }
        let seconds = Double(job.totalBytes - job.doneBytes) / job.speed
        if seconds < 60 { return L10n.text("<1 min") }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return L10n.format("%@ min", "\(minutes)") }
        return L10n.format("%@ h %@ m", "\(minutes / 60)", "\(minutes % 60)")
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
                            Button(L10n.text("Retry")) { manager.retry(job) }
                                .buttonStyle(.link)
                                .font(.system(size: 12 * s))
                        }
                        Button { manager.dismiss(job) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help(L10n.text("Dismiss"))
                    }
                } else if job.canCancel {
                    Button { manager.cancel(job) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(L10n.text("Cancel"))
                        .disabled(job.isCancelling)
                }
            }
            if !job.isFinished {
                if let update = job.stageProgress {
                    TransferStageView(update: update)
                } else if job.indeterminate {
                    ProgressView().progressViewStyle(.linear).controlSize(.mini)
                } else {
                    ThinBar(value: job.fraction).padding(.vertical, 2)
                }
            }
            if !job.files.isEmpty {
                HStack(spacing: 8) {
                    if job.isFinished {
                        if failed > 0 {
                            Text(L10n.format("%@ of %@ failed", "\(failed)", "\(job.files.count)")).foregroundStyle(.red)
                        } else if job.wasCancelled {
                            Text(L10n.format("Cancelled, %@ of %@ files %@", "\(doneCount)", "\(job.files.count)", "\(job.move ? L10n.text("moved") : L10n.text("copied"))"))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L10n.text("Finished")).foregroundStyle(.secondary)
                        }
                    } else if job.stageProgress == nil {
                        Text(activeSummary)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(activeSummary)
                        Text(job.speed > 1 ? formatBytes(Int64(job.speed)) + "/s" : "")
                            .frame(width: 76 * s, alignment: .trailing)
                        Text(timeLeft)
                            .frame(width: 56 * s, alignment: .trailing)
                            .help(timeLeft.isEmpty ? "" : L10n.format("%@ left", "\(timeLeft)"))
                    }
                }
                .font(.system(size: 12 * s))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .monospacedDigit()
                .frame(height: job.stageProgress == nil ? 17 * s : 0, alignment: .leading)
                if !isCancelledOnly {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(visibleFiles) { file in
                            TransferFileRow(file: file, move: job.move)
                        }
                        if hiddenWaiting > 0 {
                            Text(L10n.format("%@ more waiting", "\(hiddenWaiting)"))
                                .font(.system(size: 12 * s))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 26)
                                .padding(.vertical, 3)
                        }
                    }
                    .padding(.top, 4)
                }
            } else if job.stageProgress == nil && (!job.isFinished || job.wasCancelled) {
                Text(job.wasCancelled ? L10n.text("Cancelled") : job.currentName)
                    .font(.system(size: 12 * s))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(12)
    }

    private var activeSummary: String {
        let files = L10n.format("%@/%@ files", "\(doneCount)", "\(job.files.count)")
        if job.files.contains(where: { $0.state == .active && $0.sizeIsEstimated }) {
            return job.files.count == 1 ? L10n.text("Calculating size…") : L10n.format("%@ · Calculating size…", "\(files)")
        }
        guard job.totalBytes > 0 else { return job.files.count == 1 ? L10n.text("Preparing…") : files }
        let done = job.doneBytes > 0 ? formatBytes(job.doneBytes) : "0 B"
        let bytes = job.hasIncompleteByteTotal ? L10n.format("%@ transferred", "\(done)") : L10n.format("%@ of %@", "\(done)", "\(formatBytes(job.totalBytes))")
        return job.files.count == 1 ? bytes : "\(files) · \(bytes)"
    }
}

private struct TransferFileRow: View {
    let file: TransferFile
    let move: Bool
    @AppStorage("textSize") private var textSize = 1
    private var s: CGFloat { UIScale.value(textSize) }

    private var fraction: Double? {
        guard !file.sizeIsEstimated, file.size > 0 else { return nil }
        return min(Double(file.done) / Double(file.size), 1)
    }

    @ViewBuilder
    private var status: some View {
        switch file.state {
        case .active where file.done > 0:
            if let fraction {
                Text("\(Int(fraction * 100))%")
            } else {
                Text(formatBytes(file.done))
            }
        case .waiting, .active:
            ProgressView().controlSize(.mini)
                .accessibilityLabel(file.state == .waiting ? L10n.text("Waiting…") : L10n.text("Preparing…"))
        case .done where file.destination != nil:
            Image(systemName: "checkmark")
                .accessibilityLabel(L10n.text("Done"))
        case .done:
            Text(L10n.text("Skipped"))
        case .failed:
            HStack(spacing: 4) {
                Text(move ? L10n.text("Not moved") : L10n.text("Not copied"))
                Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
        case .cancelled:
            Text(L10n.text("Cancelled"))
        }
    }

    var body: some View {
        let iconURL = move && file.state == .done ? (file.destination ?? file.source) : file.source
        let iconSide = 22 * s
        let columnSpacing: CGFloat = 8
        let textInset = iconSide + columnSpacing
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: columnSpacing) {
                FileDialogIcon(file: file.source, isDirectory: file.source.hasDirectoryPath,
                               iconURL: iconURL.isFileURL ? iconURL : nil, side: iconSide)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(file.state == .waiting || file.state == .cancelled ? Color.secondary : Color.primary)
                    FilePathText(url: file.source, lines: 1)
                        .font(.system(size: 11 * s))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                status
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if file.state == .active {
                ThinBar(value: fraction ?? 0, height: 3)
                    .padding(.leading, textInset)
            } else if file.state == .failed, let message = file.message {
                Text(message)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, textInset)
            }
        }
        .font(.system(size: 12 * s))
        .padding(.vertical, 3)
    }
}
