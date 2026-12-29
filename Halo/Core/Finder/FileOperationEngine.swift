import Darwin
import Foundation

// MARK: - FileOperationEngine  (F-077 M5, spec §10.1)
//
// Rename, new folder, copy, move, duplicate, move to Trash, undo and redo.
// Nothing here deletes: what has to go is trashed, and a drive that refuses the
// Trash keeps its file. Permanent deletion lives in PermanentDelete.swift.
//
// Work runs one operation at a time on its own queue, so a long copy never
// occupies Swift's cooperative threads.

enum ConflictPolicy: Sendable {
    case keepBoth, replace, skip, stop
}

struct OperationResult: Sendable, Equatable {
    /// Where each item ended up.
    var done: [String] = []
    var skipped: [String] = []
    var failures: [FileOperationError] = []
    /// Half-made copies that could not be put in the Trash.
    var leftovers: [String] = []
    var cancelled = false
}

final class FileOperationEngine: @unchecked Sendable {

    typealias Trash = @Sendable (URL) throws -> URL
    /// Renames without overwriting; returns 0 or an errno.
    typealias Rename = @Sendable (String, String) -> Int32

    let journal: OperationJournal
    let home: String
    let queue = DispatchQueue(label: "com.halo.mac.fileoperations", qos: .userInitiated)
    private let trashing: Trash
    private let renaming: Rename

    init(journal: OperationJournal, home: String = NSHomeDirectory(),
         trash: @escaping Trash = FileOperationEngine.systemTrash,
         rename: @escaping Rename = FileOperationEngine.systemRename) {
        self.journal = journal
        self.home = home
        self.trashing = trash
        self.renaming = rename
    }

