import Foundation
import SQLite3

nonisolated struct SyncFolderIdentity: Equatable, Sendable {
    let key: String
    let isLocal: Bool

    init(_ components: [String], isLocal: Bool = false) {
        key = components.map { "\($0.utf8.count):\($0)" }.joined()
        self.isLocal = isLocal
    }

    static func forVolume(_ folder: URL) -> Self? {
        let directory = folder.resolvingSymlinksInPath().standardizedFileURL
        guard let volume = try? directory.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey, .volumeUUIDStringKey]),
              let root = volume.volume else { return nil }
        let path = FileReference.relativePath(of: directory, under: root)
        if let address = ConnectionSessions.remountAddress(root) {
            return path.map { mounted(address, path: $0) }
        }
        guard volume.volumeIsLocal == true, let uuid = volume.volumeUUIDString else { return nil }
        if let path { return Self(["volume", uuid] + path, isLocal: true) }
        // APFS firmlinks can expose a folder outside its volume's mount-point path.
        return Self(["local", uuid, directory.path], isLocal: true)
    }

    static func mounted(_ address: String, path: [String]) -> Self {
        Self(["mount", address] + path)
    }

}

nonisolated struct SyncFolderPair: Sendable {
    let left: SyncFolderIdentity
    let right: SyncFolderIdentity

    init?(left: SyncFolderIdentity, right: SyncFolderIdentity) {
        guard left.key != right.key else { return nil }
        self.left = left
        self.right = right
    }

    var leftIsFirst: Bool { left.key < right.key }
    var first: String { leftIsFirst ? left.key : right.key }
    var second: String { leftIsFirst ? right.key : left.key }

    func record(left: ReviewedFileCopy.Metadata, right: ReviewedFileCopy.Metadata, checksum: Data? = nil) -> SyncHistory.Record {
        leftIsFirst ? .init(first: left, second: right, checksum: checksum)
                    : .init(first: right, second: left, checksum: checksum)
    }

    func sides(of record: SyncHistory.Record) -> (left: ReviewedFileCopy.Metadata, right: ReviewedFileCopy.Metadata) {
        leftIsFirst ? (record.first, record.second) : (record.second, record.first)
    }
}

