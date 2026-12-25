import AppKit
import Darwin
import os
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct ExternalTool: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable {
        case application, script, copyToFolder, moveToFolder

        var title: String {
            switch self {
            case .application: L10n.text("Open in Application")
            case .script: L10n.text("Run Script")
            case .copyToFolder: L10n.text("Copy to Folder")
            case .moveToFolder: L10n.text("Move to Folder")
            }
        }

        var symbol: String {
            switch self {
            case .application: "app"
            case .script: "terminal"
            case .copyToFolder: "doc.on.doc"
            case .moveToFolder: "arrow.right.doc.on.clipboard"
            }
        }

        var isTransfer: Bool { self == .copyToFolder || self == .moveToFolder }
    }

    var id = UUID()
    var name = ""
    var kind = Kind.application
    var application: URL?
    var destinationFolder: URL?
    var script = ""
    var arguments: [ExternalToolArgument] = [.init(parameter: .selection)]
    var extensions = ""
    var mimeTypes: String?
    var useForEdit = false
    var runPerFile = false
    var showOutput = false
    var hiddenInContextMenu: Bool? = nil

    var showsInContextMenu: Bool {
        get { hiddenInContextMenu != true }
        set { hiddenInContextMenu = newValue ? nil : true }
    }

    var transferTitle: String? {
        guard kind.isTransfer, let folder = destinationFolder else { return nil }
        return L10n.format(kind == .moveToFolder ? "Move to %@" : "Copy to %@", folder.lastPathComponent)
    }

    var commandID: String { "externalTool:" + id.uuidString }
    var allowedExtensions: Set<String> {
        Set(extensions.split { $0 == "," || $0.isWhitespace }.map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        }.filter { !$0.isEmpty })
    }
    var allowedMIMETypes: Set<String> {
        Set((mimeTypes ?? "").split { $0 == "," || $0.isWhitespace }.map { $0.lowercased() })
    }
    var hasFileTypeFilter: Bool { !allowedExtensions.isEmpty || !allowedMIMETypes.isEmpty }

    var isConfigured: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch kind {
        case .application: return application?.isFileURL == true
        case .script: return !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .copyToFolder, .moveToFolder: return destinationFolder?.isFileURL == true
        }
    }
}

nonisolated struct ExternalToolArgument: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var parameter: ExternalToolParameter?
    var text = ""
}

nonisolated enum ExternalToolParameter: String, CaseIterable, Codable, Identifiable, Sendable {
    case sourceFolder, selection, selectionListFile
    case targetFolder, targetSelection, targetSelectionListFile

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sourceFolder: L10n.text("Active Folder")
        case .selection: L10n.text("Selected Files")
        case .selectionListFile: L10n.text("Selected Files List")
        case .targetFolder: L10n.text("Other Pane Folder")
        case .targetSelection: L10n.text("Other Pane Selection")
        case .targetSelectionListFile: L10n.text("Other Pane Selection List")
        }
    }
    var detail: String {
        switch self {
        case .sourceFolder: L10n.text("Full path to the folder open in the active pane.")
        case .selection: L10n.text("Full paths to the active selection, one argument per file.")
        case .selectionListFile: L10n.text("Path to a temporary file with the active selection, one full path per line.")
        case .targetFolder: L10n.text("Full path to the folder open in the other pane.")
        case .targetSelection: L10n.text("Full paths to the other pane’s selection, one argument per file.")
        case .targetSelectionListFile: L10n.text("Path to a temporary file with the other pane’s selection, one full path per line.")
        }
    }
}

@Observable
final class ExternalToolStore {
    private struct PresetInstallation: Codable, Equatable {
        let script: ExternalToolPreset.ScriptVersion?
    }

    private struct SavedTools: Codable, Equatable {
        var items: [ExternalTool]
        var presets: [UUID: PresetInstallation] = [:]
    }

    static let shared = ExternalToolStore(defaults: .standard)
    private static let key = "externalTools.v2"
    private static let scriptHelpersKey = "externalTools.scriptHelpers"
    static let defaultScriptHelpers: String = {
        guard let url = Bundle.main.url(forResource: "ExternalToolHelpers", withExtension: "zsh") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }()

