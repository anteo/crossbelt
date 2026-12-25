import CLibArchive
import Darwin
import Foundation

nonisolated struct LibarchiveBackend: ArchiveBackend {
    private func format(of reader: OpaquePointer) throws -> ArchiveFormat {
        switch archive_format(reader) & ARCHIVE_FORMAT_BASE_MASK {
        case ARCHIVE_FORMAT_ZIP: return .zip
        case ARCHIVE_FORMAT_7ZIP: return .sevenZip
        case ARCHIVE_FORMAT_RAR, ARCHIVE_FORMAT_RAR_V5: return .rar
        case ARCHIVE_FORMAT_TAR:
            guard archive_filter_count(reader) <= 2 else { throw CocoaError(.featureUnsupported) }
            switch archive_filter_code(reader, 0) {
            case ARCHIVE_FILTER_NONE: return .tar(.none)
            case ARCHIVE_FILTER_GZIP: return .tar(.gzip)
            case ARCHIVE_FILTER_BZIP2: return .tar(.bzip2)
            case ARCHIVE_FILTER_XZ: return .tar(.xz)
            default: throw CocoaError(.featureUnsupported)
            }
        default: throw CocoaError(.featureUnsupported)
        }
    }

    private func configure(_ writer: OpaquePointer, for format: ArchiveFormat) throws {
        switch format {
        case .zip:
            try check(archive_write_set_format_zip(writer), writer)
        case .tar(let compression):
            try check(archive_write_set_format_pax_restricted(writer), writer)
            switch compression {
            case .none: break
            case .gzip: try check(archive_write_add_filter(writer, ARCHIVE_FILTER_GZIP), writer)
            case .bzip2: try check(archive_write_add_filter(writer, ARCHIVE_FILTER_BZIP2), writer)
            case .xz: try check(archive_write_add_filter(writer, ARCHIVE_FILTER_XZ), writer)
            }
        case .sevenZip, .rar:
            throw CocoaError(.featureUnsupported)
        }
    }

    private func entry(from header: OpaquePointer) -> ArchiveEntry? {
        guard let pointer = archive_entry_pathname_utf8(header) ?? archive_entry_pathname(header),
              let name = String(validatingCString: pointer),
              let path = ArchiveEntry.pathComponents(name) else { return nil }
        let type = archive_entry_filetype(header)
        let kind: ArchiveEntry.Kind
        if archive_entry_hardlink(header) != nil || type == 0o120000 { kind = .link }
        else if type == 0o040000 { kind = .directory }
        else if type == 0o100000 { kind = .file }
        else { kind = .other }
        let date = archive_entry_mtime_is_set(header) == 0 ? nil :
            Date(timeIntervalSince1970: Double(archive_entry_mtime(header)))
        return ArchiveEntry(path: path, kind: kind, size: max(0, archive_entry_size(header)), modified: date,
                            encrypted: archive_entry_is_encrypted(header) != 0)
    }

    func index(at url: URL, password: String?) throws -> ArchiveIndex {
        try withReader(url, password: password) { reader in
            var entries: [[String]: ArchiveEntry] = [:]
            var hardLinks: [[String]: [String]] = [:]
            var unambiguous = true
            try readHeaders(reader) { header in
                guard let entry = entry(from: header) else {
                    unambiguous = false
                    return true
                }
                guard !entry.path.isEmpty else { return true }
                let previous = entries[entry.path]
                if previous != nil { unambiguous = false }
                else { entries[entry.path] = entry }
                if let pointer = archive_entry_hardlink_utf8(header) ?? archive_entry_hardlink(header) {
                    if let target = String(validatingCString: pointer), let path = ArchiveEntry.pathComponents(target), !path.isEmpty {
                        hardLinks[entry.path] = path
                    } else {
                        unambiguous = false
                    }
                }
                return true
            }
            let format = try format(of: reader)
            let writable = switch format {
            case .zip, .tar: true
            case .sevenZip, .rar: false
            }
            let canRewrite = writable && unambiguous && archive_read_has_encrypted_entries(reader) <= 0
                && !entries.values.contains(where: { $0.encrypted || $0.kind == .other })
            return ArchiveIndex(format: format, entries: entries, hardLinks: hardLinks,
                                canRewrite: canRewrite, canReadEncryptedEntries: format == .zip)
        }
    }

    @discardableResult
    func extract(_ path: [String], from url: URL, to output: URL, password: String? = nil,
                        reportBytes: (@Sendable (Int64) -> Void)?) throws -> Data {
        try writeExtractedEntry(to: output, reportBytes: reportBytes) { consume in
            try withReader(url, password: password) { reader in
                var found: ArchiveEntry?
                try readHeaders(reader) { header in
                    guard let entry = entry(from: header), entry.path == path else { return true }
                    guard entry.kind == .file else { throw ArchiveFailure.cannotReadEntry }
                    if entry.encrypted {
                        guard try format(of: reader) == .zip else { throw ArchiveFailure.cannotReadEntry }
                        guard password != nil else { throw ArchiveFailure.passwordRequired }
                    }
                    try stream(reader) { try consume(Data($0)) }
                    found = entry
                    return false
                }
                guard let found else { throw CocoaError(.fileReadNoSuchFile) }
                return found.modified
            }
        }
    }

    func write(_ changes: ArchiveChanges, from url: URL, index: ArchiveIndex, to output: URL,
               reportProgress: (Double) -> Void) throws {
        guard index.canRewrite else { throw CocoaError(.fileWriteNoPermission) }
        let inputSize = try changes.entries.values.compactMap(\.inputFile).reduce(0.0) { size, file in
            try size + Double(CopiedFileVersion.metadata(at: file).size)
        }
        let total = index.entries.values.reduce(inputSize) { size, entry in
            entry.kind == .file && changes.omission(for: entry.path) == nil ? size + Double(entry.size) : size
        }
        var done = 0.0
        try rewrite(url, to: output, format: index.format, changes: changes) { bytes in
            done += Double(bytes)
            reportProgress(min(1, done / max(total, 1)))
        }
    }

    private func rewrite(_ url: URL, to output: URL, format: ArchiveFormat, changes: ArchiveChanges,
                         processed: (Int) -> Void) throws {
        guard let writer = archive_write_new() else { throw CocoaError(.fileWriteUnknown) }
        defer { archive_write_free(writer) }
        try configure(writer, for: format)
        try check(output.path.withCString { archive_write_open_filename(writer, $0) }, writer)
        try withReader(url) { reader in
            try readHeaders(reader) { header in
                if let entry = entry(from: header), let omission = changes.omission(for: entry.path) {
                    if case .replace(let file) = omission {
                        guard let copy = archive_entry_clone(header) else { throw CocoaError(.fileWriteUnknown) }
                        defer { archive_entry_free(copy) }
                        try writeNewContents(of: copy, from: file, to: writer, processed: processed)
                    }
                    return true
                }
                guard let copy = archive_entry_clone(header) else { throw CocoaError(.fileWriteUnknown) }
                defer { archive_entry_free(copy) }
                try check(archive_write_header(writer, copy), writer)
                try stream(reader) {
                    try write($0, to: writer)
                    processed($0.count)
                }
                try check(archive_write_finish_entry(writer), writer)
                return true
            }
        }
        for path in changes.entries.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            try Task.checkCancellation()
            if case .add(let directory, let file)? = changes.entries[path] {
                try add(path, directory: directory, file: file, to: writer, processed: processed)
            }
        }
        try check(archive_write_close(writer), writer)
    }

    private func withReader<T>(_ url: URL, password: String? = nil,
                                      _ read: (OpaquePointer) throws -> T) throws -> T {
        var exhausted = false
        return try withUnsafeMutablePointer(to: &exhausted) { exhausted in
            guard let reader = archive_read_new() else { throw CocoaError(.fileReadUnknown) }
            defer { archive_read_free(reader) }
            for setup in [
                archive_read_support_filter_gzip, archive_read_support_filter_bzip2, archive_read_support_filter_xz,
                archive_read_support_format_zip, archive_read_support_format_tar, archive_read_support_format_7zip,
                archive_read_support_format_rar, archive_read_support_format_rar5,
            ] {
                try check(setup(reader), reader)
            }
            if let password {
                guard !password.isEmpty, !password.contains("\0") else { throw ArchiveFailure.incorrectPassword }
                try check(password.withCString { archive_read_add_passphrase(reader, $0) }, reader)
                // libarchive requests another candidate only after rejecting the registered one.
                try check(archive_read_set_passphrase_callback(reader, exhausted) { _, context in
                    context?.assumingMemoryBound(to: Bool.self).pointee = true
                    return nil
                }, reader)
            }
            try check(url.path.withCString { archive_read_open_filename(reader, $0, 128 * 1024) }, reader)
            do {
                return try read(reader)
            } catch let error as ArchiveFailure {
                if exhausted.pointee, case .library = error { throw ArchiveFailure.incorrectPassword }
                throw error
            }
        }
    }

    private func readHeaders(_ reader: OpaquePointer, visit: (OpaquePointer) throws -> Bool) throws {
        var entry: OpaquePointer?
        while true {
            try Task.checkCancellation()
            let status = archive_read_next_header(reader, &entry)
            if status == ARCHIVE_EOF { return }
            try check(status, reader)
            guard let entry else { throw CocoaError(.fileReadCorruptFile) }
            if try !visit(entry) { return }
        }
    }

    private func stream(_ reader: OpaquePointer, consume: (UnsafeRawBufferPointer) throws -> Void) throws {
        var storage = [UInt8](repeating: 0, count: 128 * 1024)
        try storage.withUnsafeMutableBytes { buffer in
            while true {
                try Task.checkCancellation()
                let read = archive_read_data(reader, buffer.baseAddress, buffer.count)
                if read == 0 { return }
                if read < 0 { throw failure(reader) }
                try consume(UnsafeRawBufferPointer(start: buffer.baseAddress, count: read))
            }
        }
    }

    private func add(_ path: [String], directory: Bool, file: URL?, to writer: OpaquePointer, processed: (Int) -> Void) throws {
        guard let entry = archive_entry_new() else { throw CocoaError(.fileWriteUnknown) }
        defer { archive_entry_free(entry) }
        let name = path.joined(separator: "/") + (directory ? "/" : "")
        name.withCString { archive_entry_set_pathname_utf8(entry, $0) }
        archive_entry_set_filetype(entry, directory ? 0o040000 : 0o100000)
        archive_entry_set_perm(entry, directory ? 0o755 : 0o644)
        try writeNewContents(of: entry, from: file, to: writer, processed: processed)
    }

    private func writeNewContents(of entry: OpaquePointer, from file: URL?, to writer: OpaquePointer,
                                         processed: (Int) -> Void) throws {
        let handle = try file.map { try FileHandle(forReadingFrom: $0) }
        defer { try? handle?.close() }
        let size: Int64
        let modified: Int
        if let handle {
            // Read the header metadata from the same file descriptor as the contents.
            var info = stat()
            guard Darwin.fstat(handle.fileDescriptor, &info) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            size = try CopiedFileVersion.Metadata(info).size
            modified = info.st_mtimespec.tv_sec
        } else {
            size = 0
            modified = Int(Date.now.timeIntervalSince1970)
        }
        archive_entry_set_size(entry, size)
        archive_entry_set_mtime(entry, modified, 0)
        archive_entry_sparse_clear(entry)
        try check(archive_write_header(writer, entry), writer)
        if let handle {
            var remaining = size
            while let chunk = try handle.read(upToCount: 128 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                let count = Int64(chunk.count)
                guard count <= remaining else { throw ArchiveFailure.changed }
                try chunk.withUnsafeBytes { try write($0, to: writer) }
                remaining -= count
                processed(chunk.count)
            }
            guard remaining == 0 else { throw ArchiveFailure.changed }
        }
        try check(archive_write_finish_entry(writer), writer)
    }

    private func write(_ data: UnsafeRawBufferPointer, to writer: OpaquePointer) throws {
        var offset = 0
        while offset < data.count {
            let written = archive_write_data(writer, data.baseAddress?.advanced(by: offset), data.count - offset)
            guard written > 0 else { throw failure(writer) }
            offset += written
        }
    }

    private func check(_ status: Int32, _ archive: OpaquePointer) throws {
        guard status >= ARCHIVE_OK else { throw failure(archive) }
    }

    private func failure(_ archive: OpaquePointer) -> ArchiveFailure {
        let message = archive_error_string(archive).flatMap { String(validatingCString: $0) }
        return .library(message ?? L10n.text("The archive operation failed."))
    }
}
