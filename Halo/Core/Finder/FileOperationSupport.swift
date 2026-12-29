import Darwin
import Foundation

// MARK: - File operation support  (F-077 M5, spec §10.1)
//
// What the operation layer shares: which paths may never be changed, how Halo
// tells whether a file changed since it touched it, and the undo journal.

// MARK: Paths

enum PathRules {

    /// Read-only, contents included (SAFE-7).
    static let systemPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/", "/dev/",
                                 "/private/var/db/", "/private/etc/"]

    static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    static func name(_ path: String) -> String { (path as NSString).lastPathComponent }
    static func join(_ folder: String, _ name: String) -> String { (folder as NSString).appendingPathComponent(name) }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Symlinks in the parent chain are followed, the item itself is not, so a
    /// link into a protected folder cannot be used to reach it.
    static func resolved(_ path: String) -> String {
        let parent = parent(path)
        guard parent != path, let real = realpath(parent, nil) else { return path }
        defer { free(real) }
        return join(String(cString: real), name(path))
    }

    /// True when the item may never be renamed, moved, trashed or deleted.
    static func isProtected(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let real = resolved(path)
        let home = resolved(home)
        let parts = real.split(separator: "/")
        if parts.count < 2 { return true }                              // "/" and top-level folders
        if parts.count == 2 && (parts[0] == "Volumes" || parts[0] == "Users") { return true }
        let standard = ["Library", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music",
                        "Public", "Applications", ".Trash"]
        if real == home || standard.contains(where: { real == join(home, $0) }) { return true }
        return systemPrefixes.contains { real.hasPrefix($0) }
    }

    /// True when nothing may be written into this folder.
    static func isReadOnly(_ folder: String) -> Bool {
        let real = resolved(folder) + "/"
        return real == "//" || systemPrefixes.contains { real.hasPrefix($0) }
    }
}

// MARK: - FileStamp

/// Enough about a file or folder to notice that it changed (SAFE-8).
struct FileStamp: Codable, Equatable, Sendable {
    var inode: UInt64 = 0
    var items = 0
    var bytes: Int64 = 0
    /// Newest change to any file inside, in nanoseconds. Folder dates are left
    /// out: Finder rewrites `.DS_Store` just by looking.
    var newest: Int64 = 0
    /// True when another drive is mounted somewhere inside.
    var crossesVolumes = false

    static func info(_ path: String) -> stat? {
        var value = stat()
        return lstat(path, &value) == 0 ? value : nil
    }

    static func exists(_ path: String) -> Bool { info(path) != nil }

    /// Nil when there is nothing at the path. Symlinks are never followed.
    static func of(_ path: String) -> FileStamp? {
        guard let root = info(path) else { return nil }
        var stamp = FileStamp(inode: UInt64(root.st_ino))
        stamp.add(path, root, device: root.st_dev)
        return stamp
    }

    private mutating func add(_ path: String, _ value: stat, device: dev_t) {
        if value.st_dev != device { crossesVolumes = true; return }
        guard value.st_mode & S_IFMT == S_IFDIR else {
            items += 1
            bytes += Int64(value.st_size)
            newest = max(newest, Int64(value.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(value.st_mtimespec.tv_nsec))
            return
        }
        for child in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] where child != ".DS_Store" {
            let next = PathRules.join(path, child)
            if let childInfo = Self.info(next) { add(next, childInfo, device: device) }
        }
    }

    /// The same file with the same contents, wherever it now is.
    func matches(_ other: FileStamp) -> Bool {
        inode == other.inode && items == other.items && bytes == other.bytes && newest == other.newest
    }
}

// MARK: - Errors

enum FileOperationError: Error, LocalizedError, Equatable {
    case protected(String)
    case missing(String)
    case exists(String)
    case badName
    case insideItself(String)
    case noTrash(String)
    case changed(String)
    case verifyFailed(String)
    case cancelled
    case failed(String, String)

    var errorDescription: String? {
        switch self {
        case .protected(let name): return "“\(name)” is a system or main folder and cannot be changed."
        case .missing(let name): return "“\(name)” is no longer there."
        case .exists(let name): return "Something named “\(name)” is already there."
        case .badName: return "That is not a usable file name."
        case .insideItself(let name): return "“\(name)” cannot be put inside itself."
        case .noTrash(let name): return "“\(name)” was left in place: the Trash did not accept it."
        case .changed(let name): return "“\(name)” changed since, so nothing was undone."
        case .verifyFailed(let name): return "The copy of “\(name)” did not match. The original is untouched."
        case .cancelled: return "Cancelled."
        case .failed(let name, let why): return "“\(name)”: \(why)"
        }
    }
}

// MARK: - Control and progress

/// Pause and cancel for one running operation.
final class OperationControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancelled = false
    private var paused = false

    func cancel() { set { cancelled = true } }
    func pause() { set { paused = true } }
    func resume() { set { paused = false } }

    var isCancelled: Bool {
        condition.lock(); defer { condition.unlock() }
        return cancelled
    }

    private func set(_ change: () -> Void) {
        condition.lock()
        change()
        condition.broadcast()
        condition.unlock()
    }

    /// Waits while paused. False once cancelled.
    func proceed() -> Bool {
        condition.lock(); defer { condition.unlock() }
        while paused && !cancelled { condition.wait() }
        return !cancelled
    }
}

struct OperationProgress: Sendable, Equatable {
    var finished = 0
    var total = 0
    var bytes: Int64 = 0
    var totalBytes: Int64 = 0
    var name = ""
}

// MARK: - Journal

struct OperationStep: Codable, Equatable, Sendable {
    /// Where the item was before. Nil when Halo created it.
    var from: String?
    var to: String
    var stamp: FileStamp
    /// Where an undone creation is waiting in the Trash, for redo.
    var parked: String?
}

struct OperationRecord: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case rename, move, copy, duplicate, newFolder, trash }

    var id = UUID()
    var date = Date()
    var kind: Kind
    var steps: [OperationStep]
}

/// The undo and redo stacks, kept across launches. Permanent deletes are not
/// recorded: there is nothing to undo.
final class OperationJournal: @unchecked Sendable {

    static let limit = 100

    private struct Stored: Codable {
        var undo: [OperationRecord] = []
        var redo: [OperationRecord] = []
    }

    private let lock = NSLock()
    private let file: URL?
    private var stored = Stored()

    /// A nil file keeps the journal in memory only.
    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let value = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = value
        }
    }

    var lastUndoable: OperationRecord? { lock.withLock { stored.undo.last } }
    var lastRedoable: OperationRecord? { lock.withLock { stored.redo.last } }

    func record(_ record: OperationRecord) {
        change {
            $0.undo.append(record)
            $0.redo = []
            if $0.undo.count > Self.limit { $0.undo.removeFirst($0.undo.count - Self.limit) }
        }
    }

    func didUndo(_ record: OperationRecord) {
        change { $0.undo.removeAll { $0.id == record.id }; $0.redo.append(record) }
    }

    func didRedo(_ record: OperationRecord) {
        change { $0.redo.removeAll { $0.id == record.id }; $0.undo.append(record) }
    }

    /// Drops a record that can no longer be replayed.
    func discard(_ id: UUID) {
        change { $0.undo.removeAll { $0.id == id }; $0.redo.removeAll { $0.id == id } }
    }

    func clear() { change { $0 = Stored() } }

    private func change(_ body: (inout Stored) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&stored)
        guard let file, let data = try? JSONEncoder().encode(stored) else { return }
        // It holds file paths, so only the owner may read it.
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
