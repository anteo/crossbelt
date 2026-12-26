import SwiftUI
import Observation

@Observable
final class PaneModel: Identifiable {
    let id = UUID()
    let fileSystems: FileSystems
    let metadataSources: MetadataSourceStore
    let externalTools: ExternalToolStore
    private let sortDefaults: UserDefaults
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
    var sidebarFolderSnapshot: SidebarFolderTree.Snapshot? {
        guard folder.signature != nil, !readingRoot else { return nil }
        return SidebarFolderTree.Snapshot(directory: currentURL, showHidden: showHidden, items: folder.items)
    }
    var errorMessage: String? { folder.error }
    var isAwaitingFolder: Bool { folder.signature == nil && folder.error == nil }
    var isOpening: Bool { isAwaitingFolder && folder.showsProgress }
    private(set) var navigationGeneration = 0 {
        didSet {
            quickFileFind = nil
            selectFirstResultWhenAvailable = false
            clearMetadataReading()
        }
    }
    private(set) var fileMetadataRevision = 0
    private var selectedURLs = Set<URL>()
    @ObservationIgnored private var selectionRevision = 0
    private struct TransferSelection {
        let directory: FileReference
        let isCurrent: () -> Bool
        var paths: Set<String>
        var didSelect: ((Set<String>) -> Void)? = nil
    }
    @ObservationIgnored private var transferSelection: TransferSelection?
    var selection: Set<URL> {
        get { selectedURLs }
        set {
            quickFileFind = nil
            selectFirstResultWhenAvailable = false
            selectionRevision &+= 1
            transferSelection = nil
            selectedURLs = newValue
        }
    }
    private struct RenameSelection {
        let request: PaneRenameRequest
        let destination: FileReference
        var succeeded = false
    }
    @ObservationIgnored private var renameSelection: RenameSelection?
    private var enclosingFolderSelection: URL?
    var folderToReveal: URL? {
        guard let enclosingFolderSelection, selection.contains(enclosingFolderSelection) else { return nil }
        return enclosingFolderSelection
    }
    private struct FolderView: Codable {
        let path: String
        let mode: Int
        let sort: SearchSort
    }

    private static let folderViewsKey = "folderViewPreferences"
    private static let folderViewsLimit = 500
    @ObservationIgnored private var applyingFolderView = false

    /// The last sort also supplies the default for a pane that has no saved folder view.
    private var folderSort: SearchSort {
        didSet {
            guard !applyingFolderView else { return }
            sortDefaults.set(folderSort.column, forKey: "sortKey")
            sortDefaults.set(folderSort.ascending, forKey: "sortAscending")
            rememberFolderView()
        }
    }

    private var folderViews: [FolderView] {
        guard let data = sortDefaults.data(forKey: Self.folderViewsKey) else { return [] }
        return (try? JSONDecoder().decode([FolderView].self, from: data)) ?? []
    }

    private func rememberFolderView() {
        guard !applyingFolderView, currentURL.isFileURL, isFolderLocation,
              fileContent == .folder || isFlatView else { return }
        let path = FileReference(currentURL).path
        var saved = folderViews.filter { $0.path != path }
        saved.append(FolderView(path: path, mode: viewMode, sort: folderSort))
        if let data = try? JSONEncoder().encode(Array(saved.suffix(Self.folderViewsLimit))) {
            sortDefaults.set(data, forKey: Self.folderViewsKey)
        }
    }

    private func applyFolderView() {
        guard currentURL.isFileURL,
              let saved = folderViews.last(where: { $0.path == FileReference(currentURL).path }),
              (0...Self.galleryViewMode).contains(saved.mode) else { return }
        applyingFolderView = true
        defer { applyingFolderView = false }
        viewMode = saved.mode
        folderSort = saved.sort
    }

    func restoreColumnView(folders: [URL], activeColumn: Int) {
        applyingFolderView = true
        defer { applyingFolderView = false }
        viewMode = 2
        columns.restore(folders: folders, activeColumn: activeColumn)
    }

    private var resultSort: SearchSort? {
        if savedSearchID != nil { return savedSearchSort }
        return tagFilter == nil && !currentSearch.isEmpty ? searchCriteria.sort : nil
    }

    private var preferredSort: SearchSort { resultSort ?? folderSort }

    var currentSort: SearchSort {
        let sort = preferredSort
        if sort.column.hasPrefix("metadata."), metadataColumn(sort.column) == nil { return SearchSort(column: "name", ascending: true) }
        return sort
    }

    func sort(by column: String, ascending: Bool?) {
        if column.hasPrefix("metadata."), metadataColumn(column) == nil { return }
        let current = currentSort
        let resuming = column == current.column && stoppedMetadataSort != nil && stoppedMetadataSort == metadataSortScope
        if stoppedMetadataSort != nil {
            stoppedMetadataSort = nil
            metadataSortAttempt += 1
        }
        let direction = resuming ? current.ascending : (ascending ?? (column != current.column || !current.ascending))
        let sort = SearchSort(column: column, ascending: direction)
        if resultSort == nil { folderSort = sort }
        else if savedSearchID != nil { savedSearchSort = sort }
        else { searchCriteria.sort = sort }
    }

    struct MetadataSortScope: Equatable {
        let generation: Int
        let revision: Int
        let source: MetadataSourceDefinition
        let field: MetadataSourceDefinition.Field
        let helpers: String
    }

    struct MetadataSortRequest: Equatable {
        let scope: MetadataSortScope
        let files: [FileItem]
        let attempt: Int
    }

    private struct MetadataSortResults {
        let scope: MetadataSortScope
        var values: [FileItem: FileMetadataSortKey] = [:]
        private(set) var version = UUID()

        mutating func merge(_ updates: [FileItem: FileMetadataSortKey]) {
            values.merge(updates) { _, latest in latest }
            version = UUID()
        }
    }

    private var metadataSortResults: MetadataSortResults?
    private var stoppedMetadataSort: MetadataSortScope?
    private var metadataSortAttempt = 0
    private(set) var readingMetadataSort = false
    @ObservationIgnored private var metadataSortTask: Task<Void, Never>?
    @ObservationIgnored private var metadataSortRun: UUID?
    private(set) var showsMetadataReading = false
    @ObservationIgnored private var metadataReaders = Set<UUID>()
    @ObservationIgnored private var metadataReadingDelay: Task<Void, Never>?

    func readFileMetadata(for files: [FileItem], using source: MetadataSourceDefinition, helpers: String,
                          priority: FileMetadataPriority, debounceMisses: Bool = false, cancelUnsharedReads: Bool = false,
                          receive: @MainActor (FileMetadataExtractor.Update) -> Void) async {
        let activity = AsyncStream<Void>.makeStream()
        let generation = navigationGeneration
        async let progress: Void = trackMetadataReading(activity.stream, generation: generation)
        let updates = await fileSystems.fileMetadataUpdates(for: files, using: source, helpers: helpers, priority: priority,
                                                            debounceMisses: debounceMisses, cancelUnsharedReads: cancelUnsharedReads,
                                                            activity: activity.continuation)
        for await update in updates {
            guard !Task.isCancelled else { break }
            receive(update)
        }
        activity.continuation.finish()
        await progress
    }

