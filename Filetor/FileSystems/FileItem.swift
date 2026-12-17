import Foundation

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
    /// True once the total size of a folder has been calculated.
    var sizeCalculated = false
    var sizePending = false
    /// Folder of a recursive search result, relative to the searched folder (empty otherwise).
    var folder = ""
    let modified: Date
    let kind: String
    let created: Date
    let added: Date
    let lastOpened: Date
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

    init(reference: FileReference, isDirectory: Bool, isPackage: Bool = false, isLink: Bool = false,
         size: Int64 = 0, modified: Date = .distantPast, kind: String = "", created: Date = .distantPast,
         added: Date = .distantPast, lastOpened: Date = .distantPast, tags: [String] = []) {
        self.reference = reference
        self.name = reference.url.lastPathComponent
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isLink = isLink
        self.size = size
        self.modified = modified
        self.kind = kind
        self.created = created
        self.added = added
        self.lastOpened = lastOpened
        self.tags = tags
    }
}

nonisolated struct FolderListing: Sendable {
    var items: [FileItem]
    var signature: Int
    var error: String? = nil
}
