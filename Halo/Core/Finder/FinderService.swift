import Foundation
import Security

// MARK: - FinderService  (F-077)
//
// The one owner of Halo Files: its settings, the name index, change watching,
// both search sources, recent files and saved searches. Nothing is read until
// the user has chosen places to index.

struct SavedSearch: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var query: String
}

struct FinderSettings: Codable, Equatable, Sendable {
    /// Folders to index.
    var roots: [String] = []
    /// Never entered, at the user's request.
    var excluded: [String] = []
    var includeBuildFolders = false
    var searchInsideFiles = true
    var showHidden = false
    /// Names are found here; contents are never read.
    var privateFolders: [String] = []
    var pauseOnLowPower = true

    init(roots: [String] = []) { self.roots = roots }

    /// Every field is optional on disk, so a later one cannot reset the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roots = try c.decodeIfPresent([String].self, forKey: .roots) ?? []
        excluded = try c.decodeIfPresent([String].self, forKey: .excluded) ?? []
        includeBuildFolders = try c.decodeIfPresent(Bool.self, forKey: .includeBuildFolders) ?? false
        searchInsideFiles = try c.decodeIfPresent(Bool.self, forKey: .searchInsideFiles) ?? true
        showHidden = try c.decodeIfPresent(Bool.self, forKey: .showHidden) ?? false
        privateFolders = try c.decodeIfPresent([String].self, forKey: .privateFolders) ?? []
        pauseOnLowPower = try c.decodeIfPresent(Bool.self, forKey: .pauseOnLowPower) ?? true
    }

    func isPrivate(_ path: String) -> Bool {
        privateFolders.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    var rules: ExclusionRules {
        var rules = ExclusionRules()
        rules.folderNames = ExclusionRules.trashFolderNames
        if !includeBuildFolders { rules.folderNames.formUnion(ExclusionRules.buildFolderNames) }
        rules.paths = Set(excluded)
        return rules
    }
}

@MainActor
final class FinderService: ObservableObject {

    static let shared = FinderService()

    enum State: Equatable {
        /// No places chosen yet.
        case notSetUp
        case loading
        case indexing(files: Int)
        case paused(files: Int)
        case ready
        case failed(String)
    }

    @Published private(set) var state = State.notSetUp
    @Published private(set) var summary = FileIndexSummary()
    @Published private(set) var hasFullDiskAccess = false
    @Published private(set) var savedSearches: [SavedSearch] = []
    /// Bumped whenever the index changed, so open result lists can refresh.
    @Published private(set) var revision = 0
    @Published var settings: FinderSettings {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }

