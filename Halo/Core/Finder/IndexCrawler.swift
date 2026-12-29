import Foundation

// MARK: - IndexCrawler  (F-077)
//
// Walks folder trees on a few threads and hands back one batch per folder.
// A folder's batch is always delivered before any of its subfolders' batches.

struct ExclusionRules: Sendable, Equatable {
    /// Folders with these names are listed but not entered.
    var folderNames: Set<String> = []
    /// Full paths that are listed but not entered.
    var paths: Set<String> = []

    /// Huge generated folders (risk R-5), searchable on request from Settings.
    static let buildFolderNames: Set<String> = ["node_modules", "DerivedData", ".build"]
    /// Trashed files must leave the results.
    static let trashFolderNames: Set<String> = [".Trash", ".Trashes"]

    /// Reading these without Full Disk Access raises an "access data from
    /// other apps" prompt for every app.
    static func promptingPaths(home: String) -> Set<String> {
        [home + "/Library/Containers", home + "/Library/Group Containers"]
    }

    func isExcluded(name: String, path: String) -> Bool {
        folderNames.contains(name) || paths.contains(path)
    }
}

struct CrawlBatch: Sendable {
    let directory: Int32
    let path: String
    let entries: [DirectoryEntry]
    /// Ids given to the subfolders that will be crawled, by name.
    let subdirectories: [String: Int32]
    let error: DirectoryReadError?
}

final class IndexCrawler: @unchecked Sendable {

    struct Target: Sendable { let id: Int32; let path: String }

    private let condition = NSCondition()
    private var queue: [Target]
    private var busy = 0
    private var nextID: Int32
    private var cancelled = false
    private let rules: ExclusionRules
    private let devices: [Int32]
    private let room = DispatchSemaphore(value: 64)

    /// `firstFreeID` is the smallest folder id not yet in use.
    init(targets: [Target], firstFreeID: Int32, rules: ExclusionRules) {
        queue = targets
        nextID = firstFreeID
        self.rules = rules
        // Never wander onto another volume mounted inside a chosen folder.
        devices = targets.map { target in
            var info = stat()
            return stat(target.path, &info) == 0 ? Int32(info.st_dev) : -1
        }
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
        for _ in 0..<64 { room.signal() }
    }

    /// The reader of `batches` calls this once per batch taken.
    func consumed() { room.signal() }

    func batches(threads: Int) -> AsyncStream<CrawlBatch> {
        AsyncStream { continuation in
            let group = DispatchGroup()
            for _ in 0..<max(1, threads) {
                group.enter()
                let thread = Thread {
                    self.work { continuation.yield($0) }
                    group.leave()
                }
                thread.qualityOfService = .utility
                thread.start()
            }
            group.notify(queue: .global(qos: .utility)) { continuation.finish() }
            continuation.onTermination = { termination in
                if case .cancelled = termination { self.cancel() }
            }
        }
    }

    private func work(_ deliver: (CrawlBatch) -> Void) {
        BulkDirectoryReader.preventCloudDownloadsOnCurrentThread()
        let reader = BulkDirectoryReader()
        while true {
            condition.lock()
            while queue.isEmpty && busy > 0 && !cancelled { condition.wait() }
            if queue.isEmpty || cancelled {
                condition.broadcast()
                condition.unlock()
                return
            }
            let target = queue.removeLast()
            busy += 1
            condition.unlock()

            var entries: [DirectoryEntry] = []
            var failure: DirectoryReadError?
            switch reader.contents(of: target.path) {
            case .success(let list): entries = list
            case .failure(let error): failure = error
            }

            room.wait()
            condition.lock()
            var subdirectories: [String: Int32] = [:]
            var next: [Target] = []
            for entry in entries where entry.isDirectory {
                let path = target.path + "/" + entry.name
                if !devices.isEmpty && !devices.contains(entry.device) { continue }
                if rules.isExcluded(name: entry.name, path: path) { continue }
                subdirectories[entry.name] = nextID
                next.append(Target(id: nextID, path: path))
                nextID += 1
            }
            // Delivered before the children are queued, so parents arrive first.
            deliver(CrawlBatch(directory: target.id, path: target.path, entries: entries,
                               subdirectories: subdirectories, error: failure))
            queue.append(contentsOf: next)
            busy -= 1
            condition.broadcast()
            condition.unlock()
        }
    }
}
