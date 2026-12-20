import AppKit
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct ExternalTool: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable {
        case application, script

        var title: String {
            L10n.text(self == .application ? "Open in Application" : "Run Script")
        }

        var symbol: String { self == .application ? "app" : "terminal" }
    }

    var id = UUID()
    var name = ""
    var kind = Kind.application
    var application: URL?
    var script = ""
    var arguments: [ExternalToolArgument] = [.init(parameter: .selection)]
    var extensions = ""
    var mimeTypes: String?
    var useForEdit = false
    var runPerFile = false
    var showOutput = false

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
        return kind == .application ? application?.isFileURL == true
            : !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
    static let shared = ExternalToolStore(defaults: .standard)
    private static let imageConversionPresetsAddedKey = "externalTools.imageConversionPresetsAdded"
    private static let imageConversionHelpersMigratedKey = "externalTools.imageConversionHelpersMigrated"
    private static let scriptHelpersKey = "externalTools.scriptHelpers"
    static let defaultScriptHelpers: String = {
        guard let url = Bundle.main.url(forResource: "ExternalToolHelpers", withExtension: "zsh") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }()
    private let key = "externalTools.v1"
    private let defaults: UserDefaults
    private(set) var items: [ExternalTool] = []
    var scriptHelpers: String {
        didSet { defaults.set(scriptHelpers, forKey: Self.scriptHelpersKey) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        scriptHelpers = defaults.string(forKey: Self.scriptHelpersKey) ?? Self.defaultScriptHelpers
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([ExternalTool].self, from: data) {
            items = saved
        }
    }

    func item(_ id: UUID) -> ExternalTool? { items.first { $0.id == id } }

    func prepareImageConversionPresets() {
        let addPresets = !defaults.bool(forKey: Self.imageConversionPresetsAddedKey)
        let migrateScripts = !defaults.bool(forKey: Self.imageConversionHelpersMigratedKey)
        guard addPresets || migrateScripts else { return }
        let formats = [
            ("42F538C3-C00C-4AD4-81D0-3B490AE55E01", "PNG", "png"),
            ("42F538C3-C00C-4AD4-81D0-3B490AE55E02", "JPEG", "jpg"),
            ("42F538C3-C00C-4AD4-81D0-3B490AE55E03", "HEIC", "heic"),
            ("42F538C3-C00C-4AD4-81D0-3B490AE55E04", "TIFF", "tiff"),
        ]
        let previous = items
        for (id, format, suffix) in formats {
            guard let id = UUID(uuidString: id) else { continue }
            let script = Self.imageConversionScript(format: format.lowercased(), suffix: suffix)
            if let index = items.firstIndex(where: { $0.id == id }) {
                if migrateScripts, items[index].kind == .script,
                   items[index].script == Self.standaloneImageConversionScript(format: format.lowercased(), suffix: suffix) {
                    items[index].script = script
                }
            } else if addPresets {
                items.append(ExternalTool(id: id, name: L10n.format("Convert to %@", format), kind: .script,
                                          script: script, mimeTypes: "image/*", runPerFile: true))
            }
        }
        guard items == previous || persist() else {
            items = previous
            return
        }
        defaults.set(true, forKey: Self.imageConversionPresetsAddedKey)
        defaults.set(true, forKey: Self.imageConversionHelpersMigratedKey)
    }

    private static func imageConversionScript(format: String, suffix: String) -> String {
        #"""
        input="$1"
        temp_file=$(filetor_temp_path \#(suffix)) || exit 1
        /usr/bin/sips -s format \#(format) "$input" --out "$temp_file" >/dev/null || exit 1
        filetor_save_output "$temp_file" "${input:r}.\#(suffix)"
        """#
    }

    // Match the exact previously installed script so edited presets keep their code.
    static func standaloneImageConversionScript(format: String, suffix: String) -> String {
        #"""
        zmodload zsh/system || exit 1
        input="$1"
        base="${input:r}"
        extension="\#(suffix)"

        temp_dir=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/filetor-image.XXXXXXXX") || exit 1
        temp_image="$temp_dir/result.$extension"
        trap '/bin/rm -f -- "$temp_image"; /bin/rmdir -- "$temp_dir"' EXIT
        /usr/bin/sips -s format \#(format) "$input" --out "$temp_image" >/dev/null || exit 1

        # Reserve the output name without overwriting an existing file.
        output="$base.$extension"
        number=1
        while true; do
            if [[ ! -e "$output" && ! -L "$output" ]]; then
                if sysopen -w -o creat,excl -u output_fd "$output"; then break; fi
                [[ -e "$output" || -L "$output" ]] || exit 1
            fi
            (( number += 1 ))
            output="$base $number.$extension"
        done

        if ! /bin/cat "$temp_image" >&$output_fd; then
            /bin/rm -f -- "$output"
            exit 1
        fi
        exec {output_fd}>&-
        """#
    }

    func save(_ tool: ExternalTool) {
        if let index = items.firstIndex(where: { $0.id == tool.id }) { items[index] = tool }
        else { items.append(tool) }
        persist()
    }

    func move(_ id: UUID, toInsertionIndex insertion: Int) -> Bool {
        guard let source = items.firstIndex(where: { $0.id == id }), (0...items.count).contains(insertion) else { return false }
        let destination = insertion > source ? insertion - 1 : insertion
        guard source != destination else { return true }
        var reordered = items
        let tool = reordered.remove(at: source)
        reordered.insert(tool, at: destination)
        items = reordered
        persist()
        return true
    }

    func remove(_ tool: ExternalTool) {
        items.removeAll { $0.id == tool.id }
        persist()
        ShortcutPreferences.shared.set([], for: CommandCatalog.externalTool(tool))
    }

    @discardableResult
    private func persist() -> Bool {
        guard let data = try? JSONEncoder().encode(items) else { return false }
        defaults.set(data, forKey: key)
        return true
    }

    func editor(in context: CommandContext) -> ExternalTool? {
        guard !context.items.isEmpty else { return nil }
        let matches = items.filter { $0.useForEdit && $0.canRun(in: context) }
        return matches.first { $0.hasFileTypeFilter } ?? matches.first
    }
}

extension ExternalTool {
    func canRun(in context: CommandContext) -> Bool {
        guard isConfigured, context.dropStack == nil else { return false }
        let items = context.items
        let extensions = allowedExtensions
        let mimeTypes = allowedMIMETypes
        if !extensions.isEmpty || !mimeTypes.isEmpty {
            guard !items.isEmpty, !items.contains(where: \.isDirectory) else { return false }
            let selectedExtensions = Set(items.map { $0.url.pathExtension.lowercased() })
            guard selectedExtensions.allSatisfy({ extensionName in
                extensions.contains(extensionName) || Self.matchesMIMEType(of: extensionName, against: mimeTypes)
            }) else { return false }
        }
        switch kind {
        case .application:
            return !items.isEmpty && items.allSatisfy {
                ($0.url.isFileURL || !$0.isDirectory) && context.pane.fileSystems.canOpen($0)
            }
        case .script:
            return scriptRuns(in: context, items: items) != nil
        }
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
        let app = context.app
        let items = context.items
        if kind == .application, let application {
            Task {
                do {
                    var urls: [URL] = []
                    for item in items {
                        if item.url.isFileURL { urls.append(item.url) }
                        else { urls.append(try await app.remoteCopy(for: item).url) }
                    }
                    _ = try await NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: .init())
                } catch is CancellationError {
                    return
                } catch {
                    app.alert = error.localizedDescription
                }
            }
        } else if let execution = scriptRuns(in: context, items: items, helpers: ExternalToolStore.shared.scriptHelpers) {
            Task {
                let result = await Task.detached(priority: .userInitiated) { execution.run() }.value
                if showOutput || result.failed {
                    app.externalToolOutputs.append(ExternalToolOutput(title: name, text: result.text))
                }
            }
        }
    }

    private func scriptRuns(in context: CommandContext, items: [FileItem], helpers: String = "") -> ExternalScript? {
        guard let source = context.pane.fileDirectory, source.isFileURL,
              items.allSatisfy({ $0.url.isFileURL }), !runPerFile || !items.isEmpty else { return nil }
        let selection = items.map(\.url).sorted { $0.path < $1.path }
        let target = context.app.otherPane(from: context.pane)
        let targetFolder = target?.fileDirectory
        let needsTargetSelection = arguments.contains {
            $0.parameter == .targetSelection || $0.parameter == .targetSelectionListFile
        }
        let targetSelection = needsTargetSelection ? (target?.selectedFiles(ordered: true).map(\.url) ?? []) : []
        if needsTargetSelection, targetSelection.isEmpty || !targetSelection.allSatisfy(\.isFileURL) { return nil }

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
                    guard let targetFolder, targetFolder.isFileURL else { return nil }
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
    }

    let directory: URL
    let body: String
    let arguments: [[Argument]]
    var helpers = ""

    func run() -> (text: String, failed: Bool) {
        var output = Data()
        var truncated = false
        var failures: [String] = []
        let limit = 64 * 1024
        func append(_ data: Data) {
            let remaining = limit - output.count
            output.append(contentsOf: data.prefix(remaining))
            truncated = truncated || data.count > remaining
        }
        for arguments in arguments {
            let files = FileManager.default
            let folder = files.temporaryDirectory.appending(path: "Filetor-script-\(UUID().uuidString)", directoryHint: .isDirectory)
            var createdFolder = false
            defer { if createdFolder { try? files.removeItem(at: folder) } }

            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.currentDirectoryURL = directory
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                createdFolder = true
                var environment = ProcessInfo.processInfo.environment
                environment["FILETOR_TEMP_DIR"] = folder.path
                process.environment = environment

                var command = body
                if !helpers.isEmpty {
                    try Data(helpers.utf8).write(to: folder.appending(path: "helpers.zsh"))
                    command = #"source "$FILETOR_TEMP_DIR/helpers.zsh" || exit $?"# + "\n" + body
                }
                let values = try arguments.enumerated().map { index, argument in
                    switch argument {
                    case .value(let value):
                        return value
                    case .fileList(let urls):
                        let file = folder.appending(path: "\(index + 1).txt")
                        let lines = urls.map(\.path).joined(separator: "\n") + "\n"
                        try Data(lines.utf8).write(to: file)
                        return file.path
                    }
                }
                process.arguments = ["-f", "-c", command, "Filetor"] + values
                try process.run()
                let read = pipe.fileHandleForReading
                while let data = try read.read(upToCount: 8192), !data.isEmpty {
                    append(data)
                }
                process.waitUntilExit()
                if process.terminationStatus != 0 {
                    failures.append(L10n.format("Script exited with status %d.", process.terminationStatus))
                }
            } catch {
                if process.isRunning {
                    try? pipe.fileHandleForReading.close()
                    process.terminate()
                    process.waitUntilExit()
                }
                failures.append(error.localizedDescription)
                break
            }
        }
        let contents = text(from: output, truncated: truncated)
        return (failures.isEmpty ? contents : ([contents] + failures).filter { !$0.isEmpty }.joined(separator: "\n"),
                !failures.isEmpty)
    }

    private func text(from data: Data, truncated: Bool) -> String {
        let output = String(decoding: data, as: UTF8.self)
        return truncated ? output + "\n" + L10n.text("Output truncated.") : output
    }
}

struct ExternalToolOutput {
    let title: String
    let text: String
}

struct ExternalToolOutputPanel: View {
    let output: ExternalToolOutput
    @Environment(\.closePanel) private var close

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(output.title).font(.title2).lineLimit(1)
            ScrollView {
                Text(output.text.isEmpty ? L10n.text("No output.") : output.text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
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
}