    nonisolated static let isSandboxed: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
        return (value as? Bool) == true
    }()

    /// Rename, copy, move, trash and undo. Its journal sits beside the index.
    private(set) lazy var operations: FileOperationEngine = {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return FileOperationEngine(journal: OperationJournal(file: folder.appendingPathComponent("operations.json")))
    }()

    private let folder: URL
    private let defaults: UserDefaults
    private var index: FileIndex?
    private var watcher: IndexWatcher?
    private var scan: Task<Void, Never>?
    private var frecency = FrecencyStore()
    private let spotlight = SpotlightSearcher()

    private enum Key {
        static let settings = "haloFinder.settings"
        static let saved = "haloFinder.savedSearches"
    }

    init(folder: URL? = nil, defaults: UserDefaults = .standard) {
        self.folder = folder ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Halo/finder", isDirectory: true)
        self.defaults = defaults
        settings = Self.decode(FinderSettings.self, defaults.data(forKey: Key.settings)) ?? FinderSettings()
        savedSearches = Self.decode([SavedSearch].self, defaults.data(forKey: Key.saved)) ?? []
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        data.flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private var frecencyFile: URL { folder.appendingPathComponent("recent.json") }

    // MARK: - Lifecycle

    /// Call once at launch. Does nothing until places have been chosen.
    func start() async {
        refreshPermissions()
        guard !settings.roots.isEmpty, index == nil else { return }
        state = .loading
        do {
            let index = try FileIndex(folder: folder)
            self.index = index
            frecency = FrecencyStore(contentsOf: frecencyFile)
            let usable = try await index.load(rules: settings.rules)
            await refreshSummary()
            if usable && Set(summary.roots) == Set(FileIndex.outermost(settings.roots.map(FileIndex.canonical))) {
                state = .ready
                await watch(since: index.eventID())
            } else {
                rebuild()
            }
        } catch {
            state = .failed("The search index could not be opened.")
        }
    }

    /// Scans every chosen place again.
    func rebuild() {
        guard let index else { return }
        scan?.cancel()
        watcher?.stop()
        let roots = settings.roots
        let rules = settings.rules
        // Fewer threads when the Mac is saving power or already hot.
        let constrained = (settings.pauseOnLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled)
            || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let since = IndexWatcher.currentEventID()
        state = .indexing(files: 0)
        let progress: @Sendable (Int) -> Void = { [weak self] count in
            Task { @MainActor [weak self] in
                if case .indexing = self?.state { self?.state = .indexing(files: count) }
            }
        }
        scan = Task { [weak self] in
            await index.rebuild(roots: roots, rules: rules, threads: constrained ? 1 : 4, progress: progress)
            guard !Task.isCancelled, let self else { return }
            await index.setEventID(since)
            await self.refreshSummary()
            self.state = .ready
            self.revision += 1
            await self.watch(since: since)
        }
    }

    /// Stops the scan; what was found stays searchable.
    func pause() {
        guard case .indexing(let files) = state else { return }
        scan?.cancel()
        state = .paused(files: files)
    }

    func resume() {
        if case .paused = state { rebuild() }
    }

    /// Deletes the stored index and recent files, and forgets the chosen places.
    func forgetIndex() async {
        scan?.cancel()
        watcher?.stop()
        await index?.forget()
        frecency = FrecencyStore()
        // Halo's own file, not the user's.
        frecency.save(to: frecencyFile)
        operations.journal.clear()
        settings.roots = []
        await refreshSummary()
        state = .notSetUp
        revision += 1
    }

    private func settingsChanged(from old: FinderSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Key.settings) }
        let needsScan = old.roots != settings.roots || old.excluded != settings.excluded
            || old.includeBuildFolders != settings.includeBuildFolders
        guard needsScan, !settings.roots.isEmpty else { return }
        if index == nil {
            Task { await start() }
        } else {
            rebuild()
        }
    }

    private func watch(since: UInt64?) async {
        guard let index else { return }
        let watcher = IndexWatcher { [weak self] changes, last in
            Task { [weak self] in
                await index.apply(changes: changes.map { ($0.path, $0.recursive) })
                await index.setEventID(last)
                await self?.changesApplied()
            }
        }
        self.watcher = watcher
        watcher.start(roots: await index.summary().roots, since: since)
    }

    private func changesApplied() async {
        await refreshSummary()
        revision += 1
    }

    private func refreshSummary() async {
        summary = await index?.summary() ?? FileIndexSummary()
    }

    /// Opening the privacy database succeeds only with Full Disk Access, and
    /// failing raises no prompt.
    func refreshPermissions() {
        let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
        let descriptor = open(path, O_RDONLY)
        hasFullDiskAccess = descriptor >= 0
        if descriptor >= 0 { close(descriptor) }
    }

    // MARK: - Searching

    /// Name results from the index. Returns quickly; follow with `contents`.
    func search(_ request: SearchRequest) async -> SearchOutcome {
        let started = Date()
        var outcome = SearchOutcome(query: QueryParser.parse(request.text))
        guard let index else { return outcome }

        if outcome.query.isEmpty {
            outcome.names = await recents(limit: 12)
            outcome.total = outcome.names.count
        } else if let (criteria, scopes) = SearchEngine.criteria(for: outcome.query, request: request) {
            let found = await index.search(criteria, folderScope: scopes)
            let words = outcome.query.groups.flatMap { $0 }
            let results = found.hits.map {
                SearchResult(item: $0.item, source: .name($0.match.quality), highlights: words)
            }
            outcome.names = explained(SearchEngine.rank(results, sort: request.sort) { frecency.score($0) },
                                      query: outcome.query)
            outcome.total = found.total
        }
        outcome.seconds = Date().timeIntervalSince(started)
        return outcome
    }

    /// Text, tag and origin matches from Spotlight that the names did not
    /// already show.
    func contents(for outcome: SearchOutcome, request: SearchRequest) async -> [SearchResult] {
        let query = outcome.query
        var ask = SpotlightQuery()
        for filter in query.filters {
            switch filter.value {
            case .content(let text): ask.content.append(text)
            case .tag(let tag): ask.tags.append(tag)
            case .source(let source): ask.sources.append(source)
            default: break
            }
        }
        // A typed word is also looked for inside files, unless that is off.
        var fromWords = false
        if ask.isEmpty, settings.searchInsideFiles, query.nameText.count >= 3,
           !query.nameText.contains("*") {
            ask.content = query.groups.compactMap(\.first)
            fromWords = true
        }
        guard !ask.isEmpty else { return [] }

        let scopes: [String]
        switch request.scope {
        case .everywhere: scopes = settings.roots
        case .home: scopes = [NSHomeDirectory()]
        case .folder(let path): scopes = [path]
        }
        let paths = await spotlight.search(ask, scopes: scopes)
        if Task.isCancelled { return [] }

        // The words were looked for in the text, not the name.
        var rest = query
        if fromWords { rest.groups = [] }
        let shown = Set(outcome.names.map(\.item.path))
        let excluded = settings.excluded
        // Text found inside a private folder is not reported.
        let privateFolders = ask.content.isEmpty ? [] : settings.privateFolders
        let phrase = ask.content.joined(separator: " ")
        return await Task.detached(priority: .userInitiated) { () -> [SearchResult] in
            var results: [SearchResult] = []
            for path in paths where !shown.contains(path) && results.count < 50 {
                if (excluded + privateFolders).contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { continue }
                guard let item = Self.item(at: path), SearchEngine.passes(item, query: rest, request: request)
                else { continue }
                // Snippets read the file, so only the first few get one, and
                // never one that would have to be downloaded.
                let snippet = results.count < 8 && !phrase.isEmpty && !item.isCloudOnly
                    ? SearchEngine.snippet(for: phrase, in: item.url) : nil
                var result = SearchResult(item: item, source: .spotlight(snippet: snippet))
                result.reason = SearchEngine.reason(for: result, query: query.contentTerms.isEmpty
                    ? SearchQuery(filters: [SearchFilter(value: .content(phrase), label: "", words: [], understood: false)])
                    : query)
                results.append(result)
            }
            return results
        }.value
    }

    nonisolated static func item(at path: String) -> IndexedItem? {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .creationDateKey,
                                         .isDirectoryKey, .isHiddenKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        return IndexedItem(id: 0, path: path, name: url.lastPathComponent, size: Int64(values.fileSize ?? 0),
                           modified: values.contentModificationDate ?? .distantPast,
                           created: values.creationDate ?? .distantPast,
                           isDirectory: values.isDirectory ?? false, isHidden: values.isHidden ?? false,
                           isCloudOnly: values.ubiquitousItemDownloadingStatus == .notDownloaded)
    }

    private func explained(_ results: [SearchResult], query: SearchQuery) -> [SearchResult] {
        results.map {
            var result = $0
            result.reason = SearchEngine.reason(for: result, query: query)
            return result
        }
    }

    private func recents(limit: Int) async -> [SearchResult] {
        let paths = frecency.recent(limit)
        return await Task.detached {
            paths.compactMap { path in
                Self.item(at: path).map { SearchResult(item: $0, source: .recent, reason: "Opened recently from Halo") }
            }
        }.value
    }

    // MARK: - Why nothing was found

    func diagnose(_ request: SearchRequest, outcome: SearchOutcome) async -> SearchDiagnosis {
        var diagnosis = SearchDiagnosis()
        diagnosis.indexIncomplete = state != .ready
        diagnosis.offlineRoots = summary.offlineRoots
        diagnosis.unreadableFolders = summary.unreadableFolders
        diagnosis.needsFullDiskAccess = !hasFullDiskAccess && !Self.isSandboxed
        diagnosis.skippedFolderNames = settings.rules.folderNames.subtracting(ExclusionRules.trashFolderNames).sorted()
        guard let index, !outcome.query.isEmpty else { return diagnosis }

        func count(_ query: SearchQuery, _ request: SearchRequest) async -> Int {
            guard let (criteria, scopes) = SearchEngine.criteria(for: query, request: request) else { return 0 }
            return await index.search(criteria, folderScope: scopes).total
        }
        if !request.includeHidden {
            var wider = request
            wider.includeHidden = true
            diagnosis.hiddenMatches = max(0, await count(outcome.query, wider) - outcome.total)
        }
        if request.scope != .everywhere {
            var wider = request
            wider.scope = .everywhere
            diagnosis.matchesElsewhere = max(0, await count(outcome.query, wider) - outcome.total)
        }
        if !outcome.query.filters.isEmpty && !outcome.query.groups.isEmpty {
            var plain = outcome.query
            plain.filters = []
            diagnosis.matchesWithoutFilters = await count(plain, request)
        }
        return diagnosis
    }

    // MARK: - Recents and saved searches

    func recordOpen(_ path: String) {
        frecency.record(path)
        frecency.save(to: frecencyFile)
    }

    func save(search query: String, named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !query.isEmpty else { return }
        savedSearches.removeAll { $0.name == name }
        savedSearches.append(SavedSearch(name: name, query: query))
        persistSaved()
    }

    func remove(_ saved: SavedSearch) {
        savedSearches.removeAll { $0.id == saved.id }
        persistSaved()
    }

    private func persistSaved() {
        if let data = try? JSONEncoder().encode(savedSearches) { defaults.set(data, forKey: Key.saved) }
    }
}
