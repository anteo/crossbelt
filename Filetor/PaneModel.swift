import SwiftUI
import Observation

@Observable
final class PaneModel: Identifiable {
    let id = UUID()
    private let folderLocation: PaneLocation
    private(set) var location: PaneLocation
    let columns = FileColumnState()
    var iconSelectionCursor = FileSelectionCursor()
    private var folder: FolderContents
    var currentURL: URL { folder.url }
    private(set) var pathRoot = FolderPathRoot.placeholder(for: URL(filePath: "/", directoryHint: .isDirectory))
    @ObservationIgnored private var pathRootCandidate: URL?
    @ObservationIgnored private var pathRootTask: Task<Void, Never>?
    var items: [FileItem] { folder.items }
    var errorMessage: String? { folder.error }
    var isAwaitingFolder: Bool { folder.signature == nil && folder.error == nil }
    var isOpening: Bool { isAwaitingFolder && folder.showsProgress }
    private(set) var navigationGeneration = 0
    var selection = Set<URL>()
    private var enclosingFolderSelection: URL?
    var folderToReveal: URL? {
        guard let enclosingFolderSelection, selection.contains(enclosingFolderSelection) else { return nil }
        return enclosingFolderSelection
    }
    /// Kept between launches: the sort stays as the user last set it, in every pane and tab.
    var sortOrder: [KeyPathComparator<FileItem>] = PaneModel.savedSortOrder() {
        didSet {
            guard let first = sortOrder.first else { return }
            UserDefaults.standard.set(FileTableView.Coordinator.key(for: first), forKey: "sortKey")
            UserDefaults.standard.set(first.order == .forward, forKey: "sortAscending")
        }
    }

    private static func savedSortOrder() -> [KeyPathComparator<FileItem>] {
        let key = UserDefaults.standard.string(forKey: "sortKey") ?? "name"
        let order: SortOrder = (UserDefaults.standard.object(forKey: "sortAscending") as? Bool ?? true) ? .forward : .reverse
        switch key {
        case "modified": return [KeyPathComparator(\FileItem.modified, order: order)]
        case "created": return [KeyPathComparator(\FileItem.created, order: order)]
        case "lastOpened": return [KeyPathComparator(\FileItem.lastOpened, order: order)]
        case "added": return [KeyPathComparator(\FileItem.added, order: order)]
        case "size": return [KeyPathComparator(\FileItem.size, order: order)]
        case "kind": return [KeyPathComparator(\FileItem.kind, comparator: .localizedStandard, order: order)]
        case "folder": return [KeyPathComparator(\FileItem.folder, comparator: .localizedStandard, order: order)]
        case "tags": return [KeyPathComparator(\FileItem.tagsText, comparator: .localizedStandard, order: order)]
        default: return [KeyPathComparator(\FileItem.name, comparator: .localizedStandard, order: order)]
        }
    }
    var filter = "" { didSet { filterChanged() } }
    /// Search the filter text in all subfolders instead of only filtering the current folder.
    var searchSubfolders = UserDefaults.standard.bool(forKey: "searchSubfolders") {
        didSet {
            UserDefaults.standard.set(searchSubfolders, forKey: "searchSubfolders")
            restartSearch()
        }
    }
    var searchResults: [FileItem] = []
    var searching = false
    var foldersScanned = 0
    private var searchDirectory: URL?
    /// Name of the tag whose files are shown (a Spotlight search over the whole Mac), nil in a normal folder.
    var tagFilter: String?
    /// Set when the list shows a saved search (tagFilter then holds its name).
    var savedSearchID: UUID?
    var tagResults: [FileItem] = []
    var tagSearching = false
    @ObservationIgnored private var tagTask: Task<Void, Never>?
    var title: String { location.title(in: self) }
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    enum FileContent: Equatable { case folder, search, tags }

    var fileContent: FileContent {
        if tagFilter != nil { return .tags }
        return aiQuery != nil || (searchSubfolders && !filter.isEmpty) ? .search : .folder
    }

    var searchActive: Bool { fileContent == .search }
    /// A search the AI turned from a sentence into filters. Searches all subfolders of the current folder.
    var aiQuery: AIQuery? { didSet { restartSearch() } }
    var aiAsking = false
    var aiMessage: String?
    /// The sentence the AI last read, so Enter can tell whether the shown result is still current.
    var lastAsked = ""

