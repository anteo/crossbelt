import Foundation

nonisolated enum CrossbeltCLI {
    static let launchArgument = "--crossbelt-cli"
    private static let metadataUsage = """
    crossbelt_cli metadata [--fields KEY[,KEY…]] PATH…
    crossbelt_cli metadata --stdin [--fields KEY[,KEY…]]
    Without --fields, --stdin uses the source's field IDs and PATH… lists all available fields.
    """
    private static let usage = "Crossbelt commands\n\(metadataUsage)\ncrossbelt_cli help"

    private struct Result: Encodable {
        let id: String
        let path: String
        let fields: [String: MetadataValue]?
        let error: String?
    }

    static func run(_ arguments: [String]) async -> Int32 {
        switch arguments.first {
        case "metadata":
            return await metadata(arguments.dropFirst())
        case nil, "help", "--help", "-h":
            try? FileHandle.standardOutput.write(contentsOf: Data((usage + "\n").utf8))
            return 0
        case let command?:
            writeError("Unknown command “\(command)”.\n\(usage)")
            return 2
        }
    }

    private static func metadata(_ options: ArraySlice<String>) async -> Int32 {
        if options.count == 1, options.first == "--help" || options.first == "-h" {
            try? FileHandle.standardOutput.write(contentsOf: Data((metadataUsage + "\n").utf8))
            return 0
        }
        var paths = options
        var fromStandardInput = false
        var requestedFields: Set<String>?
        parseOptions: while let option = paths.first, option.hasPrefix("--") {
            paths.removeFirst()
            switch option {
            case "--":
                break parseOptions
            case "--stdin" where !fromStandardInput:
                fromStandardInput = true
            case "--fields" where requestedFields == nil:
                guard let names = paths.popFirst(), !names.hasPrefix("--") else {
                    writeError("Provide a comma-separated list after --fields.")
                    return 2
                }
                let keys = names.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard !keys.isEmpty, keys.allSatisfy({ !$0.isEmpty }) else {
                    writeError("Provide a comma-separated list after --fields.")
                    return 2
                }
                requestedFields = Set(keys)
            default:
                writeError(metadataUsage)
                return 2
            }
        }
        guard fromStandardInput ? paths.isEmpty : !paths.isEmpty else {
            writeError(metadataUsage)
            return 2
        }

        do {
            let input: MetadataScriptInput
            if fromStandardInput {
                let data = try FileHandle.standardInput.readToEnd() ?? Data()
                input = try JSONDecoder().decode(MetadataScriptInput.self, from: data)
            } else {
                input = MetadataScriptInput(paths: Array(paths))
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let selection = requestedFields ?? input.fields.map(Set.init)
            var failed = false
            for file in input.files {
                let url = URL(fileURLWithPath: file.path, isDirectory: false)
                let fields = await LocalMediaMetadata.readFields(at: url, requested: selection)
                let error = fields == nil ? L10n.text("Could not read photo or audio metadata.") : nil
                failed = failed || error != nil
                var line = try encoder.encode(Result(id: file.id, path: file.path, fields: fields, error: error))
                line.append(0x0A)
                try FileHandle.standardOutput.write(contentsOf: line)
            }
            // In a source, each file reports its own outcome through the JSON Lines protocol.
            return failed && !fromStandardInput ? 1 : 0
        } catch {
            writeError(error.localizedDescription)
            return 1
        }
    }

    private static func writeError(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }
}

extension MetadataValue: Encodable {
    nonisolated func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let text), .date(let text), .localDateTime(let text), .dateTime(let text), .enumeration(let text):
            try value.encode(text)
        case .integer(let number), .duration(let number), .byteSize(let number):
            try value.encode(number)
        case .unsignedInteger(let number): try value.encode(number)
        case .decimal(let number): try value.encode(number)
        case .boolean(let boolean): try value.encode(boolean)
        case .dimensions(let width, let height): try value.encode(["width": width, "height": height])
        case .list(let list): try value.encode(list)
        case .object(let object): try value.encode(object)
        case .null: try value.encodeNil()
        }
    }
}