    private let defaults: UserDefaults
    private var saved: SavedTools
    var items: [ExternalTool] { saved.items }
    var scriptHelpers: String {
        didSet { defaults.set(scriptHelpers, forKey: Self.scriptHelpersKey) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        scriptHelpers = defaults.string(forKey: Self.scriptHelpersKey) ?? Self.defaultScriptHelpers
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(SavedTools.self, from: data) {
            self.saved = saved
        } else {
            saved = Self.readLegacyPresets(defaults)
        }
    }

    func item(_ id: UUID) -> ExternalTool? { items.first { $0.id == id } }

    func preparePresets(_ presets: [ExternalToolPreset]) {
        var updated = saved
        for preset in presets {
            let id = preset.tool.id
            if let index = updated.items.firstIndex(where: { $0.id == id }) {
                let item = updated.items[index]
                let installed = updated.presets[id]?.script
                if let installed, preset.script.revision > installed.revision, item.kind == .script,
                   installed.matches(item.script) {
                    updated.items[index].script = preset.script.text
                    updated.presets[id] = PresetInstallation(script: preset.script)
                } else if updated.presets[id] == nil {
                    let script = item.kind == .script && preset.script.matches(item.script) ? preset.script : nil
                    updated.presets[id] = PresetInstallation(script: script)
                }
            } else if updated.presets[id] == nil {
                updated.items.append(preset.tool)
                updated.presets[id] = PresetInstallation(script: preset.script)
            }
        }
        if updated != saved || defaults.data(forKey: Self.key) == nil { persist(updated) }
    }

    private static func readLegacyPresets(_ defaults: UserDefaults) -> SavedTools {
        let tools = defaults.data(forKey: "externalTools.v1")
            .flatMap { try? JSONDecoder().decode([ExternalTool].self, from: $0) } ?? []
        var saved = SavedTools(items: tools)
        for group in LegacyExternalToolPresets.groups {
            let wasSeeded = defaults.bool(forKey: group.installKey)
            for (id, revisions) in group.revisions {
                guard let id = UUID(uuidString: id) else { continue }
                let tool = tools.first { $0.id == id }
                guard wasSeeded || tool != nil else { continue }
                let script = tool.flatMap { LegacyExternalToolPresets.installedScript(for: $0, revisions: revisions) }
                saved.presets[id] = PresetInstallation(script: script)
            }
        }
        return saved
    }

    func save(_ tool: ExternalTool) {
        var updated = saved
        if let index = items.firstIndex(where: { $0.id == tool.id }) { updated.items[index] = tool }
        else { updated.items.append(tool) }
        persist(updated)
    }

    func move(_ id: UUID, toInsertionIndex insertion: Int) -> Bool {
        guard let source = items.firstIndex(where: { $0.id == id }), (0...items.count).contains(insertion) else { return false }
        let destination = insertion > source ? insertion - 1 : insertion
        guard source != destination else { return true }
        var updated = saved
        let tool = updated.items.remove(at: source)
        updated.items.insert(tool, at: destination)
        return persist(updated)
    }

    func remove(_ tool: ExternalTool) {
        var updated = saved
        updated.items.removeAll { $0.id == tool.id }
        guard persist(updated) else { return }
        ShortcutPreferences.shared.set([], for: CommandCatalog.externalTool(tool))
    }

    @discardableResult
    private func persist(_ updated: SavedTools) -> Bool {
        guard let data = try? JSONEncoder().encode(updated) else { return false }
        defaults.set(data, forKey: Self.key)
        saved = updated
        return true
    }

    func editor(in context: CommandContext) -> ExternalTool? {
        let selection = context.items
        let systems = context.pane.fileSystems
        guard !selection.isEmpty, selection.allSatisfy({ item in
            systems.nativeURL(at: item.url) != nil || systems.remoteEditor(for: item) != nil
        }) else { return nil }
        let matches = items.filter { $0.useForEdit && !$0.kind.isTransfer && $0.canRun(in: context) }
        return matches.first { $0.hasFileTypeFilter } ?? matches.first
    }
}

extension ExternalTool {
    private var filePreset: ExternalFileToolPreset? {
        kind == .script ? ExternalFileToolPreset(rawValue: id.uuidString) : nil
    }