actor SyncHistory {
    nonisolated struct ChoiceKey: Hashable, Sendable {
        let path: String
        let isFolder: Bool
    }

    nonisolated struct Record: Codable, Sendable {
        let first: ReviewedFileCopy.Metadata
        let second: ReviewedFileCopy.Metadata
        let checksum: Data?
    }

    nonisolated struct Copy: Sendable {
        let store: SyncHistory
        let pair: SyncFolderPair
        let path: String
        let toRight: Bool

        func save(source: ReviewedFileCopy.Metadata, destination: ReviewedFileCopy.Metadata, checksum: Data,
                  observed: Date) async {
            let record = pair.record(left: toRight ? source : destination, right: toRight ? destination : source,
                                     checksum: checksum)
            do { try await store.save([path: record], for: pair, observed: observed) }
            catch { NSLog("Crossbelt sync history: %@", error.localizedDescription) }
        }
    }

    nonisolated static let shared = SyncHistory(url: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/Crossbelt/SyncState.sqlite"))

    private let url: URL

    init(url: URL) { self.url = url }

    func records(for pair: SyncFolderPair) throws -> [String: Record] {
        guard try exists() else { return [:] }
        return try withDatabase { db in
            let statement = try prepare("SELECT path, record FROM sync_files WHERE folder_a = ? AND folder_b = ?", in: db)
            defer { sqlite3_finalize(statement) }
            try bind(pair.first, to: 1, in: statement, db: db)
            try bind(pair.second, to: 2, in: statement, db: db)
            let decoder = JSONDecoder()
            var records: [String: Record] = [:]
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                try Task.checkCancellation()
                guard let path = sqlite3_column_text(statement, 0), let bytes = sqlite3_column_blob(statement, 1) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
                records[String(cString: path)] = try decoder.decode(Record.self, from: data)
                result = sqlite3_step(statement)
            }
            try check(result, expected: SQLITE_DONE, in: db)
            return records
        }
    }

    func choices(for pair: SyncFolderPair) throws -> [ChoiceKey: SyncAction] {
        guard try exists() else { return [:] }
        return try withDatabase { db in
            let statement = try prepare(
                "SELECT path, folder, action FROM sync_choices WHERE folder_a = ? AND folder_b = ?", in: db
            )
            defer { sqlite3_finalize(statement) }
            try bind(pair.first, to: 1, in: statement, db: db)
            try bind(pair.second, to: 2, in: statement, db: db)
            var choices: [ChoiceKey: SyncAction] = [:]
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                try Task.checkCancellation()
                guard let path = sqlite3_column_text(statement, 0), let value = sqlite3_column_text(statement, 2) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let key = ChoiceKey(path: String(cString: path), isFolder: sqlite3_column_int(statement, 1) != 0)
                switch String(cString: value) {
                case "skip": choices[key] = .skip
                case "first": choices[key] = pair.leftIsFirst ? .toLeft : .toRight
                case "second": choices[key] = pair.leftIsFirst ? .toRight : .toLeft
                default: throw CocoaError(.fileReadCorruptFile)
                }
                result = sqlite3_step(statement)
            }
            try check(result, expected: SQLITE_DONE, in: db)
            return choices
        }
    }

    private func writeChoices(_ edits: [ChoiceKey: SyncAction?], for pair: SyncFolderPair, in db: OpaquePointer) throws {
        guard !edits.isEmpty else { return }
        let upsert = try prepare("""
            INSERT INTO sync_choices (folder_a, folder_b, path, folder, action) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(folder_a, folder_b, path, folder) DO UPDATE SET action = excluded.action
            """, in: db)
        defer { sqlite3_finalize(upsert) }
        let remove = try prepare(
            "DELETE FROM sync_choices WHERE folder_a = ? AND folder_b = ? AND path = ? AND folder = ?", in: db
        )
        defer { sqlite3_finalize(remove) }
        for (key, action) in edits {
            let value: String?
            switch action {
            case .skip: value = "skip"
            case .toLeft: value = pair.leftIsFirst ? "first" : "second"
            case .toRight: value = pair.leftIsFirst ? "second" : "first"
            case .trash: continue
            case nil: value = nil
            }
            let statement = value == nil ? remove : upsert
            try bind(pair.first, to: 1, in: statement, db: db)
            try bind(pair.second, to: 2, in: statement, db: db)
            try bind(key.path, to: 3, in: statement, db: db)
            try check(sqlite3_bind_int(statement, 4, key.isFolder ? 1 : 0), in: db)
            if let value { try bind(value, to: 5, in: statement, db: db) }
            try check(sqlite3_step(statement), expected: SQLITE_DONE, in: db)
            try check(sqlite3_reset(statement), in: db)
        }
    }

    func save(_ records: [String: Record], for pair: SyncFolderPair, observed: Date,
              choices: [ChoiceKey: SyncAction?] = [:]) throws {
        guard !records.isEmpty || !choices.isEmpty else { return }
        try withDatabase { db in
            try transaction(db) {
                try writeChoices(choices, for: pair, in: db)
                guard !records.isEmpty else { return }
                let statement = try prepare("""
                    INSERT INTO sync_files (folder_a, folder_b, path, record, observed)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(folder_a, folder_b, path) DO UPDATE SET record = excluded.record, observed = excluded.observed
                    WHERE excluded.observed > sync_files.observed
                    """, in: db)
                defer { sqlite3_finalize(statement) }
                let encoder = JSONEncoder()
                try bind(pair.first, to: 1, in: statement, db: db)
                try bind(pair.second, to: 2, in: statement, db: db)
                try check(sqlite3_bind_double(statement, 5, observed.timeIntervalSinceReferenceDate), in: db)
                for (path, record) in records {
                    try bind(path, to: 3, in: statement, db: db)
                    let data = try encoder.encode(record)
                    let result = data.withUnsafeBytes {
                        sqlite3_bind_blob(statement, 4, $0.baseAddress, Int32($0.count), Self.transient)
                    }
                    try check(result, in: db)
                    try check(sqlite3_step(statement), expected: SQLITE_DONE, in: db)
                    try check(sqlite3_reset(statement), in: db)
                }
            }
        }
    }

    private func exists() throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    private func transaction(_ db: OpaquePointer, _ operation: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE", in: db)
        do {
            try operation()
            try execute("COMMIT", in: db)
        } catch {
            try? execute("ROLLBACK", in: db)
            throw error
        }
    }

    private func withDatabase<T>(_ operation: (OpaquePointer) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(db) }
        guard let db else { throw CocoaError(.fileReadUnknown) }
        try check(result, in: db)
        try check(sqlite3_busy_timeout(db, 3_000), in: db)
        try execute("""
            CREATE TABLE IF NOT EXISTS sync_files (
                folder_a TEXT NOT NULL, folder_b TEXT NOT NULL, path TEXT NOT NULL,
                record BLOB NOT NULL, observed REAL NOT NULL,
                PRIMARY KEY (folder_a, folder_b, path)
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS sync_choices (
                folder_a TEXT NOT NULL, folder_b TEXT NOT NULL, path TEXT NOT NULL,
                folder INTEGER NOT NULL, action TEXT NOT NULL,
                PRIMARY KEY (folder_a, folder_b, path, folder)
            ) WITHOUT ROWID;
            """, in: db)
        return try operation(db)
    }

    private func check(_ result: Int32, expected: Int32 = SQLITE_OK, in db: OpaquePointer) throws {
        guard result == expected else {
            throw NSError(domain: "Crossbelt.SyncHistory", code: Int(result),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
    }

    private func execute(_ sql: String, in db: OpaquePointer) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil), in: db)
    }

    private func prepare(_ sql: String, in db: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil), in: db)
        guard let statement else { throw CocoaError(.fileReadCorruptFile) }
        return statement
    }

    private func bind(_ text: String, to index: Int32, in statement: OpaquePointer, db: OpaquePointer) throws {
        try check(sqlite3_bind_text(statement, index, text, -1, Self.transient), in: db)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
