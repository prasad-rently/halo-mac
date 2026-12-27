import Foundation

// MARK: - FileIndex  (F-077)
//
// The name index of the chosen places: scans them, keeps them current from
// change notifications, and answers name searches. Reads folder listings only;
// it never changes a user file.

/// One result, rebuilt from the index.
struct IndexedItem: Identifiable, Sendable, Equatable {
    var id: Int32
    var path: String
    var name: String
    var size: Int64
    var modified: Date
    var created: Date
    var isDirectory: Bool
    var isHidden: Bool
    var isCloudOnly: Bool

    var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }
    var parentPath: String { (path as NSString).deletingLastPathComponent }
}

struct FileIndexSummary: Sendable, Equatable {
    var files = 0
    /// Folders that could not be listed for lack of permission.
    var unreadableFolders = 0
    var roots: [String] = []
    var offlineRoots: [String] = []
    /// False until a scan of every root has finished once.
    var complete = false
}

actor FileIndex {

    private let database: FileIndexDatabase
    private var names = NameIndex()
    private var folders: [Int32: StoredFolder] = [:]
    private var children: [Int32: [Int32]] = [:]
    private var hiddenFolders: Set<Int32> = []
    private var offlineFolders: Set<Int32> = []
    private var nextFolderID: Int32 = 1
    private var rules = ExclusionRules()
    private var unreadable = 0
    private var complete = false
    private var lastWrite: Task<Void, Never>?

    init(folder: URL) throws {
        database = try FileIndexDatabase(folder: folder)
    }

    // MARK: - Loading

    /// Reads the persisted index into memory. Returns false when there is
    /// nothing usable and a scan is needed.
    @discardableResult
    func load(rules: ExclusionRules) throws -> Bool {
        self.rules = rules
        resetMemory()
        for folder in try database.allFolders() { remember(folder) }
        names.reserve(database.fileCount())
        try database.forEachFile { names.append($0) }
        complete = database.meta("complete") == "1"
        refreshOfflineRoots()
        return complete
    }

    private func resetMemory() {
        names = NameIndex()
        folders = [:]
        children = [:]
        hiddenFolders = []
        offlineFolders = []
        nextFolderID = 1
        unreadable = 0
        complete = false
    }

    // MARK: - Scanning

    /// Forgets what is indexed and scans `roots`. Folders already scanned are
    /// searchable while the rest is still running.
    func rebuild(roots: [String], rules: ExclusionRules, threads: Int,
                 progress: (@Sendable (Int) -> Void)? = nil) async {
        await exclusively {
            self.rules = rules
            try? self.database.clear()
            self.resetMemory()

            var targets: [IndexCrawler.Target] = []
            for root in Self.outermost(roots.map(Self.canonical)) {
                let folder = StoredFolder(id: self.nextFolderID, parent: 0, name: root, hidden: false)
                try? self.database.insert(folder)
                self.remember(folder)
                targets.append(IndexCrawler.Target(id: folder.id, path: root))
            }
            await self.crawl(targets, threads: threads, progress: progress)
            if !Task.isCancelled {
                self.complete = true
                try? self.database.setMeta("complete", "1")
            }
        }
    }

    private func crawl(_ targets: [IndexCrawler.Target], threads: Int,
                       progress: (@Sendable (Int) -> Void)?) async {
        guard !targets.isEmpty else { return }
        let crawler = IndexCrawler(targets: targets, firstFreeID: nextFolderID, rules: rules)
        var pending: [CrawlBatch] = []
        var pendingEntries = 0
        for await batch in crawler.batches(threads: threads) {
            crawler.consumed()
            pending.append(batch)
            pendingEntries += batch.entries.count
            if pendingEntries >= 5_000 {
                ingest(pending)
                pending = []
                pendingEntries = 0
                progress?(names.count)
                await Task.yield()  // let a waiting search in
            }
            if Task.isCancelled { crawler.cancel(); break }
        }
        ingest(pending)
        progress?(names.count)
    }

    private func ingest(_ batches: [CrawlBatch]) {
        guard !batches.isEmpty else { return }
        try? database.transaction {
            for batch in batches {
                if batch.error == .noAccess { unreadable += 1 }
                for entry in batch.entries {
                    try add(entry, to: batch.directory)
                    if let id = batch.subdirectories[entry.name] {
                        let folder = StoredFolder(id: id, parent: batch.directory,
                                                  name: entry.name, hidden: entry.isHidden)
                        try database.insert(folder)
                        remember(folder)
                    }
                }
            }
        }
    }

    private func add(_ entry: DirectoryEntry, to folder: Int32) throws {
        var row = IndexRow(id: 0, directory: folder, name: entry.name, size: entry.size,
                           modified: entry.modified, created: entry.created, flags: Self.flags(entry))
        row.id = try database.insertFile(folder: folder, name: row.name, size: row.size,
                                         modified: row.modified, created: row.created, flags: row.flags)
        names.append(row)
    }

    private static func flags(_ entry: DirectoryEntry) -> IndexFlags {
        var flags: IndexFlags = []
        if entry.isDirectory { flags.insert(.directory) }
        if entry.isHidden { flags.insert(.hidden) }
        if entry.isDataless { flags.insert(.cloudOnly) }
        if entry.isSymlink { flags.insert(.symlink) }
        return flags
    }

    private func remember(_ folder: StoredFolder) {
        folders[folder.id] = folder
        if folder.parent != 0 { children[folder.parent, default: []].append(folder.id) }
        // Parents are always remembered before their children.
        if folder.hidden || hiddenFolders.contains(folder.parent) { hiddenFolders.insert(folder.id) }
        nextFolderID = max(nextFolderID, folder.id + 1)
    }

    // MARK: - Changes

    /// Brings changed folders up to date. `recursive` when the system says
    /// changes below a folder were dropped or merged.
    func apply(changes: [(path: String, recursive: Bool)], threads: Int = 2) async {
        await exclusively {
            var targets: [IndexCrawler.Target] = []
            var seen: Set<String> = []
            for change in changes where seen.insert(change.path + (change.recursive ? "*" : "")).inserted {
                guard let folder = self.nearestKnownFolder(change.path) else { continue }
                // A folder found earlier in this batch is crawled below; listing
                // it here as well would index its contents twice.
                if targets.contains(where: { $0.id == folder.id }) { continue }
                try? self.database.transaction {
                    try self.reconcile(folder.id, path: folder.path,
                                       recursive: change.recursive, newFolders: &targets)
                }
                await Task.yield()
            }
            await self.crawl(targets, threads: threads, progress: nil)
            if self.names.needsCompaction { self.compact() }
        }
    }

    /// The indexed folder for `path`, or its closest indexed ancestor.
    private func nearestKnownFolder(_ path: String) -> (id: Int32, path: String)? {
        var path = path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard let root = folders.values.first(where: {
            $0.parent == 0 && (path == $0.name || path.hasPrefix($0.name + "/"))
        }) else { return nil }
        var id = root.id
        var found = root.name
        for part in path.dropFirst(root.name.count).split(separator: "/") {
            guard let next = child(of: id, named: String(part)) else { break }
            id = next
            found += "/" + part
        }
        return (id, found)
    }

    private func child(of folder: Int32, named name: String) -> Int32? {
        children[folder]?.first { folders[$0]?.name == name }
    }

    private func reconcile(_ folder: Int32, path: String, recursive: Bool,
                           newFolders: inout [IndexCrawler.Target]) throws {
        let entries: [DirectoryEntry]
        switch BulkDirectoryReader().contents(of: path) {
        case .success(let list): entries = list
        case .failure(.notFound):
            // A missing root is a disconnected drive: keep it, hide it.
            if folders[folder]?.parent == 0 { refreshOfflineRoots() }
            return
        case .failure: return  // unreadable now says nothing about what is there
        }

        var existing: [String: IndexRow] = [:]
        for row in try database.files(in: folder) { existing[row.name] = row }
        var subfolders: [String: Int32] = [:]
        for id in children[folder] ?? [] { if let info = folders[id] { subfolders[info.name] = id } }

        for entry in entries {
            let flags = Self.flags(entry)
            let old = existing.removeValue(forKey: entry.name)
            let wasFolder = old?.flags.contains(.directory) ?? false
            if let old, wasFolder == entry.isDirectory, old.size == entry.size,
               old.modified == entry.modified, old.flags == flags {
                // unchanged
            } else {
                if let old { try drop(old) }
                if wasFolder && !entry.isDirectory, let child = subfolders[entry.name] {
                    try removeSubtree(child)
                }
                try add(entry, to: folder)
            }
            let childPath = path + "/" + entry.name
            if entry.isDirectory && subfolders[entry.name] == nil
                && !rules.isExcluded(name: entry.name, path: childPath) {
                let child = StoredFolder(id: nextFolderID, parent: folder, name: entry.name, hidden: entry.isHidden)
                try database.insert(child)
                remember(child)
                newFolders.append(IndexCrawler.Target(id: child.id, path: childPath))
            } else if recursive, entry.isDirectory, let child = subfolders[entry.name] {
                try reconcile(child, path: childPath, recursive: true, newFolders: &newFolders)
            }
        }

        for row in existing.values {
            try drop(row)
            if row.flags.contains(.directory), let child = subfolders[row.name] {
                try removeSubtree(child)
            }
        }
    }

    private func drop(_ row: IndexRow) throws {
        try database.deleteFile(id: row.id)
        names.remove(id: row.id)
    }

    private func removeSubtree(_ folder: Int32) throws {
        var stack = [folder]
        if let info = folders[folder] { children[info.parent]?.removeAll { $0 == folder } }
        while let id = stack.popLast() {
            stack.append(contentsOf: children[id] ?? [])
            for row in try database.files(in: id) { names.remove(id: row.id) }
            try database.deleteFolder(id: id)
            children[id] = nil
            folders[id] = nil
            hiddenFolders.remove(id)
        }
    }

    private func compact() {
        var fresh = NameIndex()
        fresh.reserve(names.count)
        guard (try? database.forEachFile({ fresh.append($0) })) != nil else { return }
        names = fresh
    }

    /// Writes must not interleave: each waits for the one before it.
    private func exclusively(_ operation: @escaping () async -> Void) async {
        let previous = lastWrite
        let task = Task {
            await previous?.value
            await operation()
        }
        lastWrite = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    // MARK: - Volumes

    func refreshOfflineRoots() {
        offlineFolders = []
        for root in folders.values where root.parent == 0 {
            var isDirectory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: root.name, isDirectory: &isDirectory) || !isDirectory.boolValue {
                offlineFolders.formUnion(subtree(of: root.id))
            }
        }
    }

    private func subtree(of folder: Int32) -> Set<Int32> {
        var result: Set<Int32> = []
        var stack = [folder]
        while let id = stack.popLast() {
            guard result.insert(id).inserted else { continue }
            stack.append(contentsOf: children[id] ?? [])
        }
        return result
    }

    // MARK: - Search

    struct Results: Sendable {
        var total = 0
        var hits: [(item: IndexedItem, match: NameMatch)] = []
    }

    /// `folderScope` limits results to folders matching a name ("Downloads")
    /// or a path ("/Users/me/Projects").
    func search(_ criteria: NameIndex.Criteria, folderScope: [String] = []) -> Results {
        var criteria = criteria
        criteria.hiddenDirectories = hiddenFolders
        criteria.offlineDirectories = offlineFolders
        for scope in folderScope {
            let inScope = directories(matching: scope)
            criteria.allowedDirectories = criteria.allowedDirectories.map { $0.intersection(inScope) } ?? inScope
        }
        var found = names.search(criteria)
        // Only look for typos when the plain search found little.
        if found.total < 5 && !criteria.groups.isEmpty && !criteria.allowTypo {
            criteria.allowTypo = true
            found = names.search(criteria)
        }
        let hits = found.best.compactMap { match in item(match.id).map { ($0, match) } }
        return Results(total: found.total, hits: hits)
    }

    private func directories(matching scope: String) -> Set<Int32> {
        let expanded = (scope as NSString).expandingTildeInPath
        var result: Set<Int32> = []
        if expanded.hasPrefix("/") {
            if let folder = nearestKnownFolder(expanded), folder.path == expanded { result = subtree(of: folder.id) }
            return result
        }
        let wanted = NameIndex.fold(scope)
        for folder in folders.values {
            let name = folder.parent == 0 ? (folder.name as NSString).lastPathComponent : folder.name
            if NameIndex.fold(name) == wanted { result.formUnion(subtree(of: folder.id)) }
        }
        return result
    }

    func item(_ id: Int32) -> IndexedItem? {
        guard let row = database.file(id: id) else { return nil }
        return IndexedItem(id: row.id, path: path(of: row.directory) + "/" + row.name, name: row.name,
                           size: row.size, modified: Date(timeIntervalSince1970: TimeInterval(row.modified)),
                           created: Date(timeIntervalSince1970: TimeInterval(row.created)),
                           isDirectory: row.flags.contains(.directory), isHidden: row.flags.contains(.hidden),
                           isCloudOnly: row.flags.contains(.cloudOnly))
    }

    private func path(of folder: Int32) -> String {
        var parts: [String] = []
        var id = folder
        while let info = folders[id] {
            parts.append(info.name)
            id = info.parent
        }
        return parts.reversed().joined(separator: "/")
    }

    // MARK: - State

    func summary() -> FileIndexSummary {
        let roots = folders.values.filter { $0.parent == 0 }
        return FileIndexSummary(files: names.count, unreadableFolders: unreadable,
                                roots: roots.map(\.name).sorted(),
                                offlineRoots: roots.filter { offlineFolders.contains($0.id) }.map(\.name).sorted(),
                                complete: complete)
    }

    /// The change-notification position reached, for resuming after a restart.
    func eventID() -> UInt64? { database.meta("eventID").flatMap(UInt64.init) }
    func setEventID(_ id: UInt64) { try? database.setMeta("eventID", String(id)) }

    /// "Forget index": empties the tables and memory.
    func forget() async {
        await exclusively {
            try? self.database.clear()
            self.resetMemory()
        }
    }

    /// The path with symlinks resolved, which is what change notifications use.
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Drops roots that lie inside another root, so nothing is indexed twice.
    static func outermost(_ roots: [String]) -> [String] {
        var clean = roots.map { path -> String in
            var p = path
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            return p
        }
        clean.sort { $0.count < $1.count }
        var result: [String] = []
        for root in clean where !result.contains(where: { root == $0 || root.hasPrefix($0 + "/") }) {
            result.append(root)
        }
        return result
    }
}