    @ObservationIgnored private var aiTask: Task<Void, Never>?
    @ObservationIgnored private var aiDebounce: Task<Void, Never>?

    /// Typing a sentence (two or more words) asks the AI after a short pause. A single word only filters by name.
    private func filterChanged() {
        aiDebounce?.cancel()
        aiTask?.cancel()
        aiAsking = false
        aiMessage = nil
        if aiQuery != nil { aiQuery = nil }
        else if searchSubfolders { restartSearch() }

        let aiOn = UserDefaults.standard.integer(forKey: "aiProvider") != 0
        let words = filter.split(separator: " ").count
        if aiOn && words >= 2 {
            aiDebounce = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.askAI(self.filter)
            }
        }
    }

    func askAI(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, let directory = fileDirectory else { return }
        aiDebounce?.cancel()
        aiTask?.cancel()
        aiAsking = true
        aiMessage = nil
        lastAsked = prompt
        let generation = navigationGeneration
        aiTask = Task { [weak self] in
            let result = await AIStore.interpret(prompt)
            guard !Task.isCancelled, let self else { return }
            self.aiAsking = false
            guard self.navigationGeneration == generation else { return }
            switch result {
            case .success(let query):
                SearchHistory.record(prompt)
                self.searchDirectory = directory
                self.aiQuery = query
            case .failure(let failure):
                self.aiMessage = failure.message
            }
        }
    }

    func clearAI() {
        aiDebounce?.cancel()
        aiTask?.cancel()
        aiAsking = false
        aiMessage = nil
        aiQuery = nil
        filter = ""
    }
    /// 0 = list, 1 = icons, 2 = columns.
    var viewMode = 0 {
        didSet { if viewMode != oldValue { resetFileViewState() } }
    }
    private var browsingDirectory: URL { viewMode == 2 ? columns.directory(at: currentURL) : currentURL }

    var fileDirectory: URL? {
        guard isFolderLocation else { return nil }
        switch fileContent {
        case .folder: return browsingDirectory
        case .search: return searchDirectory ?? browsingDirectory
        case .tags: return currentURL
        }
    }

    func visibleFiles(ordered: Bool = true) -> [FileItem] {
        guard isFolderLocation else { return [] }
        return viewMode == 2 && fileContent == .folder
            ? columns.items(in: columns.activeColumn, of: self, ordered: ordered)
            : visibleRootFiles(ordered: ordered)
    }

    func selectedFiles(ordered: Bool = true) -> [FileItem] {
        guard !selection.isEmpty else { return [] }
        return selectedFiles(in: visibleFiles(ordered: ordered))
    }

    func selectedFiles(in visibleFiles: [FileItem]) -> [FileItem] {
        guard !selection.isEmpty else { return [] }
        return visibleFiles.filter { selection.contains($0.url) }
    }
    var contentFocusRequest = 0
    var showHidden = UserDefaults.standard.bool(forKey: "showHidden") {
        didSet {
            if showHidden != oldValue {
                columns.listings.removeAll()
            }
        }
    }

    var canGoBack: Bool { location.canGoBack }
    var canGoForward: Bool { location.canGoForward }
    var canGoUp: Bool { location.canGoUp(in: self) }

    private func visibleRootFiles(ordered shouldSort: Bool) -> [FileItem] {
        let visible: [FileItem]
        switch fileContent {
        case .folder: visible = filter.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        case .search: visible = searchResults
        case .tags: visible = filter.isEmpty ? tagResults : tagResults.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        }
        let top = shouldSort ? ordered(visible) : visible
        return treeActive && !expanded.isEmpty ? flatten(top, ordered: shouldSort) : top
    }

    private func ordered(_ list: [FileItem]) -> [FileItem] {
        let sorted = list.sorted(using: sortOrder)
        let foldersFirst = UserDefaults.standard.object(forKey: "foldersFirst") as? Bool ?? true
        guard foldersFirst else { return sorted }
        return sorted.filter { $0.isDirectory } + sorted.filter { !$0.isDirectory }
    }

    // MARK: Folders opened in place (list view)

    /// Folders that are open in the list. Kept while moving between folders, cleared only by closing them.
    var expanded = Set<URL>()
    private var children: [URL: [FileItem]] = [:]

    /// The tree is only used in the plain list of a folder, not in search results, tag views or filtered lists.
    var treeActive: Bool { viewMode == 0 && tagFilter == nil && !searchActive && filter.isEmpty }

    /// How deep a row is below the folder that is shown (0 = directly inside it).
    func level(of url: URL) -> Int {
        guard treeActive else { return 0 }
        return max(0, url.pathComponents.count - currentURL.pathComponents.count - 1)
    }

    private func flatten(_ list: [FileItem], ordered shouldSort: Bool) -> [FileItem] {
        var out: [FileItem] = []
        for item in list {
            out.append(item)
            if item.expandable, expanded.contains(item.url), let kids = children[item.url] {
                out += flatten(shouldSort ? ordered(kids) : kids, ordered: shouldSort)
            }
        }
        return out
    }

    /// Folders whose content is still being read (a network disk can take a while). The list shows a spinner for them.
    var loading = Set<URL>()
    @ObservationIgnored private var childRequests: [URL: UUID] = [:]

    /// Reads a folder in the background, so a slow disk never blocks the window.
    /// The file attributes are fetched together with the names, so building the items afterwards is quick.
    private func loadChildren(_ dir: URL, showLoader: Bool) {
        if showLoader { loading.insert(dir) }
        let request = UUID()
        childRequests[dir] = request
        let hidden = showHidden
        let generation = loadGeneration
        Task { [weak self] in
            let listing = await Task.detached(priority: .userInitiated) { Self.readFolder(dir, hidden: hidden) }.value
            guard let self, self.childRequests[dir] == request else { return }
            self.childRequests[dir] = nil
            self.loading.remove(dir)
            guard self.isFolderLocation, self.loadGeneration == generation, self.showHidden == hidden,
                  self.expanded.contains(dir), let listing, listing.error == nil else { return }
            self.children[dir] = listing.items
        }
    }

    func toggleExpanded(_ url: URL) {
        if expanded.contains(url) { collapse(url) } else { expand(url) }
    }

    func expand(_ url: URL) {
        guard treeActive else { return }
        expanded.insert(url)
        loadChildren(url, showLoader: true)
    }

    func collapse(_ url: URL) {
        let prefix = url.path + "/"
        expanded = expanded.filter { $0 != url && !$0.path.hasPrefix(prefix) }
        children = children.filter { $0.key != url && !$0.key.path.hasPrefix(prefix) }
        loading = loading.filter { $0 != url && !$0.path.hasPrefix(prefix) }
        selection = selection.filter { !$0.path.hasPrefix(prefix) }
    }

    /// Re-reads the content of the open folders that are inside the folder shown now.
    private func rebuildChildren() {
        let base = currentURL.path == "/" ? "/" : currentURL.path + "/"
        for url in expanded where url.path.hasPrefix(base) {
            // The old rows stay until the new ones are read, so the list does not flicker.
            loadChildren(url, showLoader: children[url] == nil)
        }
    }

    init(url: URL? = nil) {
        let folders = PaneLocation()
        folderLocation = folders
        location = folders
        folder = FolderContents(url: url ?? FileManager.default.homeDirectoryForCurrentUser)
        updatePathRoot()
        load()
    }

    func openLocation(_ location: PaneLocation) {
        selection.removeAll()
        resetFileViewState()
        loadGeneration += 1
        navigationGeneration += 1
        watchTask?.cancel()
        self.location = location
    }

    private func resetFileViewState() {
        columns.reset()
        iconSelectionCursor.reset()
    }

    var isFolderLocation: Bool { location === folderLocation }

    func isCurrentFileView(_ generation: Int, mode: Int) -> Bool {
        isFolderLocation && navigationGeneration == generation && viewMode == mode
    }

    func showFolder() {
        guard !isFolderLocation else { return }
        location = folderLocation
        navigationGeneration += 1
        if isAwaitingFolder { load() } else { startWatching() }
    }

    func isShowingFolder(_ url: URL) -> Bool {
        isFolderLocation && tagFilter == nil && currentURL.standardizedFileURL.path == url.standardizedFileURL.path
    }

    func navigate(to url: URL, selecting child: URL? = nil) {
        showFolder()
        let target = url.standardizedFileURL
        if tagFilter != nil {
            clearTag()
            if target == currentURL { load(selecting: child); return }
        }
        guard target != currentURL else {
            if searchActive { clearAI() }
            if let child { reveal(child) }
            return
        }
        folderLocation.recordNavigation(from: currentURL)
        replaceFolder(with: target)
        filter = ""
        aiQuery = nil
        aiMessage = nil
        load(selecting: child)
    }

    func goBack() { location.goBack(in: self) }
    func goForward() { location.goForward(in: self) }
    func goUp() { location.goUp(in: self) }
    func reloadCurrentLocation() { location.reload(in: self) }

    func restoreFolder(to url: URL) {
        clearTag()
        replaceFolder(with: url)
        load()
    }

    private func replaceFolder(with url: URL) {
        navigationGeneration += 1
        folder = FolderContents(url: url)
        updatePathRoot()
        selection.removeAll()
        children.removeAll()
        loading.removeAll()
        childRequests.removeAll()
        sizeTask?.cancel()
        stopSearch()
        searchDirectory = nil
        searchResults.removeAll()
        foldersScanned = 0
        resetFileViewState()
    }

    private func updatePathRoot() {
        let candidate = FolderPathRoot.candidate(for: currentURL)
        guard candidate != pathRootCandidate else { return }
        pathRootCandidate = candidate
        pathRootTask?.cancel()
        pathRoot = FolderPathRoot.placeholder(for: candidate)
        pathRootTask = Task { [weak self] in
            let root = await Task.detached(priority: .utility) { FolderPathRoot.read(candidate) }.value
            guard !Task.isCancelled, let self else { return }
            self.pathRoot = root
        }
    }

    private func reveal(_ url: URL) {
        selection = [url]
        enclosingFolderSelection = url
    }

    func dragURLs(startingAt url: URL) -> [URL] {
        if selection.contains(url) {
            let selected = selectedFiles(ordered: false).map(\.url)
            if selected.contains(url) { return selected.sorted { $0.path < $1.path } }
        }
        return [url]
    }

    func open(_ urls: Set<URL>) {
        for url in urls {
            let item = FileItem(url: url)
            if item.isDirectory {
                navigate(to: url)
                return
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func toggleHidden() {
        guard isFolderLocation else { return }
        showHidden.toggle()
        load()
    }

    func load() { load(selecting: nil) }

    private func load(selecting child: URL?) { reload(keepSelection: false, selecting: child) }

    @ObservationIgnored private var loadGeneration = 0

    private func reload(keepSelection: Bool, selecting child: URL? = nil) {
        guard isFolderLocation else { return }
        watchTask?.cancel()
        let navigating = isAwaitingFolder
        if !keepSelection && !isRenaming { selection.removeAll() }
        if !keepSelection { enclosingFolderSelection = nil }
        loadGeneration += 1
        let generation = loadGeneration
        let dir = currentURL
        let hidden = showHidden
        let childPath = child?.standardizedFileURL.path
        if navigating {
            // Delay the spinner for quick reads. The new folder is empty until its own rows arrive.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, self.matchesFolderRequest(dir, hidden: hidden, generation: generation),
                      self.isAwaitingFolder else { return }
                self.folder.showsProgress = true
            }
        }
        Task { [weak self] in
            while let self, self.matchesFolderRequest(dir, hidden: hidden, generation: generation) {
                if self.isRenaming && !navigating {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                let listing = await Task.detached(priority: .userInitiated) { Self.readFolder(dir, hidden: hidden) }.value
                guard self.matchesFolderRequest(dir, hidden: hidden, generation: generation), let listing else { return }
                // Retry a refresh if an edit began after its listing was requested.
                if self.isRenaming && !navigating { continue }
                if let error = listing.error {
                    self.folder = FolderContents(url: dir, error: error)
                    self.children = [:]
                    self.sizeTask?.cancel()
                } else {
                    self.applyListing(listing, keepSizes: keepSelection)
                    if let childPath, let child = listing.items.first(where: { $0.url.path == childPath }) {
                        self.reveal(child.url)
                    }
                }
                self.startWatching()
                if !keepSelection && self.searchActive { self.restartSearch() }
                return
            }
        }
    }

    private func matchesFolderRequest(_ dir: URL, hidden: Bool, generation: Int) -> Bool {
        isFolderLocation && currentURL == dir && showHidden == hidden && loadGeneration == generation
    }

    nonisolated static func readFolder(_ dir: URL, hidden: Bool, unlessUnchanged previousSignature: Int? = nil) -> FolderListing? {
        do {
            let urls = try directoryURLs(in: dir, hidden: hidden, keys: FileItem.keys)
            let currentSignature = signature(of: urls)
            guard currentSignature != previousSignature else { return nil }
            return FolderListing(items: urls.map { FileItem(url: $0) }, signature: currentSignature)
        } catch {
            return FolderListing(items: [], signature: 0, error: error.localizedDescription)
        }
    }

    nonisolated private static func directoryURLs(in dir: URL, hidden: Bool, keys: [URLResourceKey]) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                    options: hidden ? [] : [.skipsHiddenFiles])
    }

    /// Shows an item the app has just created in this folder and selects it, without reading the folder again.
    func addCreated(_ url: URL) {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        guard parent == fileDirectory?.standardizedFileURL.path else { return }
        if parent == currentURL.standardizedFileURL.path, !items.contains(where: { $0.url == url }) {
            folder.items.append(FileItem(url: url))
        }
        selection = [url]
    }

    /// Re-reads the folder (and the tag view) after a change made in the app, keeping the selection.
    func reloadKeepingSelection() {
        guard isFolderLocation else { return }
        reload(keepSelection: true)
        if tagFilter != nil { startTagQuery() }
    }

    // MARK: Tags

    /// Shows new tags on files without re-reading the folder.
    func applyTagChanges(_ map: [URL: [String]]) {
        for i in folder.items.indices { if let t = map[folder.items[i].url] { folder.items[i].tags = t } }
        for key in Array(children.keys) {
            guard var list = children[key] else { continue }
            for i in list.indices { if let t = map[list[i].url] { list[i].tags = t } }
            children[key] = list
        }
        for i in searchResults.indices { if let t = map[searchResults[i].url] { searchResults[i].tags = t } }
        if tagFilter != nil {
            for i in tagResults.indices { if let t = map[tagResults[i].url] { tagResults[i].tags = t } }
        }
        if let f = tagFilter, savedSearchID == nil {
            let store = TagStore.shared
            tagResults.removeAll { item in map[item.url] != nil && !item.tags.contains { store.matches($0, f) } }
        }
        resyncSignature()
    }

    /// Takes the tag change as the new state, so the 2-second folder watcher does not reload the folder for it.
    private func resyncSignature() {
        guard isFolderLocation, folder.signature != nil else { return }
        let dir = currentURL
        let hidden = showHidden
        let generation = loadGeneration
        Task { [weak self] in
            let sig = await Task.detached(priority: .utility) { () -> Int? in
                guard let urls = try? Self.directoryURLs(in: dir, hidden: hidden, keys: Self.signatureKeys) else { return nil }
                return Self.signature(of: urls)
            }.value
            guard let self, self.matchesFolderRequest(dir, hidden: hidden, generation: generation), let sig else { return }
            self.folder.signature = sig
        }
    }

    func showSaved(_ search: SavedSearch) {
        showFolder()
        navigationGeneration += 1
        resetFileViewState()
        savedSearchID = search.id
        tagFilter = search.name
        tagResults = []
        selection.removeAll()
        filter = ""
        startTagQuery()
    }

    func showTag(_ name: String) {
        showFolder()
        navigationGeneration += 1
        resetFileViewState()
        savedSearchID = nil
        let onNetwork = (try? currentURL.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
        tagScanRoot = onNetwork ? currentURL : nil
        tagFilter = name
        tagResults = []
        selection.removeAll()
        filter = ""
        startTagQuery()
    }

    func clearTag() {
        if tagFilter != nil {
            navigationGeneration += 1
            resetFileViewState()
        }
        tagTask?.cancel()
        tagFilter = nil
        savedSearchID = nil
        tagResults = []
        tagSearching = false
    }

    /// Folder to scan by hand when the tag view was opened on a network disk (Spotlight does not index those).
    @ObservationIgnored private var tagScanRoot: URL?

    private func startTagQuery() {
        tagTask?.cancel()
        guard let name = tagFilter else { return }
        tagSearching = true
        let saved = savedSearchID.flatMap { SavedSearchStore.shared.item($0) }
        let query = saved.map { $0.makeQuery() }
        let folder = saved?.folder ?? ""
        let scanRoot = saved == nil ? tagScanRoot : nil
        tagTask = Task { [weak self] in
            var urls: [URL]
            if let query { urls = await SpotlightSearch.run(query, onlyIn: folder) } else { urls = await TagQuery.run(name) }
            guard let self, !Task.isCancelled, self.tagFilter == name else { return }
            self.showTagResults(urls, finished: scanRoot == nil)
            guard let scanRoot else { return }
            let extra = await TagQuery.scan(name, root: scanRoot)
            guard !Task.isCancelled, self.tagFilter == name else { return }
            let known = Set(urls)
            urls += extra.filter { !known.contains($0) }
            self.showTagResults(urls, finished: true)
        }
    }

    private func showTagResults(_ urls: [URL], finished: Bool) {
        let home = NSHomeDirectory()
        tagResults = urls.map { url in
            var item = FileItem(url: url)
            var parent = url.deletingLastPathComponent().path
            if parent.hasPrefix(home) { parent = "~" + String(parent.dropFirst(home.count)) }
            item.folder = parent
            return item
        }
        if finished { tagSearching = false }
    }

    // MARK: Search in subfolders

    func stopSearch() {
        searchTask?.cancel()
        searching = false
    }

    func restartSearch() {
        searchTask?.cancel()
        searchResults = []
        foldersScanned = 0
        guard isFolderLocation, searchActive else {
            if searchDirectory != nil {
                navigationGeneration += 1
                columns.selectionCursor.reset()
            }
            searchDirectory = nil
            searching = false
            return
        }
        navigationGeneration += 1
        columns.selectionCursor.reset()
        searching = true
        let root = (searchDirectory ?? browsingDirectory).standardizedFileURL
        searchDirectory = root
        let query = filter
        let ai = aiQuery
        let hidden = showHidden
        let stream = AsyncStream<SearchBatch> { cont in
            let worker = Task.detached(priority: .userInitiated) {
                Self.scan(root: root, query: query, ai: ai, hidden: hidden, into: cont)
                cont.finish()
            }
            cont.onTermination = { _ in worker.cancel() }
        }
        searchTask = Task { [weak self] in
            for await batch in stream {
                guard let self, !Task.isCancelled else { return }
                let rootPath = root.path
                self.searchResults.append(contentsOf: batch.urls.map { url in
                    var item = FileItem(url: url)
                    let parent = url.deletingLastPathComponent().path
                    item.folder = parent == rootPath ? "" : String(parent.dropFirst(rootPath.count + 1))
                    return item
                })
                self.foldersScanned = batch.folders
            }
            guard !Task.isCancelled else { return }
            self?.searching = false
        }
    }

    nonisolated private static func scan(root: URL, query: String, ai: AIQuery?, hidden: Bool, into cont: AsyncStream<SearchBatch>.Continuation) {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !hidden { options.insert(.skipsHiddenFiles) }
        guard let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: AIQuery.resourceKeys, options: options) else { return }
        var batch: [URL] = []
        var folders = 0
        var found = 0
        var last = Date()
        while let url = en.nextObject() as? URL {
            if Task.isCancelled { return }
            let values = try? url.resourceValues(forKeys: Set(AIQuery.resourceKeys))
            if values?.isDirectory == true { folders += 1 }
            let hit: Bool
            if let ai { hit = values.map { ai.matches(url, $0) } ?? false } else { hit = url.lastPathComponent.localizedCaseInsensitiveContains(query) }
            if hit {
                batch.append(url)
                found += 1
                if found >= 5000 { break }
            }
            if Date().timeIntervalSince(last) > 0.15 {
                cont.yield(SearchBatch(urls: batch, folders: folders))
                batch = []
                last = Date()
            }
        }
        cont.yield(SearchBatch(urls: batch, folders: folders))
    }

    // MARK: Watching the folder for changes made outside the app

    @ObservationIgnored private var watchTask: Task<Void, Never>?

    /// Checks the current folder every 2 seconds (only while the app is active) and reloads it when a name,
    /// size, modified date or created date has changed.
    private func startWatching() {
        watchTask?.cancel()
        let dir = currentURL
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, self.currentURL == dir else { return }
                guard self.isFolderLocation, !self.isRenaming, NSApplication.shared.isActive else { continue }
                let hidden = self.showHidden
                let generation = self.loadGeneration
                let previousSignature = self.folder.signature
                // Read the folder off the main thread: on a network disk every file costs a round trip,
                // and a file that is being copied changes the folder every 2 seconds.
                let listing = await Task.detached(priority: .utility) {
                    Self.readFolder(dir, hidden: hidden, unlessUnchanged: previousSignature)
                }.value
                guard !Task.isCancelled, self.currentURL == dir else { return }
                if let listing, listing.error == nil, !self.isRenaming,
                   self.matchesFolderRequest(dir, hidden: hidden, generation: generation) {
                    self.applyListing(listing)
                }
            }
        }
    }

    /// Shows a folder that was read in the background, keeping the selection and the calculated folder sizes.
    private func applyListing(_ listing: FolderListing, keepSizes: Bool = true) {
        let previousSelection = selection
        var knownSizes: [URL: Int64] = [:]
        if keepSizes {
            for item in items where item.sizeCalculated { knownSizes[item.url] = item.size }
        }
        var rows = listing.items
        for i in rows.indices {
            if let size = knownSizes[rows[i].url] {
                rows[i].size = size
                rows[i].sizeCalculated = true
            }
        }
        folder = FolderContents(url: currentURL, items: rows, signature: listing.signature)
        rebuildChildren()
        TagStore.shared.remember(rows.flatMap(\.tags))
        restoreSelection(previousSelection)
        if viewMode == 2, tagFilter == nil, !searchActive {
            columns.reconcileBranch(in: currentURL, items: rows, pane: self)
        }
        startFolderSizes()
    }

    private func restoreSelection(_ previousSelection: Set<URL>) {
        guard tagFilter == nil, !searchActive else { return }
        let present = Set(items.map(\.url)).union(children.values.flatMap { $0.map(\.url) })
        let root = currentURL.standardizedFileURL.path
        let prefix = root == "/" ? root : root + "/"
        selection = previousSelection.filter { url in
            if present.contains(url) { return true }
            // Deeper columns refresh their own contents, independently of this root listing.
            let parent = url.deletingLastPathComponent().standardizedFileURL.path
            return viewMode == 2 && parent != root && parent.hasPrefix(prefix)
        }
    }

    nonisolated private static let signatureKeys: [URLResourceKey] = [
        .contentModificationDateKey, .fileSizeKey, .creationDateKey, .tagNamesKey,
        .isDirectoryKey, .isPackageKey, .isAliasFileKey, .isSymbolicLinkKey
    ]

    nonisolated private static func signature(of urls: [URL]) -> Int {
        var hasher = Hasher()
        let keys = Set(signatureKeys)
        for url in urls.sorted(by: { $0.path < $1.path }) {
            let v = try? url.resourceValues(forKeys: keys)
            hasher.combine(url.path)
            hasher.combine(v?.contentModificationDate)
            hasher.combine(v?.fileSize)
            hasher.combine(v?.creationDate)
            hasher.combine(v?.tagNames)
            hasher.combine(v?.isDirectory)
            hasher.combine(v?.isPackage)
            hasher.combine(v?.isAliasFile)
            hasher.combine(v?.isSymbolicLink)
        }
        return hasher.finalize()
    }

    @ObservationIgnored private var sizeTask: Task<Void, Never>?
    /// True while a name is edited in the list of this pane.
    @ObservationIgnored var isRenaming = false

    /// Calculates the total size of every folder in the background when "Calculate all folder sizes" is on.
    private func startFolderSizes() {
        sizeTask?.cancel()
        guard UserDefaults.standard.bool(forKey: "calculateFolderSizes") else { return }
        // Folders whose size is already known keep it: a refresh must not start the whole column again.
        let folders = items.filter { $0.isDirectory && !$0.sizeCalculated }.map(\.url)
        guard !folders.isEmpty else { return }
        let dir = currentURL
        sizeTask = Task { @MainActor [weak self] in
            var found: [URL: Int64] = [:]
            var lastApplied = ContinuousClock.now
            // Sizes are shown in batches, not one row after another: every change redraws the list.
            @MainActor func apply() {
                guard let self, self.currentURL == dir, !found.isEmpty else { return }
                for (url, size) in found {
                    if let i = self.items.firstIndex(where: { $0.url == url }) {
                        self.folder.items[i].size = size
                        self.folder.items[i].sizeCalculated = true
                    }
                }
                found.removeAll()
                lastApplied = ContinuousClock.now
            }
            for url in folders {
                if Task.isCancelled { return }
                let size = await Task.detached(priority: .utility) { FileTools.size(of: url) }.value
                if Task.isCancelled { return }
                found[url] = size
                if ContinuousClock.now - lastApplied > .seconds(1) { apply() }
            }
            apply()
        }
    }
}

private struct FolderContents {
    let url: URL
    var items: [FileItem] = []
    var signature: Int?
    var error: String?
    var showsProgress = false
}

nonisolated struct FolderListing: Sendable {
    var items: [FileItem]
    var signature: Int
    var error: String? = nil
}

nonisolated struct SearchBatch: Sendable {
    var urls: [URL]
    var folders: Int
}