    func canRun(in context: CommandContext) -> Bool {
        guard let items = runnableItems(in: context) else { return false }
        switch kind {
        case .application:
            return context.pane.fileSystems.canOpenInApplication(items)
        case .script:
            return scriptRuns(in: context, items: items) != nil
        case .copyToFolder, .moveToFolder:
            guard let directory = destinationFolder else { return false }
            return context.pane.fileSystems.allowsTransfer(items.map(\.url), to: directory,
                                                            move: kind == .moveToFolder, knownItems: items)
        }
    }

    private func runnableItems(in context: CommandContext) -> [FileItem]? {
        guard isConfigured, context.dropStack == nil else { return nil }
        let items = context.items
        let preset = filePreset
        if let preset {
            guard items.allSatisfy({ context.pane.fileSystems.nativeURL(at: $0.url) != nil }),
                  preset.requirement.allows(context.app, in: context.pane, items: items) else { return nil }
        }

        let extensions = allowedExtensions
        let mimeTypes = allowedMIMETypes
        guard !extensions.isEmpty || !mimeTypes.isEmpty else { return items }
        let files = items.filter { !$0.isDirectory }
        if kind == .application && context.opensInChosenApplication {
            return files.count == items.count ? files : nil
        }
        let matchingExtensions = Set(files.map { $0.url.pathExtension.lowercased() }).filter {
            extensions.contains($0) || Self.matchesMIMEType(of: $0, against: mimeTypes)
        }
        let matches = files.filter { matchingExtensions.contains($0.url.pathExtension.lowercased()) }
        // The migrated tools can act on the matching files within a mixed selection.
        guard !matches.isEmpty, preset != nil || matches.count == items.count else { return nil }
        return matches
    }

    private static func matchesMIMEType(of extensionName: String, against filters: Set<String>) -> Bool {
        guard !filters.isEmpty, !extensionName.isEmpty, let type = UTType(filenameExtension: extensionName) else { return false }
        if filters.contains("image/*"), type.conforms(to: .image) { return true }
        return (type.tags[.mimeType] ?? []).contains { tag in
            let mime = tag.lowercased()
            let group = mime.prefix { $0 != "/" }
            return filters.contains(mime) || filters.contains("\(group)/*")
        }
    }

    func run(in context: CommandContext) {
        guard let items = runnableItems(in: context) else { return }
        let app = context.app
        switch kind {
        case .application:
            guard let application else { return }
            app.open(items, with: application)
        case .script:
            guard let execution = scriptRuns(in: context, items: items, helpers: ExternalToolStore.shared.scriptHelpers) else { return }
            Task {
                let result = await Task.detached(priority: .userInitiated) { execution.run() }.value
                if filePreset != nil { app.refresh() }
                if showOutput || result.failed {
                    app.externalToolOutputs.append(ExternalToolOutput(title: name, result: result))
                }
            }
        case .copyToFolder, .moveToFolder:
            guard let directory = destinationFolder else { return }
            let urls = items.map(\.url).sorted { $0.path < $1.path }
            app.dropTransfer(urls, into: directory, move: kind == .moveToFolder)
        }
    }