    static let systemTrash: Trash = { url in
        var resting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resting)
        guard let resting = resting as URL? else { throw CocoaError(.featureUnsupported) }
        return resting
    }

    static let systemRename: Rename = { from, to in
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return 0 }
        let code = errno
        // Only the letter case differs: the "existing" file is this one.
        if code == EEXIST, from.lowercased() == to.lowercased(),
           let a = FileStamp.info(from), let b = FileStamp.info(to), a.st_ino == b.st_ino {
            return Darwin.rename(from, to) == 0 ? 0 : errno
        }
        // Some network and FAT drives cannot promise not to overwrite.
        if code == ENOTSUP || code == EINVAL {
            if FileStamp.exists(to) { return EEXIST }
            return Darwin.rename(from, to) == 0 ? 0 : errno
        }
        return code
    }

    func perform<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    // MARK: - Commands

    func rename(_ path: String, to name: String) async -> OperationResult {
        await perform { [self] in
            single(.rename, path) {
                guard Self.isUsableName(name) else { throw FileOperationError.badName }
                try checkChangeable(path)
                let target = PathRules.join(PathRules.parent(path), name)
                if target == path { return (path, []) }
                try move(path, to: target)
                return (target, [step(from: path, to: target)])
            }
        }
    }

    func newFolder(in folder: String, name: String = "untitled folder") async -> OperationResult {
        await perform { [self] in
            single(.newFolder, folder) {
                guard Self.isUsableName(name) else { throw FileOperationError.badName }
                try checkWritable(folder)
                let target = freeName(name, in: folder, suffix: "")
                guard mkdir(target, 0o755) == 0 else { throw failure(target, errno) }
                return (target, [step(from: nil, to: target)])
            }
        }
    }

    func trash(_ paths: [String]) async -> OperationResult {
        await perform { [self] in
            batch(.trash, paths, control: OperationControl(), progress: nil) { path, _, _ in
                try checkChangeable(path)
                let resting = try moveToTrash(path)
                return (resting, [step(from: path, to: resting)])
            }
        }
    }

    func copy(_ paths: [String], into folder: String, conflict: ConflictPolicy,
              control: OperationControl = OperationControl(),
              progress: (@Sendable (OperationProgress) -> Void)? = nil) async -> OperationResult {
        await perform { [self] in
            batch(.copy, paths, control: control, progress: progress) { path, report, result in
                try transfer(path, into: folder, moving: false, conflict: conflict,
                             control: control, report: report, result: &result)
            }
        }
    }

    func move(_ paths: [String], into folder: String, conflict: ConflictPolicy,
              control: OperationControl = OperationControl(),
              progress: (@Sendable (OperationProgress) -> Void)? = nil) async -> OperationResult {
        await perform { [self] in
            batch(.move, paths, control: control, progress: progress) { path, report, result in
                try transfer(path, into: folder, moving: true, conflict: conflict,
                             control: control, report: report, result: &result)
            }
        }
    }

    func duplicate(_ paths: [String], control: OperationControl = OperationControl()) async -> OperationResult {
        await perform { [self] in
            batch(.duplicate, paths, control: control, progress: nil) { path, report, result in
                guard FileStamp.exists(path) else { throw FileOperationError.missing(PathRules.name(path)) }
                let folder = PathRules.parent(path)
                try checkWritable(folder)
                let target = freeName(PathRules.name(path), in: folder, suffix: " copy")
                let temporary = try copyAside(path, in: folder, control: control, report: report, result: &result)
                try place(temporary, at: target, result: &result)
                return (target, [step(from: nil, to: target)])
            }
        }
    }

    // MARK: - Undo and redo

    func undo() async -> Result<OperationRecord, FileOperationError> {
        await perform { [self] in
            guard var record = journal.lastUndoable else { return .failure(.failed("Undo", "Nothing to undo.")) }
            do {
                // Check everything first, so a changed file stops the whole undo.
                try check(record.steps.reversed().map { ($0.to, $0.from, $0.stamp) })
                for index in record.steps.indices.reversed() {
                    let step = record.steps[index]
                    if let from = step.from {
                        try move(step.to, to: from)
                    } else {
                        record.steps[index].parked = try moveToTrash(step.to)
                    }
                }
                journal.didUndo(record)
                return .success(record)
            } catch {
                journal.discard(record.id)
                return .failure(wrap(error, record.steps.first?.to ?? ""))
            }
        }
    }

    func redo() async -> Result<OperationRecord, FileOperationError> {
        await perform { [self] in
            guard var record = journal.lastRedoable else { return .failure(.failed("Redo", "Nothing to redo.")) }
            do {
                try check(record.steps.map { ($0.from ?? $0.parked ?? "", $0.to, $0.stamp) })
                for index in record.steps.indices {
                    let step = record.steps[index]
                    try move(step.from ?? step.parked ?? "", to: step.to)
                    record.steps[index].parked = nil
                }
                journal.didRedo(record)
                return .success(record)
            } catch {
                journal.discard(record.id)
                return .failure(wrap(error, record.steps.first?.to ?? ""))
            }
        }
    }

    /// Each move must find its file unchanged and its destination free, or
    /// freed by an earlier move. A nil destination means the Trash.
    private func check(_ moves: [(from: String, to: String?, stamp: FileStamp)]) throws {
        var freed: Set<String> = []
        var filled: Set<String> = []
        for move in moves {
            let name = PathRules.name(move.from)
            if !filled.contains(move.from) {
                guard let now = FileStamp.of(move.from), now.matches(move.stamp) else {
                    throw FileOperationError.changed(name)
                }
            }
            if let to = move.to {
                if FileStamp.exists(to) && !freed.contains(to) && to.lowercased() != move.from.lowercased() {
                    throw FileOperationError.exists(PathRules.name(to))
                }
                filled.insert(to)
                freed.remove(to)
            }
            freed.insert(move.from)
        }
    }

    // MARK: - Copy and move

    private func transfer(_ source: String, into folder: String, moving: Bool, conflict: ConflictPolicy,
                          control: OperationControl, report: (Int64) -> Void,
                          result: inout OperationResult) throws -> (String, [OperationStep]) {
        let name = PathRules.name(source)
        guard FileStamp.exists(source) else { throw FileOperationError.missing(name) }
        if moving { try checkChangeable(source) }
        try checkWritable(folder)
        if PathRules.isInside(PathRules.resolved(folder), PathRules.resolved(source)) {
            throw FileOperationError.insideItself(name)
        }

        var target = PathRules.join(folder, name)
        if moving && PathRules.resolved(target) == PathRules.resolved(source) { throw Skip() }

        var replacing = false
        if FileStamp.exists(target) {
            switch conflict {
            case .skip: throw Skip()
            case .stop: throw FileOperationError.exists(name)
            case .keepBoth: target = freeName(name, in: folder, suffix: "")
            case .replace:
                // Replacing a file with itself, or with its own contents.
                if PathRules.isInside(PathRules.resolved(source), PathRules.resolved(target)) {
                    throw FileOperationError.exists(name)
                }
                try checkChangeable(target)
                replacing = true
            }
        }

        var steps: [OperationStep] = []

        // Within one drive a move is a rename.
        if moving {
            var replaced: String?
            if replacing { replaced = try moveToTrash(target) }
            let code = renaming(source, target)
            if code == 0 {
                if let replaced { steps.append(step(from: target, to: replaced)) }
                steps.append(step(from: source, to: target))
                return (target, steps)
            }
            if let replaced { try move(replaced, to: target) }
            guard code == EXDEV else { throw failure(source, code) }
        }

        // Copy under a temporary name, so a half-made file never takes the real one.
        let temporary = try copyAside(source, in: folder, control: control, report: report, result: &result)
        // Across drives the original is about to be trashed: compare contents too.
        if !Self.same(source, temporary, contents: moving) {
            discard(temporary, result: &result)
            throw FileOperationError.verifyFailed(name)
        }
        var replaced: String?
        if replacing {
            do { replaced = try moveToTrash(target) } catch {
                discard(temporary, result: &result)
                throw error
            }
        }
        do { try place(temporary, at: target, result: &result) } catch {
            if let replaced { try move(replaced, to: target) }
            throw error
        }
        if let replaced { steps.append(step(from: target, to: replaced)) }
        steps.append(step(from: nil, to: target))

        if moving {
            do {
                let resting = try moveToTrash(source)
                steps.append(step(from: source, to: resting))
            } catch {
                // The copy stays and so does the original: nothing is lost.
                result.failures.append(.noTrash(name))
            }
        }
        return (target, steps)
    }

    private func copyAside(_ source: String, in folder: String, control: OperationControl,
                           report: (Int64) -> Void, result: inout OperationResult) throws -> String {
        let temporary = PathRules.join(folder, "\(PathRules.name(source).prefix(60)).halopartial-\(UUID().uuidString.prefix(8))")
        do {
            try withoutActuallyEscaping(report) { report in
                try Self.copyTree(source, to: temporary, control: control, report: report)
            }
        } catch {
            discard(temporary, result: &result)
            throw error
        }
        return temporary
    }

    private func place(_ temporary: String, at target: String, result: inout OperationResult) throws {
        do { try move(temporary, to: target) } catch {
            discard(temporary, result: &result)
            throw error
        }
    }

    /// Halo's own half-made copy goes to the Trash (SAFE-5).
    private func discard(_ path: String, result: inout OperationResult) {
        guard FileStamp.exists(path) else { return }
        if (try? trashing(URL(fileURLWithPath: path))) == nil { result.leftovers.append(path) }
    }

    private final class CopyContext {
        let control: OperationControl
        let report: (Int64) -> Void
        var finished: Int64 = 0
        var current: Int64 = 0
        var code: Int32 = 0

        init(control: OperationControl, report: @escaping (Int64) -> Void) {
            self.control = control
            self.report = report
        }
    }

    /// `copyfile` keeps dates, permissions, tags and other attributes, clones
    /// on APFS, and copies symlinks as links.
    private static func copyTree(_ source: String, to target: String, control: OperationControl,
                                 report: @escaping (Int64) -> Void) throws {
        guard control.proceed() else { throw FileOperationError.cancelled }
        let context = CopyContext(control: control, report: report)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }

        let callback: copyfile_callback_t = { what, stage, state, _, _, pointer in
            guard let pointer else { return COPYFILE_CONTINUE }
            let context = Unmanaged<CopyContext>.fromOpaque(pointer).takeUnretainedValue()
            // Carrying on after an error would leave a copy with files missing.
            if stage == COPYFILE_ERR || what == COPYFILE_RECURSE_ERROR {
                context.code = errno
                return COPYFILE_QUIT
            }
            guard context.control.proceed() else { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                context.current = Int64(copied)
                context.report(context.finished + context.current)
            } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH {
                context.finished += context.current
                context.current = 0
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())

        var flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_CLONE)
        if let info = FileStamp.info(source), info.st_mode & S_IFMT == S_IFDIR {
            flags |= copyfile_flags_t(COPYFILE_RECURSIVE)
        }
        let status = withExtendedLifetime(context) { copyfile(source, target, state, flags) }
        let code = context.code != 0 ? context.code : errno
        if control.isCancelled { throw FileOperationError.cancelled }
        if status != 0 || context.code != 0 {
            throw FileOperationError.failed(PathRules.name(source), String(cString: strerror(code)))
        }
    }

    /// Same names, types, sizes and link targets; with `contents`, same bytes.
    static func same(_ a: String, _ b: String, contents: Bool) -> Bool {
        guard let x = FileStamp.info(a), let y = FileStamp.info(b), x.st_mode & S_IFMT == y.st_mode & S_IFMT else {
            return false
        }
        let manager = FileManager.default
        switch x.st_mode & S_IFMT {
        case S_IFDIR:
            guard let left = try? manager.contentsOfDirectory(atPath: a),
                  let right = try? manager.contentsOfDirectory(atPath: b),
                  Set(left).subtracting([".DS_Store"]) == Set(right).subtracting([".DS_Store"]) else { return false }
            return left.filter { $0 != ".DS_Store" }.allSatisfy {
                same(PathRules.join(a, $0), PathRules.join(b, $0), contents: contents)
            }
        case S_IFLNK:
            return (try? manager.destinationOfSymbolicLink(atPath: a)) == (try? manager.destinationOfSymbolicLink(atPath: b))
        default:
            guard x.st_size == y.st_size else { return false }
            if !contents { return true }
            let first = FileDetails.sha256(of: URL(fileURLWithPath: a))
            return first != nil && first == FileDetails.sha256(of: URL(fileURLWithPath: b))
        }
    }

    // MARK: - Helpers

    private struct Skip: Error {}

    private func single(_ kind: OperationRecord.Kind, _ path: String,
                        _ body: () throws -> (String, [OperationStep])) -> OperationResult {
        var result = OperationResult()
        do {
            let (target, steps) = try body()
            result.done = [target]
            if !steps.isEmpty { journal.record(OperationRecord(kind: kind, steps: steps)) }
        } catch {
            result.failures = [wrap(error, path)]
        }
        return result
    }

    private func batch(_ kind: OperationRecord.Kind, _ paths: [String], control: OperationControl,
                       progress: (@Sendable (OperationProgress) -> Void)?,
                       _ body: (String, (Int64) -> Void, inout OperationResult) throws -> (String, [OperationStep])
    ) -> OperationResult {
        var result = OperationResult()
        var steps: [OperationStep] = []
        var status = OperationProgress(total: paths.count)
        if progress != nil { status.totalBytes = paths.reduce(0) { $0 + (FileStamp.of($1)?.bytes ?? 0) } }
        var bytesBefore: Int64 = 0

        for path in paths {
            guard control.proceed() else { result.cancelled = true; break }
            status.name = PathRules.name(path)
            status.bytes = bytesBefore
            progress?(status)
            let size = progress == nil ? 0 : FileStamp.of(path)?.bytes ?? 0
            do {
                let (target, made) = try body(path, { copied in
                    var now = status
                    now.bytes = bytesBefore + copied
                    progress?(now)
                }, &result)
                result.done.append(target)
                steps += made
            } catch is Skip {
                result.skipped.append(path)
            } catch FileOperationError.cancelled {
                result.cancelled = true
                break
            } catch {
                result.failures.append(wrap(error, path))
            }
            bytesBefore += size
            status.finished += 1
        }
        status.bytes = bytesBefore
        progress?(status)
        if !steps.isEmpty { journal.record(OperationRecord(kind: kind, steps: steps)) }
        return result
    }

    private func step(from: String?, to: String) -> OperationStep {
        OperationStep(from: from, to: to, stamp: FileStamp.of(to) ?? FileStamp())
    }

    private func move(_ from: String, to: String) throws {
        let code = renaming(from, to)
        if code == EEXIST || code == ENOTEMPTY { throw FileOperationError.exists(PathRules.name(to)) }
        if code != 0 { throw failure(from, code) }
    }

    private func moveToTrash(_ path: String) throws -> String {
        do { return try trashing(URL(fileURLWithPath: path)).path } catch {
            throw FileOperationError.noTrash(PathRules.name(path))
        }
    }

    private func checkChangeable(_ path: String) throws {
        guard FileStamp.exists(path) else { throw FileOperationError.missing(PathRules.name(path)) }
        if PathRules.isProtected(path, home: home) { throw FileOperationError.protected(PathRules.name(path)) }
    }

    private func checkWritable(_ folder: String) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            throw FileOperationError.missing(PathRules.name(folder))
        }
        if PathRules.isReadOnly(folder) { throw FileOperationError.protected(PathRules.name(folder)) }
    }

    static func isUsableName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
            && name.utf8.count <= 255
    }

    /// "report", "report 2", "report 3" (or "report copy", "report copy 2").
    private func freeName(_ name: String, in folder: String, suffix: String) -> String {
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var number = suffix.isEmpty ? 1 : 0
        while true {
            number += 1
            var next = stem + suffix + (number > 1 ? " \(number)" : "")
            if !ext.isEmpty { next += "." + ext }
            let path = PathRules.join(folder, next)
            // With no suffix the plain name is tried first.
            if suffix.isEmpty && number == 2 {
                let plain = PathRules.join(folder, name)
                if !FileStamp.exists(plain) { return plain }
            }
            if !FileStamp.exists(path) { return path }
        }
    }

    private func failure(_ path: String, _ code: Int32) -> FileOperationError {
        .failed(PathRules.name(path), String(cString: strerror(code)))
    }

    private func wrap(_ error: Error, _ path: String) -> FileOperationError {
        error as? FileOperationError ?? .failed(PathRules.name(path), error.localizedDescription)
    }
}
