import Foundation

nonisolated struct MetadataScriptInput: Codable {
    struct File: Codable {
        let id: String
        let path: String
    }

    let files: [File]
    let fields: [String]?

    init(paths: [String], fields: [String]? = nil) {
        files = paths.enumerated().map { File(id: "file-\($0.offset + 1)", path: $0.element) }
        self.fields = fields
    }
}

nonisolated enum MetadataSourceScript {
    enum FileResult: Sendable {
        case fields(FileMetadataExtractor.Fields)
        case skipped
        case failed(String)
    }

    enum Output: Sendable {
        case file(URL, FileResult)
        case diagnostic(String, isError: Bool)
    }

    private static let shellHelpers: String = {
        guard let url = Bundle.main.url(forResource: "MetadataSourceHelpers", withExtension: "zsh") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }()

    static func cacheID(for source: MetadataSourceDefinition, helpers: String) -> FileMetadataExtractor.ID {
        .script(source.id, revision: source.revision, helpers: helpers)
    }

    static func extractor(for source: MetadataSourceDefinition, helpers: String) -> FileMetadataExtractor {
        FileMetadataExtractor(id: cacheID(for: source, helpers: helpers)) { items, emit in
            for await output in run(source, urls: items.map(\.url), helpers: helpers, priority: .utility) {
                if case .file(let url, let result) = output {
                    switch result {
                    case .fields(let fields): await emit((url, fields))
                    case .skipped: await emit((url, nil))
                    case .failed: break
                    }
                }
            }
        }
    }

    static func run(_ source: MetadataSourceDefinition, urls: [URL], helpers: String,
                    priority: TaskPriority = .userInitiated) -> AsyncStream<Output> {
        AsyncStream { continuation in
            let cancellation = ExternalScript.Cancellation()
            continuation.onTermination = { reason in
                if case .cancelled = reason { cancellation.stop() }
            }
            Task.detached(priority: priority) {
                defer { continuation.finish() }
                let source = source.normalized
                func diagnose(_ text: String, isError: Bool = true) {
                    continuation.yield(.diagnostic(text, isError: isError))
                }
                if let problem = source.configurationProblem {
                    diagnose(problem)
                    return
                }
                let (matching, skipped, failed) = source.classifyFiles(in: urls)
                for url in skipped {
                    continuation.yield(.file(url, .skipped))
                }
                for (url, message) in failed {
                    continuation.yield(.file(url, .failed(message)))
                }
                guard !matching.isEmpty else { return }
                let request = MetadataScriptInput(paths: matching.map(\.path), fields: source.fields.map(\.key))
                let files = request.files
                let byID = Dictionary(uniqueKeysWithValues: zip(files.map(\.id), matching))
                do {
                    var input = try JSONEncoder().encode(request)
                    input.append(0x0A)
                    let directory = FileManager.default.temporaryDirectory
                    let manifest = Data((files.flatMap { [$0.id, $0.path] }.joined(separator: "\0") + "\0").utf8)
                    let prelude = #"CROSSBELT_META_FILES="$1"; shift"#
                    let script = ExternalScript(directory: directory, body: prelude + "\n" + source.script,
                                                arguments: [[.dataFile(manifest)]], helpers: shellHelpers + "\n" + helpers)
                    var validator = MetadataSourceDefinition.OutputValidator(fields: source.fields)
                    var lines = Lines()
                    var received: Set<String> = []
                    var diagnosticCount = 0
                    func reportLine(_ data: Data?, _ number: Int) {
                        guard !cancellation.isStopped else { return }
                        guard let data else {
                            diagnose(L10n.format("Result line %lld is too large.", Int64(number)))
                            return
                        }
                        let record = validator.read(data, number: number, acceptsShellValues: true)
                        if let id = record.id, let file = byID[id], received.insert(id).inserted {
                            if !record.problems.isEmpty {
                                continuation.yield(.file(file, .failed(record.problems.joined(separator: "\n"))))
                            } else if let error = record.error {
                                continuation.yield(.file(file, .failed(error)))
                            } else {
                                continuation.yield(.file(file, .fields(describe(record.values ?? [:], source: source))))
                            }
                        } else if diagnosticCount < 50 {
                            let message = record.problems.first ?? L10n.format("Unexpected file ID “%@”.", record.id ?? "")
                            diagnose(message)
                            diagnosticCount += 1
                            if diagnosticCount == 50 { diagnose(L10n.text("Output truncated.")) }
                        }
                    }
                    let result = script.run(input: input, stdout: { lines.write($0, receive: reportLine) }, cancellation: cancellation)
                    guard !cancellation.isStopped else { return }
                    lines.finish(receive: reportLine)
                    for (file, url) in zip(files, matching) where !received.contains(file.id) {
                        continuation.yield(.file(url, .failed(L10n.text("The script did not return a result."))))
                    }
                    for failure in result.failures { diagnose(failure) }
                    if !result.standardError.isEmpty { diagnose(result.standardError, isError: false) }
                } catch {
                    diagnose(error.localizedDescription)
                }
            }
        }
    }

    private static func describe(_ values: [String: Any], source: MetadataSourceDefinition) -> FileMetadataExtractor.Fields {
        let fields = source.fields.compactMap { field -> (String, FileMetadataValue)? in
            guard let value = values[field.key], let typed = field.decoded(value) else { return nil }
            return (field.key, FileMetadataValue(displayValue(value, field: field), value: typed))
        }
        return Dictionary(uniqueKeysWithValues: fields)
    }

    private static func displayValue(_ value: Any, field: MetadataSourceDefinition.Field) -> String {
        if field.type != .json {
            if let values = value as? [Any] {
                return values.isEmpty ? "[]" : values.map { displayValue($0, field: field) }.joined(separator: ", ")
            }
            if let text = value as? String {
                return field.enumChoices.first { $0.key == text }?.name ?? text
            }
            if field.type == .dimensions, let dimensions = value as? [String: NSNumber],
               let width = dimensions["width"], let height = dimensions["height"] {
                return "\(width) × \(height)"
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
        else { return "—" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Buffers one UTF-8 line across reads, including a final line without a newline.
    private struct Lines {
        private var pending = Data()
        private var oversized = false
        private var number = 0

        mutating func write(_ data: Data, receive: (Data?, Int) -> Void) {
            var start = data.startIndex
            while let end = data[start...].firstIndex(of: 0x0A) {
                append(data[start..<end])
                emit(receive)
                start = data.index(after: end)
            }
            append(data[start...])
        }

        mutating func finish(receive: (Data?, Int) -> Void) {
            if !pending.isEmpty || oversized { emit(receive) }
        }

        private mutating func append(_ bytes: Data) {
            guard !oversized else { return }
            if pending.count + bytes.count <= 1024 * 1024 { pending.append(bytes) }
            else {
                pending.removeAll(keepingCapacity: true)
                oversized = true
            }
        }

        private mutating func emit(_ receive: (Data?, Int) -> Void) {
            number += 1
            receive(oversized ? nil : pending, number)
            pending.removeAll(keepingCapacity: true)
            oversized = false
        }
    }
}
