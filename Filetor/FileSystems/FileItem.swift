import Foundation

nonisolated struct FileAccessMetadata: Hashable, Sendable {
    static let columns: Set<String> = ["permissions", "owner", "group"]

    static var needsLocalRead: Bool {
        let defaults = UserDefaults.standard
        let visible = defaults.stringArray(forKey: "fileColumns") ?? []
        return !columns.isDisjoint(with: visible) || columns.contains(defaults.string(forKey: "sortKey") ?? "")
    }

    let mode: Int?
    let owner: String?
    let group: String?

    init(mode: Int?, owner: String?, group: String?) {
        self.mode = mode.map { $0 & 0o7777 }
        self.owner = owner
        self.group = group
    }

    var permissionsText: String? {
        guard let mode else { return nil }
        let flags = [(0o400, 0o200, 0o100, 0o4000, "s", "S"),
                     (0o040, 0o020, 0o010, 0o2000, "s", "S"),
                     (0o004, 0o002, 0o001, 0o1000, "t", "T")]
        let symbolic = flags.map { read, write, execute, special, active, inactive in
            let executable = mode & execute != 0
            let last = mode & special != 0 ? (executable ? active : inactive) : (executable ? "x" : "-")
            return (mode & read != 0 ? "r" : "-") + (mode & write != 0 ? "w" : "-") + last
        }.joined()
        return "\(symbolic) (\(String(format: "%03o", UInt32(mode))))"
    }
}

nonisolated struct FileItem: Identifiable, Hashable, Sendable {
    let reference: FileReference
    var url: URL { reference.url }
    let name: String
    let isDirectory: Bool
    /// A bundle such as an app: it is a folder on disk but shown as one file.
    let isPackage: Bool
    /// An alias or a symbolic link.
    let isLink: Bool
    var size: Int64
    let hasKnownSize: Bool
    /// True once the total size of a folder has been calculated.
    var sizeCalculated = false
    var sizePending = false
    /// Folder of a recursive search result, relative to the searched folder (empty otherwise).
    var folder = ""
    /// Reason this directory could not be read during recursive search.
    var folderReadError: String?
    let modified: Date
    let kind: String
    let created: Date
    let added: Date
    let lastOpened: Date
    let access: FileAccessMetadata?
    let providerVersion: String?
    /// Finder tag names (standard colour tags and named tags).
    var tags: [String]

    var id: URL { url }

    /// The name as shown in lists: without the extension when the extensions are turned off. Folders keep their full name.
    func displayName(showExtension: Bool) -> String {
        if showExtension || (isDirectory && !isPackage) { return name }
        let base = (name as NSString).deletingPathExtension
        return base.isEmpty ? name : base
    }

    /// A folder whose content can be opened in place in the list.
    var expandable: Bool { isDirectory && !isPackage }

    /// Tag names as one text, used for sorting the Tags column.
    var tagsText: String { tags.joined(separator: " ") }

    var permissionBits: Int { access?.mode ?? -1 }
    var ownerName: String { access?.owner ?? "" }
    var groupName: String { access?.group ?? "" }

    init(reference: FileReference, isDirectory: Bool, isPackage: Bool = false, isLink: Bool = false,
         size: Int64 = 0, modified: Date = .distantPast, kind: String = "", created: Date = .distantPast,
         added: Date = .distantPast, lastOpened: Date = .distantPast, tags: [String] = [], access: FileAccessMetadata? = nil,
         providerVersion: String? = nil, hasKnownSize: Bool = true) {
        self.reference = reference
        self.name = reference.url.lastPathComponent
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isLink = isLink
        self.size = size
        self.hasKnownSize = hasKnownSize
        self.modified = modified
        self.kind = kind
        self.created = created
        self.added = added
        self.lastOpened = lastOpened
        self.tags = tags
        self.access = access
        self.providerVersion = providerVersion
    }
}

nonisolated struct FolderListing: Sendable {
    var items: [FileItem]
    var signature: Int
    var error: String? = nil
}
