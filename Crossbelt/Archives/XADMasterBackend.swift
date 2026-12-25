private import ArchiveXADBridge
import Foundation

nonisolated struct ArchiveBackendRouter: ArchiveBackend {
    private let libarchive = LibarchiveBackend()

    func index(at url: URL, password: String?) throws -> ArchiveIndex {
        try read(at: url, password: password) { try $0.index(at: url, password: password) }
    }

    func extract(_ path: [String], from url: URL, to output: URL, password: String?,
                 reportBytes: (@Sendable (Int64) -> Void)?) throws -> Data {
        try read(at: url, password: password) {
            try $0.extract(path, from: url, to: output, password: password, reportBytes: reportBytes)
        }
    }

    func write(_ changes: ArchiveChanges, from url: URL, index: ArchiveIndex, to output: URL,
               reportProgress: (Double) -> Void) throws {
        try libarchive.write(changes, from: url, index: index, to: output, reportProgress: reportProgress)
    }

    private func read<T>(at url: URL, password: String?, _ operation: (any ArchiveBackend) throws -> T) throws -> T {
        if let format = try xadFormat(at: url) {
            do {
                return try operation(XADMasterBackend(format: format))
            } catch ArchiveFailure.unsupported where password == nil {
                // libarchive can read some compression methods that XADMaster does not recognize.
            }
        }
        return try operation(libarchive)
    }

    private func xadFormat(at url: URL) throws -> ArchiveFormat? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let signature = try handle.read(upToCount: 8) ?? Data()
        if signature.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) {
            return .sevenZip
        }
        if signature.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07]) ||
            signature.starts(with: [0x52, 0x45, 0x7e, 0x5e]) {
            return .rar
        }
        return nil
    }
}

nonisolated struct XADMasterBackend: ArchiveBackend {
    let format: ArchiveFormat

    func index(at url: URL, password: String?) throws -> ArchiveIndex {
        try withArchive(at: url, password: password) { archive in
            var entries: [[String]: ArchiveEntry] = [:]
            for entry in archive.entries {
                guard let path = ArchiveEntry.pathComponents(entry.path), !path.isEmpty else { continue }
                let kind: ArchiveEntry.Kind = switch entry.kind {
                case .file: .file
                case .directory: .directory
                case .link: .link
                default: .other
                }
                let member = ArchiveEntry(path: path, kind: kind, size: max(0, entry.size?.int64Value ?? 0),
                                          modified: entry.modified, encrypted: entry.encrypted)
                // Ambiguous paths remain visible but may not be extracted.
                entries[path] = entries[path] == nil ? member : ArchiveEntry(path: path, kind: .other)
            }
            return ArchiveIndex(format: format, entries: entries, hardLinks: [:],
                                canRewrite: false, canReadEncryptedEntries: true,
                                requiresPasswordForIndex: archive.requestedCatalogPassword)
        }
    }

    func extract(_ path: [String], from url: URL, to output: URL, password: String?,
                 reportBytes: (@Sendable (Int64) -> Void)?) throws -> Data {
        try withArchive(at: url, password: password) { archive in
            let entries = archive.entries.filter { ArchiveEntry.pathComponents($0.path) == path }
            guard entries.count == 1, let entry = entries.first, entry.kind == .file else {
                throw ArchiveFailure.cannotReadEntry
            }
            let stream = try archive.stream(for: entry)
            return try writeExtractedEntry(to: output, reportBytes: reportBytes) { consume in
                while true {
                    try Task.checkCancellation()
                    let more = try autoreleasepool {
                        let data = try stream.read(upTo: 128 * 1024)
                        guard !data.isEmpty else { return false }
                        try consume(data)
                        return true
                    }
                    if !more { break }
                }
                return entry.modified
            }
        }
    }

    func write(_ changes: ArchiveChanges, from url: URL, index: ArchiveIndex, to output: URL,
               reportProgress: (Double) -> Void) throws {
        throw CocoaError(.fileWriteNoPermission)
    }

    private func withArchive<T>(at url: URL, password: String?, _ operation: (FTXADArchive) throws -> T) throws -> T {
        do {
            try Task.checkCancellation()
            return try autoreleasepool {
                let archive = try FTXADArchive(url: url, password: password, cancelled: { Task.isCancelled })
                return try operation(archive)
            }
        } catch let error as NSError where error.domain == FTXADErrorDomain {
            switch FTXADErrorCode(rawValue: error.code) {
            case .passwordRequired: throw ArchiveFailure.passwordRequired
            case .incorrectPassword: throw ArchiveFailure.incorrectPassword
            case .cancelled: throw CancellationError()
            case .unsupported: throw ArchiveFailure.unsupported(error.localizedDescription)
            default: throw ArchiveFailure.library(error.localizedDescription)
            }
        }
    }
}
