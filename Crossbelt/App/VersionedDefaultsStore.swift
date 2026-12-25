import Foundation
import OSLog

nonisolated struct VersionedDefaultsDocument<Record: Codable>: Codable {
    let version: Int
    let records: [Record]
}

/// Stores a versioned collection and imports the previous unversioned array once.
final class VersionedDefaultsStore<Record: Codable> {
    private struct Header: Decodable {
        let version: Int
    }

    private enum LoadError: Error {
        case invalidData, unsupportedVersion, invalidMigration
    }

    private let defaults: UserDefaults
    private let key: String
    private let version: Int
    /// Each step reads the entire document at its source version and produces the next version.
    private let migrations: [Int: (Data) throws -> Data]
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Crossbelt", category: "Preferences")
    private var canWrite = false

    init(defaults: UserDefaults, key: String, version: Int = 1, migrations: [Int: (Data) throws -> Data] = [:]) {
        self.defaults = defaults
        self.key = key
        self.version = version
        self.migrations = migrations
    }

    func load(importing legacyKey: String, transform: ([Record]) -> [Record] = { $0 }) -> [Record] {
        canWrite = false
        let decoder = JSONDecoder()
        do {
            let records: [Record]
            if let stored = try data(for: key) {
                let updated = try migrate(stored, using: decoder)
                records = try decoder.decode(VersionedDefaultsDocument<Record>.self, from: updated).records
                if updated != stored { try write(records) }
            } else if let legacy = try data(for: legacyKey) {
                records = transform(try decoder.decode([Record].self, from: legacy))
                try write(records)
            } else {
                records = []
            }
            canWrite = true
            return records
        } catch {
            logger.error("Could not load preferences for \(self.key, privacy: .public). Writes are disabled.")
            return []
        }
    }

    func save(_ records: [Record]) -> Bool {
        guard canWrite else { return false }
        do {
            try write(records)
            return true
        } catch {
            logger.error("Could not save preferences for \(self.key, privacy: .public).")
            return false
        }
    }

    private func data(for key: String) throws -> Data? {
        guard let value = defaults.object(forKey: key) else { return nil }
        guard let data = value as? Data else { throw LoadError.invalidData }
        return data
    }

    private func migrate(_ stored: Data, using decoder: JSONDecoder) throws -> Data {
        var data = stored
        var storedVersion = try decoder.decode(Header.self, from: data).version
        guard storedVersion >= 1, storedVersion <= version else { throw LoadError.unsupportedVersion }
        while storedVersion < version {
            guard let step = migrations[storedVersion] else { throw LoadError.unsupportedVersion }
            data = try step(data)
            storedVersion += 1
            guard try decoder.decode(Header.self, from: data).version == storedVersion else {
                throw LoadError.invalidMigration
            }
        }
        return data
    }

    private func write(_ records: [Record]) throws {
        let data = try JSONEncoder().encode(VersionedDefaultsDocument(version: version, records: records))
        defaults.set(data, forKey: key)
    }
}