    private func scriptRuns(in context: CommandContext, items: [FileItem], helpers: String = "") -> ExternalScript? {
        let systems = context.pane.fileSystems
        let selection = items.compactMap { systems.nativeURL(at: $0.url) }.sorted { $0.path < $1.path }
        guard let directory = context.pane.fileDirectory, let source = systems.nativeURL(at: directory),
              selection.count == items.count, !runPerFile || !selection.isEmpty else { return nil }
        let target = context.app.otherPane(from: context.pane)
        let targetFolder = target?.fileDirectory.flatMap { systems.nativeURL(at: $0) }
        let needsTargetSelection = arguments.contains {
            $0.parameter == .targetSelection || $0.parameter == .targetSelectionListFile
        }
        let targetItems = needsTargetSelection ? target?.selectedFiles(ordered: true) ?? [] : []
        let targetSelection = targetItems.compactMap { systems.nativeURL(at: $0.url) }
        if needsTargetSelection, targetSelection.isEmpty || targetSelection.count != targetItems.count { return nil }

        var runs: [[ExternalScript.Argument]] = []
        for selected in runPerFile ? selection.map({ [$0] }) : [selection] {
            var values: [ExternalScript.Argument] = []
            for argument in arguments {
                switch argument.parameter {
                case .sourceFolder:
                    values.append(.value(source.path))
                case .selection, .selectionListFile:
                    guard !selected.isEmpty else { return nil }
                    if argument.parameter == .selectionListFile { values.append(.fileList(selected)) }
                    else { values.append(contentsOf: selected.map { .value($0.path) }) }
                case .targetFolder:
                    guard let targetFolder else { return nil }
                    values.append(.value(targetFolder.path))
                case .targetSelection, .targetSelectionListFile:
                    if argument.parameter == .targetSelectionListFile { values.append(.fileList(targetSelection)) }
                    else { values.append(contentsOf: targetSelection.map { .value($0.path) }) }
                case nil:
                    values.append(.value(argument.text))
                }
            }
            runs.append(values)
        }
        return ExternalScript(directory: source, body: script, arguments: runs, helpers: helpers)
    }
}

nonisolated struct ExternalScript: Sendable {
    enum Argument: Sendable {
        case value(String)
        case fileList([URL])
        case dataFile(Data)
    }

    struct Result: Sendable {
        let standardOutput: String
        let standardError: String
        let failures: [String]

        var failed: Bool { !failures.isEmpty }
        var text: String { ([standardOutput, standardError] + failures).filter { !$0.isEmpty }.joined(separator: "\n") }
    }

    final class Cancellation: Sendable {
        private struct State {
            var stopped = false
            var process: Process?
            var group: pid_t?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var isStopped: Bool { state.withLock { $0.stopped } }

        func launch(_ process: Process) throws {
            try state.withLock {
                guard !$0.stopped else { throw CancellationError() }
                try process.run()
                let pid = process.processIdentifier
                $0.process = process
                $0.group = getpgid(pid) == pid ? pid : nil
            }
        }

        func finished() {
            state.withLock {
                $0.process = nil
                $0.group = nil
            }
        }

        func stop() {
            state.withLock {
                guard !$0.stopped else { return }
                $0.stopped = true
                if let group = $0.group {
                    // Shell pipelines can keep the output pipes open after the shell exits.
                    _ = kill(-group, SIGKILL)
                } else if let process = $0.process, process.isRunning {
                    process.terminate()
                }
            }
        }
    }

    private struct OutputBuffer: Sendable {
        private var bytes = Data()
        private var truncated = false

        mutating func drain(_ pipe: Pipe, process: Process) -> String? {
            let handle = pipe.fileHandleForReading
            do {
                while let data = try handle.read(upToCount: 8192), !data.isEmpty {
                    let remaining = 64 * 1024 - bytes.count
                    bytes.append(contentsOf: data.prefix(remaining))
                    truncated = truncated || data.count > remaining
                }
                return nil
            } catch {
                try? handle.close()
                if process.isRunning { process.terminate() }
                return error.localizedDescription
            }
        }

        var text: String {
            let contents = String(decoding: bytes, as: UTF8.self)
            return truncated ? contents + "\n" + L10n.text("Output truncated.") : contents
        }
    }

    let directory: URL
    let body: String
    let arguments: [[Argument]]
    var helpers = ""

    func run(input: Data? = nil, stdout: ((Data) -> Void)? = nil, cancellation: Cancellation? = nil) -> Result {
        var standardOutput = OutputBuffer()
        var standardError = OutputBuffer()
        var failures: [String] = []
        for arguments in arguments {
            let files = FileManager.default
            let folder = files.temporaryDirectory.appending(path: "Crossbelt-script-\(UUID().uuidString)", directoryHint: .isDirectory)
            var createdFolder = false
            defer { if createdFolder { try? files.removeItem(at: folder) } }

            let process = Process()
            let outputPipe = Pipe()
            let errorPipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.currentDirectoryURL = directory
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = outputPipe
            process.standardError = errorPipe
            do {
                try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                createdFolder = true
                if let input {
                    let inputURL = folder.appending(path: "stdin.json")
                    try input.write(to: inputURL)
                    process.standardInput = try FileHandle(forReadingFrom: inputURL)
                }
                var environment = ProcessInfo.processInfo.environment
                environment["CROSSBELT_TEMP_DIR"] = folder.path
                environment["CROSSBELT_CLI_EXECUTABLE"] = Bundle.main.executableURL?.path
                process.environment = environment

                var command = #"crossbelt_cli() { "$CROSSBELT_CLI_EXECUTABLE" \#(CrossbeltCLI.launchArgument) "$@"; }"# + "\n"
                if !helpers.isEmpty {
                    try Data(helpers.utf8).write(to: folder.appending(path: "helpers.zsh"))
                    command += #"source "$CROSSBELT_TEMP_DIR/helpers.zsh" || exit $?"# + "\n"
                }
                command += body
                let values = try arguments.enumerated().map { index, argument in
                    switch argument {
                    case .value(let value):
                        return value
                    case .fileList(let urls):
                        let file = folder.appending(path: "\(index + 1).txt")
                        let lines = urls.map(\.path).joined(separator: "\n") + "\n"
                        try Data(lines.utf8).write(to: file)
                        return file.path
                    case .dataFile(let data):
                        let file = folder.appending(path: "\(index + 1).data")
                        try data.write(to: file)
                        return file.path
                    }
                }
                process.arguments = ["-f", "-c", command, "Crossbelt"] + values
                if let cancellation { try cancellation.launch(process) }
                else { try process.run() }

                // Drain both pipes concurrently so a full pipe cannot block the script.
                let previousErrors = standardError
                let errorCapture = OSAllocatedUnfairLock(initialState: (buffer: previousErrors, failure: String?.none))
                let readers = DispatchGroup()
                DispatchQueue.global(qos: .userInitiated).async(group: readers) {
                    var buffer = previousErrors
                    let failure = buffer.drain(errorPipe, process: process)
                    let captured = (buffer, failure)
                    errorCapture.withLock { $0 = captured }
                }
                let outputFailure: String?
                if let stdout { outputFailure = Self.stream(outputPipe, using: stdout) }
                else { outputFailure = standardOutput.drain(outputPipe, process: process) }
                if let failure = outputFailure {
                    failures.append(failure)
                    try? outputPipe.fileHandleForReading.close()
                    if process.isRunning { process.terminate() }
                }
                readers.wait()
                let captured = errorCapture.withLock { $0 }
                standardError = captured.buffer
                if let failure = captured.failure { failures.append(failure) }
                process.waitUntilExit()
                cancellation?.finished()
                if cancellation?.isStopped == true { break }
                if process.terminationStatus != 0 {
                    failures.append(L10n.format("Script exited with status %d.", process.terminationStatus))
                }
            } catch {
                if !(error is CancellationError) { failures.append(error.localizedDescription) }
                break
            }
        }
        return Result(standardOutput: standardOutput.text, standardError: standardError.text, failures: failures)
    }

    private static func stream(_ pipe: Pipe, using receive: (Data) -> Void) -> String? {
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            // FileHandle.read(upToCount:) can wait to fill the whole buffer on a pipe.
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 { receive(Data(buffer.prefix(count))) }
            else if count == 0 { return nil }
            else if errno != EINTR {
                return POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).localizedDescription
            }
        }
    }
}

struct ExternalToolOutput {
    let title: String
    let result: ExternalScript.Result
}

struct ExternalToolOutputPanel: View {
    let output: ExternalToolOutput
    @Environment(\.closePanel) private var close
    @State private var outputHeight: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if output.result.failed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                Text(output.title).lineLimit(1)
            }
            .font(.title2)

            ScrollView {
                outputText
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { outputHeight = $0 }
            }
            .frame(height: min(outputHeight, 220))
            HStack {
                Spacer()
                Button(L10n.text("Done")) { close() }
                    .buttonStyle(PathsButtonStyle(prominent: true))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 580)
    }

    private var outputText: some View {
        let result = output.result
        let standardOutput = result.standardOutput.trimmingCharacters(in: .newlines)
        let standardError = result.standardError.trimmingCharacters(in: .newlines)
        return VStack(alignment: .leading, spacing: 8) {
            if !standardError.isEmpty { Text(standardError).foregroundStyle(.red) }
            if !standardOutput.isEmpty { Text(standardOutput) }
            if result.failed {
                Text(result.failures.joined(separator: "\n"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if standardOutput.isEmpty && standardError.isEmpty {
                Text(L10n.text("No output.")).foregroundStyle(.secondary)
            }
        }
        .font(.system(.body, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