    private func trackMetadataReading(_ activity: AsyncStream<Void>, generation: Int) async {
        var events = activity.makeAsyncIterator()
        guard await events.next() != nil, !Task.isCancelled, navigationGeneration == generation else { return }
        let id = UUID()
        metadataReaders.insert(id)
        if metadataReaders.count == 1 {
            metadataReadingDelay = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                self?.showsMetadataReading = true
            }
        }
        while await events.next() != nil {}
        if metadataReaders.remove(id) != nil, metadataReaders.isEmpty { clearMetadataReading() }
    }

    private func clearMetadataReading() {
        metadataReaders.removeAll()
        metadataReadingDelay?.cancel()
        metadataReadingDelay = nil
        showsMetadataReading = false
    }

    var supportsMetadataSort: Bool {
        fileDirectory?.isFileURL == true && (usesFileTable || resultSort?.column.hasPrefix("metadata.") == true)
    }

    private func metadataColumn(_ column: String) -> (MetadataSourceDefinition, MetadataSourceDefinition.Field)? {
        guard supportsMetadataSort else { return nil }
        for source in metadataSources.sources {
            if let field = source.fields.first(where: { source.columnID(for: $0) == column }) { return (source, field) }
        }
        return nil
    }

    private var metadataSortScope: MetadataSortScope? {
        let column = preferredSort.column
        guard column.hasPrefix("metadata."), let (source, field) = metadataColumn(column) else { return nil }
        return MetadataSortScope(generation: navigationGeneration, revision: fileMetadataRevision,
                                 source: source, field: field, helpers: externalTools.scriptHelpers)
    }

    var metadataSortRequest: MetadataSortRequest? {
        guard let scope = metadataSortScope, stoppedMetadataSort != scope else { return nil }
        let files = visibleFiles(ordered: false).filter { $0.url.isFileURL && !$0.isDirectory && !$0.isLink }
        guard !files.isEmpty else { return nil }
        return MetadataSortRequest(scope: scope, files: files, attempt: metadataSortAttempt)
    }

    func stopMetadataSort() {
        stoppedMetadataSort = metadataSortScope
        metadataSortTask?.cancel()
        readingMetadataSort = false
    }

    func readMetadataSort(_ request: MetadataSortRequest) async {
        let scope = request.scope
        guard !Task.isCancelled, metadataSortScope == scope, stoppedMetadataSort != scope else { return }
        metadataSortTask?.cancel()
        let run = UUID()
        metadataSortRun = run
        readingMetadataSort = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.collectMetadataSort(request)
        }
        metadataSortTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if metadataSortRun == run {
            metadataSortTask = nil
            readingMetadataSort = false
        }
    }

    private func collectMetadataSort(_ request: MetadataSortRequest) async {
        let scope = request.scope
        if let result = metadataSortResults, result.scope == scope {
            let files = Set(request.files)
            metadataSortResults = MetadataSortResults(scope: scope, values: result.values.filter { files.contains($0.key) })
        } else {
            metadataSortResults = MetadataSortResults(scope: scope)
        }
        let items = Dictionary(request.files.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        var pending: [FileItem: FileMetadataSortKey] = [:]
        var flushTask: Task<Void, Never>?
        defer { flushTask?.cancel() }

        func flush() {
            guard !Task.isCancelled, !pending.isEmpty, metadataSortScope == scope, stoppedMetadataSort != scope else { return }
            metadataSortResults?.merge(pending)
            pending.removeAll(keepingCapacity: true)
        }

        await readFileMetadata(for: request.files, using: scope.source, helpers: scope.helpers,
                               priority: .background, cancelUnsharedReads: true) { update in
            guard let item = items[update.url], let value = update.fields[scope.field.key],
                  let key = FileMetadataSortKey(value, type: scope.field.type) else { return }
            pending[item] = key
            if flushTask == nil {
                flushTask = Task {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                    flush()
                    flushTask = nil
                }
            }
        }
        flush()
    }
    var filter = "" {
        didSet {
            guard filter != oldValue else { return }
            cancelSearchEdit()
            filterChanged()
        }
    }
    private var pendingSearchText: String?
    @ObservationIgnored private var searchEditTask: Task<Void, Never>?
    var searchText: String { pendingSearchText ?? filter }

    func editSearchText(_ text: String) {
        guard text != searchText else { return }
        searchEditTask?.cancel()
        searchEditTask = nil
        if text.isEmpty || text == filter {
            pendingSearchText = nil
            filter = text
            return
        }

        pendingSearchText = text
        searchEditTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.submitSearchText()
        }
    }

    func submitSearchText() {
        if let pendingSearchText { filter = pendingSearchText }
    }

    func confirmSearchText() {
        submitSearchText()
        guard supportsLocalSearchOptions, tagFilter == nil,
              !usesInterpretedSearch, !aiAsking, aiMessage == nil else { return }
        SearchHistory.record(currentSearch, kind: .files)
    }

    @ObservationIgnored private var selectFirstResultWhenAvailable = false

    func selectFirstSearchResult() {
        if let first = visibleFiles().first {
            revealKeyboardSelection(first.url)
        } else {
            selectFirstResultWhenAvailable = searching || tagSearching
        }
    }

    private func cancelSearchEdit() {
        searchEditTask?.cancel()
        searchEditTask = nil
        if pendingSearchText != nil { pendingSearchText = nil }
    }

    /// Search the filter text in all subfolders instead of only filtering the current folder.
    var searchSubfolders = UserDefaults.standard.bool(forKey: "searchSubfolders") {
        didSet {
            UserDefaults.standard.set(searchSubfolders, forKey: "searchSubfolders")
            if !updatingSearch { restartSearch() }
        }
    }
    private var searchCriteria = SavedSearch()
    private var searchWholeMac = false
    private var usesInterpretedSearch = false
    @ObservationIgnored private var updatingSearch = false

    var currentSearch: SavedSearch {
        var query = searchCriteria
        if !usesInterpretedSearch { query.nameContains = filter }
        if isFlatView {
            query.folder = browsingDirectory.path
            query.usesCurrentFolder = nil
            query.recursive = true
        } else {
            query.folder = searchWholeMac ? "" : (searchDirectory ?? browsingDirectory).path
            query.recursive = searchSubfolders
        }
        return query
    }

    var displayedSearch: SavedSearch? {
        if let savedSearchID, var query = SavedSearchStore.shared.item(savedSearchID) {
            query.sort = savedSearchSort
            return query
        }
        guard tagFilter == nil else { return nil }
        let query = currentSearch
        return query.isEmpty ? nil : query
    }
    var searchResults: [FileItem] = [] {
        didSet {
            if selectFirstResultWhenAvailable, !searchResults.isEmpty, fileContent == .search {
                selectFirstSearchResult()
            }
        }
    }
    var searching = false
    private(set) var searchError: String?
    var foldersScanned = 0
    private var searchDirectory: URL?
    /// Name of the tag whose files are shown (a Spotlight search over the whole Mac), nil in a normal folder.
    var tagFilter: String?
    /// Set when the list shows a saved search (tagFilter then holds its name).
    var savedSearchID: UUID?
    private var savedSearchRoot: URL?
    private var savedSearchSort: SearchSort?
    var tagResults: [FileItem] = [] {
        didSet {
            if selectFirstResultWhenAvailable, !tagResults.isEmpty, fileContent == .tags {
                selectFirstSearchResult()
            }
        }
    }
    var tagSearching = false
    @ObservationIgnored private var tagTask: Task<Void, Never>?
    var title: String { location.title(in: self) }
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    enum FileContent: Equatable { case folder, search, tags }

    var searchFeatures: FileSearchFeatures {
        isFolderLocation ? fileSystems.searchFeatures(at: browsingDirectory) : []
    }

    var supportsLocalSearchOptions: Bool { searchFeatures.contains(.wholeMac) }

    var supportsRemoteSearch: Bool {
        !searchFeatures.isEmpty && !supportsLocalSearchOptions
    }

    var fileContent: FileContent {
        if tagFilter != nil { return .tags }
        if isFlatView { return .search }
        guard !searchFeatures.isEmpty else { return .folder }
        let query = currentSearch
        let differentFolder = searchDirectory.map { !FileReference($0).sameLocation(as: browsingDirectory) } ?? false
        return !query.isEmpty && (searchWholeMac || searchSubfolders || differentFolder || query.hasFiltersBeyondName)
            ? .search : .folder
    }

    var searchActive: Bool { fileContent == .search }
    var aiAsking = false
    var aiMessage: String?

    @ObservationIgnored private var aiTask: Task<Void, Never>?

    private func filterChanged() {
        guard !updatingSearch else { return }
        quickFileFind = nil
        selectFirstResultWhenAvailable = false
        let wasInterpreted = usesInterpretedSearch
        if wasInterpreted { searchCriteria = SavedSearch() }
        usesInterpretedSearch = false
        aiTask?.cancel()
        aiAsking = false
        aiMessage = nil
        if searchActive || wasInterpreted || searchDirectory != nil { restartSearch() }
    }

    func askAI(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, supportsLocalSearchOptions, let directory = fileDirectory else { return }
        if filter != prompt { filter = prompt }
        aiTask?.cancel()
        aiAsking = true
        aiMessage = nil
        let generation = navigationGeneration
        aiTask = Task { [weak self] in
            let result = await AIStore.interpret(prompt)
            guard !Task.isCancelled, let self else { return }
            self.aiAsking = false
            guard self.navigationGeneration == generation else { return }
            switch result {
            case .success(let conditions):
                self.applyInterpretedSearch(conditions, in: directory)
                SearchHistory.record(self.currentSearch, kind: .ai, prompt: prompt)
            case .failure(let failure):
                self.aiMessage = failure.message
            }
        }
    }

    func applyInterpretedSearch(_ conditions: SavedSearch, in directory: URL) {
        if tagFilter != nil { clearTag() }
        searchDirectory = directory
        usesInterpretedSearch = true
        searchCriteria = conditions
        restartSearch()
    }

    func applySearch(_ search: SavedSearch, aiPrompt: String? = nil) {
        let features = searchFeatures
        guard !features.isEmpty else { return }
        let query: SavedSearch
        if features.contains(.wholeMac) {
            guard let resolved = search.resolved(in: searchScopeDirectory) else { return }
            query = resolved.using(features)
        } else {
            query = search.using(features)
        }
        let directory = browsingDirectory
        let root = isFlatView ? directory : searchDirectory ?? directory
        if tagFilter != nil { clearTag() }
        clearSearchInput()
        updatingSearch = true
        if isFlatView, !query.includesSubfolders || (supportsLocalSearchOptions && query.folder != FileReference(directory).path) {
            viewMode = 0
        }
        filter = aiPrompt ?? query.nameContains
        searchCriteria = query
        usesInterpretedSearch = aiPrompt != nil
        searchWholeMac = features.contains(.wholeMac) && query.folder.isEmpty
        if !isFlatView { searchSubfolders = query.includesSubfolders }
        searchDirectory = features.contains(.wholeMac) && !query.folder.isEmpty
            ? URL(fileURLWithPath: query.folder, isDirectory: true) : root
        updatingSearch = false
        restartSearch()
    }

    var canClearSearch: Bool {
        isFolderLocation && (savedSearchID != nil || !searchText.isEmpty || !currentSearch.isEmpty || aiAsking || aiMessage != nil)
    }

    func clearSearch() {
        if savedSearchID != nil && filter.isEmpty {
            clearTag()
            load()
        }
        clearSearchInput(resetSubfolders: true)
        if isFlatView { searchDirectory = nil }
        restartSearch()
    }

    private func clearSearchInput(resetSubfolders: Bool = false) {
        cancelSearchEdit()
        aiTask?.cancel()
        aiAsking = false
        aiMessage = nil
        searchCriteria = SavedSearch()
        searchWholeMac = false
        usesInterpretedSearch = false
        updatingSearch = true
        filter = ""
        if resetSubfolders, searchSubfolders { searchSubfolders = false }
        updatingSearch = false
    }
    static let flatViewMode = 3
    static let galleryViewMode = 4

    /// 0 = list, 1 = icons, 2 = columns, 3 = flat, 4 = gallery.
    var viewMode = 0 {
        didSet {
            guard viewMode != oldValue else { return }
            resetFileViewState()
            rememberFolderView()
            guard !applyingFolderView, !updatingSearch, isFolderLocation, tagFilter == nil,
                  viewMode == Self.flatViewMode || oldValue == Self.flatViewMode else { return }
            if !searchActive {
                navigationGeneration += 1
                retainSelection(in: browsingDirectory, items: visibleFiles(ordered: false), onlyThisDirectory: true)
            }
            restartSearch()
        }
    }
    var canShowFlatView: Bool { tagFilter == nil && searchFeatures.contains(.subfolders) }
    var isFlatView: Bool { viewMode == Self.flatViewMode && canShowFlatView }
    var usesFileTable: Bool { viewMode == 0 || viewMode == Self.flatViewMode }
    private var usesIconSelection: Bool { viewMode == 1 || viewMode == Self.galleryViewMode }

    func setIconSelection(_ urls: Set<URL>) {
        selection = urls
        if let position = iconSelectionCursor.position, !urls.contains(position) { iconSelectionCursor.reset() }
    }

    func selectIcon(_ item: FileItem, modifiers: NSEvent.ModifierFlags, in entries: [FileItem]) {
        if modifiers.contains(.shift) {
            if let range = iconSelectionCursor.extend(to: item.url, in: selection, ordered: entries) {
                selection = range
            }
        } else if modifiers.contains(.command) {
            let visible = Set(selectedFiles(in: entries).map(\.url))
            selection = iconSelectionCursor.toggle(item.url, in: visible, ordered: entries)
        } else {
            selection = [item.url]
            iconSelectionCursor.reset(to: item.url)
        }
    }

    var quickFileFind: QuickFileFind?
    var browsingDirectory: URL { viewMode == 2 ? columns.directory(at: currentURL) : currentURL }

    var fileDirectory: URL? {
        guard isFolderLocation else { return nil }
        switch fileContent {
        case .folder: return browsingDirectory
        case .search: return isFlatView ? browsingDirectory : searchDirectory ?? browsingDirectory
        case .tags: return currentURL
        }
    }

    var searchScopeDirectory: URL? {
        guard let directory = savedSearchRoot ?? fileDirectory,
              fileSystems.searchFeatures(at: directory).contains(.savedSearches) else { return nil }
        return fileSystems.nativeURL(at: directory)
    }

    /// The folder at the root of Flat View remains the destination for writes.
    var fileWriteDirectory: URL? { fileContent == .folder || isFlatView ? fileDirectory : nil }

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
        return visibleFiles.filter { $0.folderReadError == nil && selection.contains($0.url) }
    }
    var contentFocusRequest = 0
    @ObservationIgnored weak var previewCommands: FilePaneCommands?
    var showHidden = UserDefaults.standard.bool(forKey: "showHidden") {
        didSet {
            if showHidden != oldValue {
                columns.listings.removeAll()
                children.removeAll()
                updateExpandedDirectories()
            }
        }
    }

    var canGoBack: Bool { location.canGoBack }
    var canGoForward: Bool { location.canGoForward }
    var canGoUp: Bool { canClearSearch || location.canGoUp(in: self) }

    private func visibleRootFiles(ordered shouldSort: Bool) -> [FileItem] {
        let visible: [FileItem]
        switch fileContent {
        case .folder:
            let term = currentSearch.textTerm
            visible = term.isEmpty ? items : items.filter { SavedSearch.contains(term, in: $0.name) }
        case .search: visible = searchResults
        case .tags: visible = filter.isEmpty ? tagResults : tagResults.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        }
        let sized = applyingFolderSizes(to: visible)
        let top = shouldSort ? ordered(sized) : sized
        guard treeActive, !expanded.isEmpty else { return top }
        var rows: [FileItem] = []
        visitTree(top, ordered: shouldSort, includeSizes: true) { item, _ in rows.append(item) }
        return rows
    }

    private struct FileOrdering: Equatable {
        let sort: SearchSort
        let foldersFirst: Bool
        let metadataVersion: UUID?
    }

    private struct OrderedRows {
        let input: [FileItem]
        let output: [FileItem]
    }

    @ObservationIgnored private var currentOrdering: FileOrdering?
    @ObservationIgnored private var orderedRows: [URL?: OrderedRows] = [:]

    private func ordered(_ list: [FileItem], parent: URL? = nil) -> [FileItem] {
        let sort = currentSort
        let scope = metadataSortScope
        let metadata = scope.flatMap { metadataSortResults?.scope == $0 ? metadataSortResults : nil }
        let ordering = FileOrdering(sort: sort, foldersFirst: FileViewPreferences.shared.foldersFirst,
                                    metadataVersion: metadata?.version)
        if currentOrdering != ordering {
            orderedRows.removeAll()
            currentOrdering = ordering
        }
        if let rows = orderedRows[parent], rows.input == list { return rows.output }

        let sorted: [FileItem]
        if scope != nil {
            let values = metadata?.values ?? [:]
            let direction: ComparisonResult = sort.ascending ? .orderedAscending : .orderedDescending
            let entries = list.map { (item: $0, value: values[$0]) }
            sorted = entries.sorted { lhs, rhs in
                switch (lhs.value, rhs.value) {
                case (let left?, let right?):
                    let result = left.compare(to: right)
                    if result != .orderedSame { return result == direction }
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): break
                }
                return lhs.item.name.localizedStandardCompare(rhs.item.name) == .orderedAscending
            }.map(\.item)
        } else {
            sorted = list.sorted(using: FileTableView.Coordinator.comparator(for: sort.column, ascending: sort.ascending))
        }
        let rows = ordering.foldersFirst ? sorted.filter(\.isDirectory) + sorted.filter { !$0.isDirectory } : sorted
        orderedRows[parent] = OrderedRows(input: list, output: rows)
        return rows
    }

    // MARK: Folders opened in place (list view)

    /// Folders that are open in the list. Kept while moving between folders, cleared only by closing them.
    private(set) var expanded = Set<URL>()
    private var children: [URL: FolderListing] = [:]
    private var expandedDirectories = Set<URL>()
    private var treeParents: [URL: URL] = [:]

    /// The tree is only used in the plain list of a folder, not in search results, tag views or filtered lists.
    var treeActive: Bool { viewMode == 0 && tagFilter == nil && !searchActive && filter.isEmpty }

    /// How deep a row is below the folder that is shown (0 = directly inside it).
    func level(of url: URL) -> Int {
        var depth = 0
        var parent = treeParent(of: url)
        while let url = parent {
            depth += 1
            parent = treeParents[url]
        }
        return depth
    }

    func treeParent(of url: URL) -> URL? { treeActive ? treeParents[url] : nil }

    private func visitTree(_ list: [FileItem], parent: URL? = nil, ordered shouldSort: Bool, includeSizes: Bool,
                           visit: (FileItem, URL?) -> Void) {
        for item in list {
            visit(item, parent)
            if item.expandable, expanded.contains(item.url), let kids = children[item.url]?.items {
                let rows = includeSizes ? applyingFolderSizes(to: kids) : kids
                visitTree(shouldSort ? ordered(rows, parent: item.url) : rows, parent: item.url, ordered: shouldSort,
                          includeSizes: includeSizes, visit: visit)
            }
        }
    }

    /// Folders whose content is still being read (a network disk can take a while). The list shows a spinner for them.
    var loading: Set<URL> { Set(visibleExpandedFolders.filter { children[$0] == nil }) }

    private var visibleExpandedFolders: Set<URL> { treeActive ? expandedDirectories : [] }

    private func updateExpandedDirectories() {
        var visible = Set<URL>()
        var parents: [URL: URL] = [:]
        if !expanded.isEmpty {
            visitTree(items, ordered: false, includeSizes: false) { item, parent in
                if let parent { parents[item.url] = parent }
                if item.expandable, expanded.contains(item.url) { visible.insert(item.url) }
            }
        }
        treeParents = parents
        if visible != expandedDirectories { expandedDirectories = visible }
        orderedRows = orderedRows.filter { parent, _ in parent.map(visible.contains) ?? true }
    }

    func toggleExpanded(_ url: URL) {
        if expanded.contains(url) { collapse(url) } else { expand(url) }
    }

    func expand(_ url: URL) {
        guard treeActive, fileSystems.allows(.list, at: url) else { return }
        expanded.insert(url)
        updateExpandedDirectories()
    }

    func collapse(_ url: URL) {
        let prefix = url.path + "/"
        let root = FileReference(url).root
        expanded = expanded.filter { FileReference($0).root != root || ($0 != url && !$0.path.hasPrefix(prefix)) }
        children = children.filter { $0.key != url && !$0.key.path.hasPrefix(prefix) }
        updateExpandedDirectories()
        selection = selection.filter { !$0.path.hasPrefix(prefix) }
    }

    init(url: URL? = nil, selecting child: URL? = nil, fileSystems: FileSystems = .shared,
         metadataSources: MetadataSourceStore = .shared, externalTools: ExternalToolStore = .shared,
         sortDefaults: UserDefaults = .standard) {
        self.fileSystems = fileSystems
        self.metadataSources = metadataSources
        self.externalTools = externalTools
        self.sortDefaults = sortDefaults
        folderSort = SearchSort(column: sortDefaults.string(forKey: "sortKey") ?? "name",
                                ascending: sortDefaults.object(forKey: "sortAscending") as? Bool ?? true)
        let folders = PaneLocation()
        folderLocation = folders
        location = folders
        folder = FolderContents(url: url ?? FileManager.default.homeDirectoryForCurrentUser)
        applyFolderView()
        updatePathRoot()
        load(selecting: child)
    }

    func openLocation(_ location: PaneLocation) {
        selection.removeAll()
        resetFileViewState()
        loadGeneration += 1
        navigationGeneration += 1
        rootLoadTask?.cancel()
        readingRoot = false
        stopSearch()
        tagTask?.cancel()
        tagSearching = false
        self.location = location
    }

    private func resetFileViewState() {
        quickFileFind = nil
        selectFirstResultWhenAvailable = false
        columns.reset()
        iconSelectionCursor.reset()
        renameSelection = nil
        transferSelection = nil
    }

    var isFolderLocation: Bool { location === folderLocation }

    func isCurrentFileView(_ generation: Int, mode: Int) -> Bool {
        isFolderLocation && navigationGeneration == generation && viewMode == mode
    }

    func showFolder() {
        guard !isFolderLocation else { return }
        location = folderLocation
        navigationGeneration += 1
        if isAwaitingFolder { load() }
        if searchActive { restartSearch() }
        if tagFilter != nil { startTagQuery() }
    }

    func isShowingFolder(_ url: URL) -> Bool {
        isFolderLocation && tagFilter == nil && FileReference(currentURL).sameLocation(as: url)
    }

    func navigate(to url: URL, selecting child: URL? = nil) {
        guard fileSystems.allows(.list, at: url) else { return }
        showFolder()
        let target = url.isFileURL ? url.standardizedFileURL : url
        let sameFolder = FileReference(target).sameLocation(as: currentURL)
        if tagFilter != nil {
            clearTag()
            if sameFolder { load(selecting: child); return }
        }
        guard !sameFolder else {
            if searchActive || (child != nil && canClearSearch) { clearSearch() }
            if let child {
                let reference = FileReference(child)
                if let item = items.first(where: { reference.sameLocation(as: $0.url) }) {
                    revealNavigationTarget(item.url)
                } else {
                    load(selecting: child)
                }
            }
            return
        }
        folderLocation.recordNavigation(from: currentURL)
        replaceFolder(with: target)
        clearSearchInput()
        load(selecting: child)
    }

    func goBack() { location.goBack(in: self) }
    func goForward() { location.goForward(in: self) }
    func goUp() {
        if canClearSearch { clearSearch() }
        else { location.goUp(in: self) }
    }
    func reloadCurrentLocation() {
        location.reload(in: self)
        guard isFolderLocation, displayedSearch?.metadataFilters.isEmpty ?? true else { return }
        let urls = Set(visibleFiles(ordered: false).map(\.url))
        guard !urls.isEmpty else { return }
        let generation = navigationGeneration
        Task {
            await fileSystems.invalidateFileMetadata(at: urls)
            if navigationGeneration == generation { fileMetadataRevision += 1 }
        }
    }

    func fileSystemClosed(at root: URL, backedBy backingItem: URL?) {
        if FileReference(currentURL).root == root {
            if isFolderLocation, let backingItem,
               fileSystems.allows(.list, at: FileReference(backingItem).parentDirectory) {
                navigate(to: FileReference(backingItem).parentDirectory, selecting: backingItem)
            } else if isFolderLocation {
                goBack()
            }
            if FileReference(currentURL).root == root {
                restoreFolder(to: FileManager.default.homeDirectoryForCurrentUser)
            }
        }
        folderLocation.forgetFileSystem(at: root)
    }

    func restoreFolder(to url: URL) {
        clearTag()
        clearSearchInput()
        replaceFolder(with: url)
        load()
    }

    private func replaceFolder(with url: URL) {
        navigationGeneration += 1
        folder = FolderContents(url: url)
        updatePathRoot()
        selection.removeAll()
        children.removeAll()
        updateExpandedDirectories()
        directoryRevisions.removeAll()
        completedDirectoryRevisions.removeAll()
        clearFolderSizes()
        stopSearch()
        searchDirectory = nil
        searchResults.removeAll()
        searchError = nil
        foldersScanned = 0
        resetFileViewState()
        applyFolderView()
    }

    private func updatePathRoot() {
        guard let native = fileSystems.nativeURL(at: currentURL) else {
            pathRootTask?.cancel()
            pathRootCandidate = nil
            let root = FileReference(currentURL).root ?? currentURL
            if let container = fileSystems.containerPresentation(at: root), let backing = fileSystems.backingItem(for: root) {
                pathRoot = FolderPathRoot(url: root, name: backing.lastPathComponent, icon: container.icon, ejectable: false)
            } else {
                pathRoot = FolderPathRoot(url: root, name: root.host ?? "/", icon: "network", ejectable: false)
            }
            return
        }
        let candidate = FolderPathRoot.candidate(for: native)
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

    func revealKeyboardSelection(_ url: URL) {
        if usesIconSelection { iconSelectionCursor.reset(to: url) }
        if viewMode == 2 {
            if fileContent == .folder {
                let column = columns.activeColumn
                if columns.picked[column] != url { columns.trimBranch(after: column) }
                columns.picked[column] = url
            }
            columns.selectionCursor.reset(to: url)
        }
        reveal(url)
    }

    private func revealNavigationTarget(_ url: URL) {
        if viewMode == 2 {
            columns.trimBranch(after: 0)
            columns.activeColumn = 0
        }
        revealKeyboardSelection(url)
    }

    func selectionAfterRemoving(_ urls: Set<URL>) -> ((Set<URL>) -> Void)? {
        guard !selection.isDisjoint(with: urls) else { return nil }
        let files = visibleFiles()
        let selected = Set(selectedFiles(in: files).map(\.url))
        guard selected.isSubset(of: urls), let anchor = files.firstIndex(where: { selected.contains($0.url) }) else { return nil }
        let revision = selectionRevision
        let generation = navigationGeneration
        let mode = viewMode
        let directory = fileDirectory
        let text = searchText

        return { [weak self] removed in
            guard let self, self.selectionRevision == revision, selected.isSubset(of: removed),
                  self.isCurrentFileView(generation, mode: mode), self.fileDirectory == directory,
                  self.searchText == text else { return }
            let visible = Set(self.visibleFiles(ordered: false).map(\.url))
            let removedFolders = files.filter { $0.isDirectory && removed.contains($0.url) }.map(\.url)
            let survives = { (file: FileItem) in
                visible.contains(file.url) && !removed.contains(file.url) &&
                    !removedFolders.contains { FileReference.relativePath(of: file.url, under: $0) != nil }
            }
            guard let next = files[anchor...].first(where: survives) ?? files[..<anchor].last(where: survives) else { return }
            self.reveal(next.url)
            if mode == 1 { self.iconSelectionCursor.reset(to: next.url) }
            if mode == 2 { self.columns.selectionCursor.reset(to: next.url) }
        }
    }

    func selectionAfterTransfer(to directory: URL, didSelect: (() -> Void)? = nil,
                                whileVisible: @escaping () -> Bool) -> (([URL]) -> Void)? {
        let destination = FileReference(directory)
        guard let fileWriteDirectory, destination.sameLocation(as: fileWriteDirectory) else { return nil }
        let revision = selectionRevision
        let generation = navigationGeneration
        let mode = viewMode
        let text = searchText
        let isCurrent = { [weak self] in
            guard let self, self.selectionRevision == revision, self.isCurrentFileView(generation, mode: mode),
                  !self.isRenaming, self.searchText == text, let directory = self.fileWriteDirectory,
                  destination.sameLocation(as: directory) else { return false }
            return whileVisible()
        }

        return { [weak self] urls in
            guard let self, isCurrent() else { return }
            let results = urls.map(FileReference.init).filter {
                destination.sameLocation(as: $0.parentDirectory)
            }
            let paths = Set(results.map(\.path))
            guard !paths.isEmpty else { return }
            if let pending = self.transferSelection, pending.directory.sameLocation(as: directory), pending.isCurrent() {
                self.transferSelection?.paths.formUnion(paths)
            } else {
                self.transferSelection = TransferSelection(directory: destination, isCurrent: isCurrent, paths: paths)
            }
            if let didSelect {
                self.transferSelection?.didSelect = { selectedPaths in
                    if !selectedPaths.isDisjoint(with: paths) { didSelect() }
                }
            }
        }
    }

    func dragURLs(startingAt item: FileItem) -> [URL] {
        guard item.folderReadError == nil else { return [] }
        let selected = selection.contains(item.url) ? selectedFiles(ordered: false) : []
        let files = selected.contains(where: { $0.url == item.url }) ? selected : [item]
        let urls = files.map(\.url).sorted { $0.path < $1.path }
        return fileSystems.allowsTransfer(urls, to: nil, move: false, knownItems: files) ? urls : []
    }

    func open(_ urls: Set<URL>, openArchive: (FileItem) -> Void, openRemote: (FileItem) -> Void) {
        let files = visibleFiles(ordered: false)
        for url in urls {
            let item = files.first(where: { $0.url == url }) ?? items.first(where: { $0.url == url }) ??
                columns.listings.values.lazy.compactMap({ $0.items.first { $0.url == url } }).first
            guard let item, fileSystems.canOpen(item) else { continue }
            if item.isDirectory {
                navigate(to: url)
                return
            } else if !item.isLink, !item.isPackage, ArchiveKind.isArchive(url) {
                openArchive(item)
                return
            } else if let native = fileSystems.nativeURL(at: url) {
                if let target = item.localLinkDestination,
                   let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                   values.isDirectory == true, values.isPackage != true {
                    navigate(to: target)
                    return
                }
                NSWorkspace.shared.open(native)
            } else {
                openRemote(item)
            }
        }
    }

    func toggleHidden() {
        guard isFolderLocation else { return }
        showHidden.toggle()
        load()
    }

    func load() { load(selecting: nil) }

    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var rootLoadTask: Task<Void, Never>?
    private var readingRoot = false

    private func load(selecting child: URL?) {
        guard isFolderLocation else { return }
        rootLoadTask?.cancel()
        readingRoot = true
        let navigating = isAwaitingFolder
        if !isRenaming { selection.removeAll() }
        enclosingFolderSelection = nil
        loadGeneration += 1
        let generation = loadGeneration
        let dir = currentURL
        let hidden = showHidden
        let childReference = child.map(FileReference.init)
        if navigating {
            // Delay the spinner for quick reads. The new folder is empty until its own rows arrive.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, self.matchesFolderRequest(dir, hidden: hidden, generation: generation),
                      self.isAwaitingFolder else { return }
                self.folder.showsProgress = true
            }
        }
        rootLoadTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.matchesFolderRequest(dir, hidden: hidden, generation: generation) {
                if self.isRenaming && !navigating {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                let listing = await self.fileSystems.reads.read(dir, using: self.fileSystems, hidden: hidden, notBefore: .now, priority: .userInitiated)
                guard !Task.isCancelled, self.matchesFolderRequest(dir, hidden: hidden, generation: generation), let listing else { return }
                // Retry a refresh if an edit began after its listing was requested.
                if self.isRenaming && !navigating { continue }
                if let error = listing.error {
                    self.folder = FolderContents(url: dir, error: error)
                    self.children = [:]
                        self.updateExpandedDirectories()
                    self.clearFolderSizes()
                } else {
                    self.applyListing(listing)
                    if let childReference, let child = listing.items.first(where: { childReference.sameLocation(as: $0.url) }) {
                        self.revealNavigationTarget(child.url)
                    }
                }
                self.readingRoot = false
                if self.searchActive { self.restartSearch() }
                return
            }
        }
    }

    private func matchesFolderRequest(_ dir: URL, hidden: Bool, generation: Int) -> Bool {
        isFolderLocation && currentURL == dir && showHidden == hidden && loadGeneration == generation
    }

    /// Selects the new item as soon as the refresh of its own folder publishes it.
    func addCreated(_ url: URL) {
        let parent = url.deletingLastPathComponent()
        guard let fileDirectory, FileReference(parent).sameLocation(as: fileDirectory) else { return }
        selection = [url]
    }

    func trackRenameSelection(_ request: PaneRenameRequest, newName: String) {
        guard request.belongs(to: self), fileContent == .folder || isFlatView, selection.contains(request.url) else { return }
        let parent = FileReference(request.url).parentDirectory
        let destination = parent.appending(path: newName, directoryHint: request.url.hasDirectoryPath ? .isDirectory : .notDirectory)
        renameSelection = RenameSelection(request: request, destination: FileReference(destination))
    }

    func finishRenameSelection(_ request: PaneRenameRequest, succeeded: Bool) {
        guard renameSelection?.request == request else { return }
        if succeeded, request.belongs(to: self), fileContent == .folder || isFlatView, selection.contains(request.url) {
            renameSelection?.succeeded = true
        } else {
            renameSelection = nil
        }
    }

    // MARK: Tags

    /// Shows new tags on files without re-reading the folder.
    func applyTagChanges(_ map: [URL: [String]]) {
        for i in folder.items.indices { if let t = map[folder.items[i].url] { folder.items[i].tags = t } }
        for key in Array(children.keys) {
            guard var listing = children[key] else { continue }
            for i in listing.items.indices { if let tags = map[listing.items[i].url] { listing.items[i].tags = tags } }
            children[key] = listing
        }
        columns.applyTagChanges(map)
        for i in searchResults.indices { if let t = map[searchResults[i].url] { searchResults[i].tags = t } }
        if tagFilter != nil {
            for i in tagResults.indices { if let t = map[tagResults[i].url] { tagResults[i].tags = t } }
        }
        if let f = tagFilter, savedSearchID == nil {
            let store = TagStore.shared
            tagResults.removeAll { item in map[item.url] != nil && !item.tags.contains { store.matches($0, f) } }
        }
    }

    func showSaved(_ search: SavedSearch) {
        let root = searchScopeDirectory
        guard let resolved = search.resolved(in: root) else { return }
        showFolder()
        stopSearch()
        searchDirectory = nil
        navigationGeneration += 1
        resetFileViewState()
        savedSearchID = search.id
        savedSearchRoot = root
        savedSearchSort = search.sort
        tagScanCandidate = nil
        tagFilter = search.name
        tagResults = []
        selection.removeAll()
        clearSearchInput()
        startTagQuery(saved: resolved)
    }

    func showTag(_ name: String) {
        showFolder()
        let directory = fileDirectory ?? currentURL
        stopSearch()
        searchDirectory = nil
        navigationGeneration += 1
        resetFileViewState()
        savedSearchID = nil
        savedSearchRoot = nil
        savedSearchSort = nil
        tagScanCandidate = directory.isFileURL ? directory : nil
        tagFilter = name
        tagResults = []
        selection.removeAll()
        clearSearchInput()
        startTagQuery()
    }

    func clearTag() {
        if tagFilter != nil {
            navigationGeneration += 1
            resetFileViewState()
        }
        tagTask?.cancel()
        tagScanCandidate = nil
        tagFilter = nil
        savedSearchID = nil
        savedSearchRoot = nil
        savedSearchSort = nil
        tagResults = []
        tagSearching = false
    }

    /// Folder to scan by hand if Spotlight cannot index its volume.
    @ObservationIgnored private var tagScanCandidate: URL?

    private func startTagQuery(keepingResults: Bool = false, saved: SavedSearch? = nil, refreshMetadata: Bool = false) {
        tagTask?.cancel()
        guard let name = tagFilter else { return }
        searchError = nil
        tagSearching = true
        let generation = navigationGeneration
        if let saved = saved ?? savedSearchID.flatMap({ SavedSearchStore.shared.item($0) }) {
            guard let query = saved.resolved(in: savedSearchRoot) else {
                tagSearching = false
                return
            }
            let root = URL(fileURLWithPath: query.folder.isEmpty ? "/" : query.folder, isDirectory: true)
            let stream = fileSearch(query, in: root, refreshMetadata: refreshMetadata)
            tagTask = Task { [weak self] in
                var refreshed: [FileItem] = []
                var failure: String?
                for await batch in stream {
                    guard let self, !Task.isCancelled, self.navigationGeneration == generation else { return }
                    if keepingResults { refreshed.append(contentsOf: batch.items) }
                    else { self.tagResults.append(contentsOf: batch.items) }
                    failure = batch.error
                }
                guard let self, !Task.isCancelled, self.navigationGeneration == generation else { return }
                if keepingResults, failure == nil {
                    self.tagResults = refreshed
                    self.selectedURLs.formIntersection(refreshed.map(\.url))
                    if refreshMetadata, !query.metadataFilters.isEmpty { self.fileMetadataRevision += 1 }
                }
                self.searchError = failure
                self.tagSearching = false
                self.selectFirstResultWhenAvailable = false
            }
            return
        }
        let candidate = tagScanCandidate
        tagTask = Task { [weak self] in
            let volume = Task.detached(priority: .utility) { () -> URL? in
                guard let candidate, !Task.isCancelled,
                      (try? candidate.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false else { return nil }
                return candidate
            }
            defer { volume.cancel() }
            let urls = await TagQuery.run(name)
            guard !Task.isCancelled else { return }
            let items = await Self.tagItems(urls)
            guard let self, !Task.isCancelled, self.navigationGeneration == generation else { return }
            if !keepingResults { self.tagResults = items }
            var combined = items
            if let scanRoot = await volume.value, !Task.isCancelled {
                let extra = await TagQuery.scan(name, root: scanRoot)
                let known = Set(urls)
                let extraItems = await Self.tagItems(extra.filter { !known.contains($0) })
                guard !Task.isCancelled, self.navigationGeneration == generation else { return }
                if keepingResults { combined.append(contentsOf: extraItems) }
                else { self.tagResults.append(contentsOf: extraItems) }
            }
            guard !Task.isCancelled, self.navigationGeneration == generation else { return }
            if keepingResults {
                self.tagResults = combined
                self.selectedURLs.formIntersection(combined.map(\.url))
            }
            self.tagSearching = false
            self.selectFirstResultWhenAvailable = false
        }
    }

    nonisolated private static func tagItems(_ urls: [URL]) async -> [FileItem] {
        guard !Task.isCancelled else { return [] }
        let worker = Task.detached(priority: .utility) {
            let home = NSHomeDirectory()
            var items: [FileItem] = []
            items.reserveCapacity(urls.count)
            for url in urls {
                if Task.isCancelled { break }
                var item = FileItem(url: url)
                let parent = url.deletingLastPathComponent().path
                item.folder = parent == home || parent.hasPrefix(home + "/") ? "~" + String(parent.dropFirst(home.count)) : parent
                items.append(item)
            }
            return items
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    // MARK: Search in subfolders

    var canStopSearch: Bool {
        isFolderLocation && (searching || aiAsking || (savedSearchID != nil && tagSearching))
    }

    func stopSearch() {
        selectFirstResultWhenAvailable = false
        cancelSearchEdit()
        searchTask?.cancel()
        searching = false
        aiTask?.cancel()
        aiAsking = false
        if savedSearchID != nil {
            tagTask?.cancel()
            tagSearching = false
        }
    }

    func fileSearch(_ query: SavedSearch, in root: URL, refreshMetadata: Bool = false,
                    filesOnly: Bool = false) -> AsyncStream<FileSearchBatch> {
        fileSystems.search(query, in: root, showHidden: showHidden, filesOnly: filesOnly,
                           metadata: MetadataSearch.Context(sources: metadataSources.sources, helpers: externalTools.scriptHelpers,
                                                            refresh: refreshMetadata))
    }

    func restartSearch(keepingResults: Bool = false, refreshMetadata: Bool = false) {
        searchTask?.cancel()
        searchError = nil
        if !keepingResults {
            searchResults = []
            foldersScanned = 0
        }
        guard isFolderLocation, searchActive else {
            if searchDirectory != nil {
                navigationGeneration += 1
                columns.selectionCursor.reset()
            }
            searchDirectory = nil
            searching = false
            return
        }
        if !keepingResults {
            navigationGeneration += 1
            columns.selectionCursor.reset()
        }
        searching = true
        let flatView = isFlatView
        let directory = flatView ? browsingDirectory : searchDirectory ?? browsingDirectory
        let root = directory.isFileURL ? directory.standardizedFileURL : FileReference(directory).directoryURL
        if !flatView { searchDirectory = root }
        let generation = navigationGeneration
        let query = currentSearch
        let stream = fileSearch(query, in: root, refreshMetadata: refreshMetadata, filesOnly: flatView)
        searchTask = Task { [weak self] in
            var refreshed: [FileItem] = []
            var failure: String?
            for await batch in stream {
                guard let self, !Task.isCancelled, self.navigationGeneration == generation else { return }
                if keepingResults { batch.append(to: &refreshed) }
                else { batch.append(to: &self.searchResults) }
                self.foldersScanned = batch.folders
                failure = batch.error
            }
            guard let self, !Task.isCancelled, self.navigationGeneration == generation else { return }
            if keepingResults, failure == nil {
                self.searchResults = refreshed
                if flatView {
                    let renameParent = self.renameSelection?.request.url.deletingLastPathComponent()
                    self.retainSelection(in: renameParent ?? root, items: refreshed, onlyThisDirectory: true)
                    self.applyTransferSelection(in: root, readSucceeded: true)
                } else {
                    self.selectedURLs.formIntersection(refreshed.map(\.url))
                }
                if refreshMetadata, !query.metadataFilters.isEmpty { self.fileMetadataRevision += 1 }
            } else if flatView, failure == nil {
                self.selectedURLs.formIntersection(self.searchResults.map(\.url))
            }
            self.searchError = failure
            self.searching = false
            self.selectFirstResultWhenAvailable = false
        }
    }

    // MARK: Watching the folder for changes made outside the app

    nonisolated struct DirectoryWatch: Hashable, Sendable {
        enum Slot: Hashable, Sendable { case root, tree, column }

        nonisolated struct Revision: Hashable, Sendable {
            let id = UUID()
            let requestedAt = ContinuousClock.now
        }

        let url: URL
        let slot: Slot
        let showHidden: Bool
        let revision: Revision?
    }

    private var directoryRevisions: [FileReference: DirectoryWatch.Revision] = [:]
    @ObservationIgnored private var completedDirectoryRevisions: [DirectoryWatch.Slot: [FileReference: UUID]] = [:]

    var directoryWatches: [DirectoryWatch] {
        guard isFolderLocation, fileContent == .folder else { return [] }
        let nested = viewMode == 2 ? columns.chain : Array(visibleExpandedFolders)
        let nestedSlot: DirectoryWatch.Slot = viewMode == 2 ? .column : .tree
        return [directoryWatch(currentURL, slot: .root)] + nested.map { directoryWatch($0, slot: nestedSlot) }
    }

    private func directoryWatch(_ url: URL, slot: DirectoryWatch.Slot) -> DirectoryWatch {
        DirectoryWatch(url: url, slot: slot, showHidden: showHidden, revision: directoryRevisions[FileReference(url)])
    }

    private func isWatching(_ watch: DirectoryWatch) -> Bool {
        guard isFolderLocation, fileContent == .folder, watch.showHidden == showHidden,
              directoryRevisions[FileReference(watch.url)] == watch.revision else { return false }
        switch watch.slot {
        case .root: return watch.url == currentURL
        case .tree: return treeActive && expandedDirectories.contains(watch.url)
        case .column: return viewMode == 2 && columns.chain.contains(watch.url)
        }
    }

    func reloadDisplayedContent() {
        clearFolderSizes()
        refreshContent(refreshMetadata: true)
    }

    func refreshContent(in paths: Set<FileReference>? = nil, refreshMetadata: Bool = false) {
        guard isFolderLocation else { return }
        switch fileContent {
        case .folder:
            let revision = DirectoryWatch.Revision()
            for watch in directoryWatches {
                if paths?.contains(where: { $0.sameLocation(as: watch.url) }) ?? true {
                    directoryRevisions[FileReference(watch.url)] = revision
                }
            }
        case .search:
            let directory = fileDirectory ?? currentURL
            let root = directory.isFileURL ? directory.standardizedFileURL : directory
            if paths?.contains(where: { FileReference.relativePath(of: $0.url, under: root) != nil }) ?? true {
                restartSearch(keepingResults: true, refreshMetadata: refreshMetadata)
            }
        case .tags:
            startTagQuery(keepingResults: true, refreshMetadata: refreshMetadata)
        }
    }

    func pendingDirectoryRefreshTime(for watch: DirectoryWatch) -> ContinuousClock.Instant? {
        let directory = FileReference(watch.url)
        guard let revision = watch.revision, directoryRevisions[directory] == revision,
              completedDirectoryRevisions[watch.slot]?[directory] != revision.id else { return nil }
        return revision.requestedAt
    }

    /// One task per represented directory. A sleeping share does not delay the other columns or panes.
    func watchDirectory(_ watch: DirectoryWatch) async {
        let request = FileColumnState.FolderRequest(url: watch.url, showHidden: watch.showHidden)
        let directory = FileReference(watch.url)
        var firstRead = true
        while !Task.isCancelled, isWatching(watch) {
            let notBefore = pendingDirectoryRefreshTime(for: watch)
            let force = notBefore != nil
            let signature: Int?
            switch watch.slot {
            case .root: signature = folder.signature
            case .tree: signature = children[watch.url].flatMap { $0.error == nil ? $0.signature : nil }
            case .column: signature = columns.listings[request].flatMap { $0.error == nil ? $0.signature : nil }
            }
            if !isRenaming, !(watch.slot == .root && readingRoot), force || (firstRead && signature == nil) || NSApplication.shared.isActive {
                let generation = loadGeneration
                let previous = force ? nil : signature
                var listing = await fileSystems.reads.read(watch.url, using: fileSystems, hidden: watch.showHidden,
                                                           unlessUnchanged: previous, notBefore: notBefore,
                                                           priority: force ? .userInitiated : .utility)
                if watch.slot == .column, let items = listing?.items, listing?.error == nil, !Task.isCancelled {
                    listing?.items = await Task.detached(priority: .utility) { FileColumnState.columnOrder(items) }.value
                }
                guard !Task.isCancelled, isWatching(watch) else { return }
                if loadGeneration == generation, !isRenaming {
                    let completesRefresh = force && pendingDirectoryRefreshTime(for: watch) != nil
                    if let listing, !force || completesRefresh {
                        publishListing(listing, for: watch, request: request)
                    }
                    if completesRefresh, let revision = watch.revision {
                        completedDirectoryRevisions[watch.slot, default: [:]][directory] = revision.id
                        applyTransferSelection(for: watch, listing: listing)
                    }
                    firstRead = false
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func publishListing(_ listing: FolderListing, for watch: DirectoryWatch, request: FileColumnState.FolderRequest) {
        switch watch.slot {
        case .root:
            if let error = listing.error {
                if folder.signature == nil, folder.error != error { folder = FolderContents(url: watch.url, error: error) }
            } else {
                applyListing(listing)
            }
        case .tree:
            if listing.error == nil {
                children[watch.url] = listing
                updateExpandedDirectories()
                retainSelection(in: watch.url, items: listing.items)
            } else if children[watch.url] == nil {
                children[watch.url] = listing
            }
        case .column:
            columns.applyListing(listing, for: request, in: self)
        }
    }

    private func applyTransferSelection(for watch: DirectoryWatch, listing: FolderListing?) {
        let activeSlot: DirectoryWatch.Slot = viewMode == 2 && columns.activeColumn > 0 ? .column : .root
        guard watch.slot == activeSlot else { return }
        applyTransferSelection(in: watch.url, readSucceeded: listing.map { $0.error == nil } ?? false)
    }

    private func applyTransferSelection(in directory: URL, readSucceeded: Bool) {
        guard let pending = transferSelection, pending.directory.sameLocation(as: directory) else { return }
        transferSelection = nil
        guard readSucceeded, pending.isCurrent() else { return }
        let results = visibleFiles(ordered: false).filter { pending.paths.contains($0.reference.path) }
        guard let first = results.first else { return }
        selectedURLs = Set(results.map(\.url))
        enclosingFolderSelection = first.url
        if usesIconSelection { iconSelectionCursor.reset(to: first.url) }
        if viewMode == 2 { columns.selectionCursor.reset(to: first.url) }
        pending.didSelect?(Set(results.map { $0.reference.path }))
    }

    /// Shows a folder that was read in the background, keeping the selection and the calculated folder sizes.
    private func applyListing(_ listing: FolderListing) {
        let rows = listing.items
        folder = FolderContents(url: currentURL, items: rows, signature: listing.signature)
        updateExpandedDirectories()
        if currentURL.isFileURL { TagStore.shared.remember(rows.flatMap(\.tags)) }
        if fileContent == .folder, viewMode != 2 || columns.activeColumn == 0 {
            retainSelection(in: currentURL, items: rows)
        }
        if viewMode == 2, tagFilter == nil, !searchActive {
            columns.reconcileBranch(in: currentURL, items: rows, pane: self)
        }
        startFolderSizes()
    }

    func retainSelection(in directory: URL, items: [FileItem], onlyThisDirectory: Bool = false) {
        guard !selection.isEmpty else {
            renameSelection = nil
            return
        }
        let parent = FileReference(directory)
        var surviving: Set<URL>
        if onlyThisDirectory {
            surviving = selection.intersection(items.map(\.url))
        } else {
            let present = Set(items.map { $0.reference.path })
            surviving = selection.filter { url in
                !parent.sameLocation(as: url.deletingLastPathComponent()) || present.contains(FileReference(url).path)
            }
        }
        if let pending = renameSelection, parent.sameLocation(as: pending.request.url.deletingLastPathComponent()) {
            let original = pending.request.url
            if !pending.request.belongs(to: self) || !selection.contains(original) {
                renameSelection = nil
            } else if pending.succeeded, let item = items.first(where: { pending.destination.sameLocation(as: $0.url) }) {
                surviving.remove(original)
                surviving.insert(item.url)
                enclosingFolderSelection = item.url
                if usesIconSelection { iconSelectionCursor.reset(to: item.url) }
                if viewMode == 2 { columns.selectionCursor.reset(to: item.url) }
                renameSelection = nil
            } else if pending.succeeded, !surviving.contains(original) {
                renameSelection = nil
            } else {
                // A background read can see the rename before its completion reaches the pane.
                surviving.insert(original)
            }
        }
        // A refresh can prune a removed row before the operation reports success.
        if surviving != selection { selectedURLs = surviving }
    }

    /// True while a name is edited in the list of this pane.
    @ObservationIgnored var isRenaming = false

    private enum FolderSize: Equatable {
        case pending
        case calculated(Int64)
    }

    private var folderSizes: [URL: FolderSize] = [:]
    @ObservationIgnored private var folderSizeQueue: [URL] = []
    @ObservationIgnored private var requestedFolderSizes: Set<URL> = []
    @ObservationIgnored private var sizeTask: Task<Void, Never>?

    func applyingFolderSizes(to items: [FileItem]) -> [FileItem] {
        guard !folderSizes.isEmpty else { return items }
        return items.map { item in
            guard item.isDirectory, let size = folderSizes[item.url] else { return item }
            var row = item
            switch size {
            case .pending:
                row.sizePending = true
            case .calculated(let bytes):
                row.size = bytes
                row.sizeCalculated = true
            }
            return row
        }
    }

    func canCalculateFolderSize(_ item: FileItem) -> Bool {
        isFolderLocation && item.isDirectory
            && (fileSystems.nativeURL(at: item.url) != nil || (!item.isLink && fileSystems.allows(.list, at: item.url)))
    }

    func calculateFolderSizes(for items: [FileItem], reportFailure: ((String) -> Void)? = nil) {
        enqueueFolderSizes(items.filter { canCalculateFolderSize($0) }.map(\.url), manually: true, reportFailure: reportFailure)
    }

    /// Calculates the total size of every folder in the background when "Calculate all folder sizes" is on.
    private func startFolderSizes() {
        guard fileSystems.nativeURL(at: currentURL) != nil, FileViewPreferences.shared.calculateAllFolderSizes else { return }
        enqueueFolderSizes(items.filter(\.isDirectory).map(\.url), manually: false)
    }

    private func enqueueFolderSizes(_ urls: [URL], manually: Bool, reportFailure: ((String) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        var pending: [URL: FolderSize] = [:]
        for url in urls where folderSizes[url] != .pending && (manually || folderSizes[url] == nil) {
            pending[url] = .pending
        }
        var toQueue = Set(pending.keys)
        if manually {
            let selected = Set(urls)
            requestedFolderSizes.formUnion(selected)
            // Move queued selections ahead of the automatic work. An active scan is reused.
            folderSizeQueue.removeAll { url in
                guard selected.contains(url) else { return false }
                toQueue.insert(url)
                return true
            }
        }
        let queued = urls.reversed().filter { toQueue.remove($0) != nil }
        if manually { folderSizeQueue.append(contentsOf: queued) }
        else { folderSizeQueue.insert(contentsOf: queued, at: 0) }
        if !pending.isEmpty { folderSizes.merge(pending) { _, new in new } }

        guard sizeTask == nil, !folderSizeQueue.isEmpty else { return }
        sizeTask = Task { [weak self, fileSystems] in
            var results: [URL: FolderSize] = [:]
            var lastPublished = ContinuousClock.now
            while !Task.isCancelled, let url = self?.folderSizeQueue.popLast() {
                let priority: TaskPriority = self?.requestedFolderSizes.contains(url) == true ? .userInitiated : .utility
                let scan = Task.detached(priority: priority) {
                    try await fileSystems.folderSize(at: url)
                }
                let result = await withTaskCancellationHandler { await scan.result } onCancel: { scan.cancel() }
                guard let self, !Task.isCancelled else { return }
                switch result {
                case .success(let size):
                    results[url] = .calculated(size)
                case .failure(let error):
                    self.folderSizes.removeValue(forKey: url)
                    self.requestedFolderSizes.remove(url)
                    reportFailure?("\(url.lastPathComponent): \(error.localizedDescription)")
                }
                let requested = !self.requestedFolderSizes.isDisjoint(with: results.keys)
                // Batch automatic results to limit redraws when a folder contains many subfolders.
                if requested || self.folderSizeQueue.isEmpty || ContinuousClock.now - lastPublished > .seconds(1) {
                    self.folderSizes.merge(results) { _, new in new }
                    self.requestedFolderSizes.subtract(results.keys)
                    results.removeAll()
                    lastPublished = .now
                }
            }
            if !Task.isCancelled { self?.sizeTask = nil }
        }
    }

    private func clearFolderSizes() {
        sizeTask?.cancel()
        sizeTask = nil
        folderSizeQueue.removeAll()
        requestedFolderSizes.removeAll()
        folderSizes.removeAll()
    }
}

private struct FolderContents {
    let url: URL
    var items: [FileItem] = []
    var signature: Int?
    var error: String?
    var showsProgress = false
}
