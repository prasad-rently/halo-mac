import CoreServices
import Foundation

// MARK: - IndexWatcher  (F-077)
//
// FSEvents at folder level. Events can be merged or dropped; the system says
// so, and the folder below is then rescanned.

final class IndexWatcher: @unchecked Sendable {

    struct Change: Sendable { let path: String; let recursive: Bool }

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.halo.mac.finder.watcher", qos: .utility)
    private let handler: @Sendable ([Change], UInt64) -> Void

    init(handler: @escaping @Sendable ([Change], UInt64) -> Void) {
        self.handler = handler
    }

    deinit { stop() }

    static func currentEventID() -> UInt64 { FSEventsGetCurrentEventId() }

    /// Delivers changes under `roots` since `since`, including ones made while
    /// Halo was not running.
    func start(roots: [String], since: UInt64?) {
        stop()
        guard !roots.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let watcher = Unmanaged<IndexWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            var changes: [Change] = []
            var last: UInt64 = 0
            for i in 0..<min(count, list.count) {
                let flag = Int(flags[i])
                if flag & kFSEventStreamEventFlagHistoryDone != 0 { continue }
                let deep = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                    | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
                changes.append(Change(path: list[i], recursive: flag & deep != 0))
                last = max(last, ids[i])
            }
            if !changes.isEmpty { watcher.handler(changes, last) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard let created = FSEventStreamCreate(
            nil, callback, &context, roots as CFArray,
            since ?? UInt64(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return }
        stream = created
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
