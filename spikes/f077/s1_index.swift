// F-077 spike S1: getattrlistbulk scan + SQLite name search.
// Prints aggregate numbers only. Never prints a file name or path.
//
//   xcrun swiftc -O s1_index.swift -o s1 -lsqlite3
//   ./s1 scan  <root> <dbPath> <threads>     scan a tree and build the index
//   ./s1 synth <count> <dbPath>              build an index of made-up names
//   ./s1 bench <dbPath>                      query latency
//   ./s1 foundation <root>                   FileManager enumerator, for comparison
import Darwin
import Foundation
import SQLite3

// MARK: - Helpers

func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return Double(info.phys_footprint) / 1_048_576
}

func pct(_ xs: [Double], _ p: Double) -> Double {
    let s = xs.sorted()
    return s.isEmpty ? 0 : s[min(s.count - 1, Int((Double(s.count) * p).rounded(.up)) - 1)]
}

// MARK: - Scanner

struct Entry {
    var name: String
    var type: UInt32  // fsobj_type_t
    var dev: Int32
    var btime: Int64
    var mtime: Int64
    var flags: UInt32
    var inode: UInt64
    var size: Int64
}

let VREG: UInt32 = 1, VDIR: UInt32 = 2

func listDirectory(fd: Int32, buffer: UnsafeMutableRawPointer, bufferSize: Int,
                   into out: inout [Entry]) -> Int32 {
    var attrs = attrlist()
    attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    attrs.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
        | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE)
        | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME)
        | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID)
        | attrgroup_t(ATTR_CMN_ERROR)
    attrs.fileattr = attrgroup_t(ATTR_FILE_TOTALSIZE)

    while true {
        let n = getattrlistbulk(fd, &attrs, buffer, bufferSize, 0)
        if n == 0 { return 0 }
        if n < 0 { return errno }
        var entry = buffer
        for _ in 0..<n {
            let length = entry.loadUnaligned(as: UInt32.self)
            var p = entry + 4
            let returned = p.loadUnaligned(as: attribute_set_t.self)
            p += MemoryLayout<attribute_set_t>.size
            var e = Entry(name: "", type: 0, dev: 0, btime: 0, mtime: 0, flags: 0, inode: 0, size: 0)
            func has(_ bit: Int32) -> Bool { returned.commonattr & attrgroup_t(bitPattern: bit) != 0 }
            if has(ATTR_CMN_ERROR) { p += 4 }
            if has(ATTR_CMN_NAME) {
                let ref = p.loadUnaligned(as: attrreference_t.self)
                e.name = String(cString: (p + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                p += MemoryLayout<attrreference_t>.size
            }
            if has(ATTR_CMN_DEVID) { e.dev = p.loadUnaligned(as: Int32.self); p += 4 }
            if has(ATTR_CMN_OBJTYPE) { e.type = p.loadUnaligned(as: UInt32.self); p += 4 }
            if has(ATTR_CMN_CRTIME) { e.btime = Int64(p.loadUnaligned(as: timespec.self).tv_sec); p += 16 }
            if has(ATTR_CMN_MODTIME) { e.mtime = Int64(p.loadUnaligned(as: timespec.self).tv_sec); p += 16 }
            if has(ATTR_CMN_FLAGS) { e.flags = p.loadUnaligned(as: UInt32.self); p += 4 }
            if has(ATTR_CMN_FILEID) { e.inode = p.loadUnaligned(as: UInt64.self); p += 8 }
            if returned.fileattr & attrgroup_t(ATTR_FILE_TOTALSIZE) != 0 {
                e.size = p.loadUnaligned(as: Int64.self)
            }
            if !e.name.isEmpty { out.append(e) }
            entry += Int(length)
        }
    }
}

/// Folders that raise an "access data from other apps" prompt. Skipped so the
/// spike never asks the user for a permission.
let promptingSubpaths = ["Library/Containers", "Library/Group Containers"]

final class Crawler {
    struct Dir { let path: String; let id: Int64 }
    let lock = NSCondition()
    var queue: [Dir] = []
    var busy = 0
    var nextDirID: Int64 = 1
    var errors: [Int32: Int] = [:]
    var skippedMounts = 0, skippedPrompting = 0, dataless = 0
    var files = 0, dirs = 0
    var rootDev: Int32 = 0
    var skip: Set<String> = []
    /// (parentDirID, entry, ownDirID or 0)
    var sink: (([(Int64, Entry)], [(Int64, Int64, String)]) -> Void)!

    func run(root: String, threads: Int) {
        var st = stat()
        stat(root, &st)
        rootDev = st.st_dev
        skip = Set(promptingSubpaths.map { root + "/" + $0 })
        queue = [Dir(path: root, id: 1)]
        nextDirID = 2
        let group = DispatchGroup()
        for _ in 0..<threads {
            group.enter()
            let t = Thread { self.worker(); group.leave() }
            t.qualityOfService = .utility
            t.start()
        }
        group.wait()
    }

    private func worker() {
        // Listing a cloud-only folder must not download it.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                       IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        let size = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var entries: [Entry] = []
        while true {
            lock.lock()
            while queue.isEmpty && busy > 0 { lock.wait() }
            if queue.isEmpty { lock.broadcast(); lock.unlock(); return }
            let dir = queue.removeLast()
            busy += 1
            lock.unlock()

            entries.removeAll(keepingCapacity: true)
            var err: Int32 = 0
            let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if fd < 0 { err = errno } else {
                err = listDirectory(fd: fd, buffer: buffer, bufferSize: size, into: &entries)
                close(fd)
            }

            lock.lock()
            if err != 0 { errors[err, default: 0] += 1 }
            var rows: [(Int64, Entry)] = []
            var newDirs: [(Int64, Int64, String)] = []
            for e in entries {
                rows.append((dir.id, e))
                if e.flags & UInt32(SF_DATALESS) != 0 { dataless += 1 }
                if e.type == VDIR {
                    dirs += 1
                    let path = dir.path + "/" + e.name
                    if e.dev != rootDev { skippedMounts += 1; continue }
                    if skip.contains(path) { skippedPrompting += 1; continue }
                    newDirs.append((nextDirID, dir.id, e.name))
                    queue.append(Dir(path: path, id: nextDirID))
                    nextDirID += 1
                } else {
                    files += 1
                }
            }
            sink(rows, newDirs)
            busy -= 1
            lock.broadcast()
            lock.unlock()
        }
    }
}

// MARK: - Store

let TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class DB {
    var h: OpaquePointer?
    init(_ path: String) {
        guard sqlite3_open(path, &h) == SQLITE_OK else { fatalError("open") }
        chmod(path, 0o600)
    }
    deinit { sqlite3_close(h) }
    func exec(_ sql: String) {
        if sqlite3_exec(h, sql, nil, nil, nil) != SQLITE_OK { fatalError(String(cString: sqlite3_errmsg(h))) }
    }
    func prepare(_ sql: String) -> OpaquePointer {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &s, nil) == SQLITE_OK else { fatalError(String(cString: sqlite3_errmsg(h))) }
        return s!
    }
    func createSchema() {
        exec("PRAGMA page_size=4096; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        exec("""
        CREATE TABLE dirs(id INTEGER PRIMARY KEY, parent INTEGER NOT NULL, name TEXT NOT NULL);
        CREATE TABLE files(id INTEGER PRIMARY KEY, dir INTEGER NOT NULL, name TEXT NOT NULL,
            size INTEGER NOT NULL, mtime INTEGER NOT NULL, btime INTEGER NOT NULL,
            flags INTEGER NOT NULL, inode INTEGER NOT NULL, isdir INTEGER NOT NULL);
        """)
    }
    var sizeMB: Double {
        let s = prepare("SELECT page_count*page_size FROM pragma_page_count(), pragma_page_size();")
        defer { sqlite3_finalize(s) }
        sqlite3_step(s)
        return Double(sqlite3_column_int64(s, 0)) / 1_048_576
    }
    func scalar(_ sql: String) -> Int64 {
        let s = prepare(sql)
        defer { sqlite3_finalize(s) }
        sqlite3_step(s)
        return sqlite3_column_int64(s, 0)
    }
}

final class Writer {
    let db: DB
    let file: OpaquePointer, dir: OpaquePointer
    var pending = 0
    init(_ db: DB) {
        self.db = db
        file = db.prepare("INSERT INTO files(dir,name,size,mtime,btime,flags,inode,isdir) VALUES(?,?,?,?,?,?,?,?)")
        dir = db.prepare("INSERT INTO dirs(id,parent,name) VALUES(?,?,?)")
        db.exec("BEGIN")
    }
    func add(_ parent: Int64, _ e: Entry) {
        sqlite3_bind_int64(file, 1, parent)
        sqlite3_bind_text(file, 2, e.name, -1, TRANSIENT)
        sqlite3_bind_int64(file, 3, e.size)
        sqlite3_bind_int64(file, 4, e.mtime)
        sqlite3_bind_int64(file, 5, e.btime)
        sqlite3_bind_int64(file, 6, Int64(e.flags))
        sqlite3_bind_int64(file, 7, Int64(bitPattern: e.inode))
        sqlite3_bind_int(file, 8, e.type == VDIR ? 1 : 0)
        sqlite3_step(file); sqlite3_reset(file)
        pending += 1
        // Commit in batches so scanned folders are searchable during the first scan.
        if pending >= 20_000 { db.exec("COMMIT; BEGIN"); pending = 0 }
    }
    func addDir(_ id: Int64, _ parent: Int64, _ name: String) {
        sqlite3_bind_int64(dir, 1, id)
        sqlite3_bind_int64(dir, 2, parent)
        sqlite3_bind_text(dir, 3, name, -1, TRANSIENT)
        sqlite3_step(dir); sqlite3_reset(dir)
    }
    func finish() {
        db.exec("COMMIT")
        sqlite3_finalize(file); sqlite3_finalize(dir)
    }
}

func buildFTS(_ db: DB, detail: String) {
    let before = db.sizeMB
    let t = now()
    db.exec("CREATE VIRTUAL TABLE names USING fts5(name, content='files', content_rowid='id', tokenize='trigram', detail=\(detail));")
    db.exec("INSERT INTO names(names) VALUES('rebuild');")
    print(String(format: "fts5 trigram detail=%@: build %.1f s, +%.0f MB", detail, now() - t, db.sizeMB - before))
}

func finishIndex(_ db: DB) {
    print(String(format: "tables only: %.0f MB", db.sizeMB))
    buildFTS(db, detail: "full")
    print(String(format: "with detail=full: %.0f MB", db.sizeMB))
    db.exec("DROP TABLE names; VACUUM;")
    buildFTS(db, detail: "none")
    db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
    print(String(format: "index total (detail=none): %.0f MB", db.sizeMB))
}

// MARK: - In-memory name table (for substring + fuzzy without SQLite)

struct NameTable {
    var bytes: [UInt8] = []
    var offsets: [Int] = [0]
    var ids: [Int64] = []
    var count: Int { ids.count }

    static func load(_ db: DB) -> NameTable {
        var t = NameTable()
        let n = Int(db.scalar("SELECT count(*) FROM files"))
        t.ids.reserveCapacity(n); t.offsets.reserveCapacity(n + 1); t.bytes.reserveCapacity(n * 24)
        let s = db.prepare("SELECT id, name FROM files")
        defer { sqlite3_finalize(s) }
        while sqlite3_step(s) == SQLITE_ROW {
            t.ids.append(sqlite3_column_int64(s, 0))
            let p = sqlite3_column_text(s, 1)!
            for i in 0..<Int(sqlite3_column_bytes(s, 1)) {
                let c = p[i]
                t.bytes.append(c >= 65 && c <= 90 ? c + 32 : c)  // ASCII fold only
            }
            t.offsets.append(t.bytes.count)
        }
        return t
    }

    enum Mode { case substring, fuzzy }

    /// Top 50 by (match quality, shorter name), across all cores.
    func search(_ needle: [UInt8], _ mode: Mode) -> (hits: Int, top: [Int64]) {
        let slices = ProcessInfo.processInfo.activeProcessorCount
        var partial = [[(Int, Int64)]](repeating: [], count: slices)
        var counts = [Int](repeating: 0, count: slices)
        let per = (count + slices - 1) / slices
        partial.withUnsafeMutableBufferPointer { out in
            counts.withUnsafeMutableBufferPointer { cnt in
                bytes.withUnsafeBufferPointer { hay in
                    DispatchQueue.concurrentPerform(iterations: slices) { s in
                        var local: [(Int, Int64)] = []
                        var hits = 0
                        needle.withUnsafeBufferPointer { nd in
                            for i in (s * per)..<min(count, (s + 1) * per) {
                                let start = offsets[i], len = offsets[i + 1] - start
                                if len < nd.count { continue }
                                let base = hay.baseAddress! + start
                                var score: Int
                                if let f = memmem(base, len, nd.baseAddress!, nd.count) {
                                    let pos = UnsafeRawPointer(f) - UnsafeRawPointer(base)
                                    score = (pos == 0 ? 0 : 1000) + len
                                } else if mode == .fuzzy {
                                    var k = 0, j = 0
                                    while j < len && k < nd.count { if base[j] == nd[k] { k += 1 }; j += 1 }
                                    if k < nd.count { continue }
                                    score = 100_000 + len
                                } else { continue }
                                hits += 1
                                if local.count < 50 || score < local.last!.0 {
                                    var at = local.count
                                    while at > 0 && local[at - 1].0 > score { at -= 1 }
                                    local.insert((score, ids[i]), at: at)
                                    if local.count > 50 { local.removeLast() }
                                }
                            }
                        }
                        out[s] = local
                        cnt[s] = hits
                    }
                }
            }
        }
        let top = partial.flatMap { $0 }.sorted { $0.0 < $1.0 }.prefix(50).map { $0.1 }
        return (counts.reduce(0, +), top)
    }
}

// MARK: - Benchmark

func pathFor(_ db: DB, _ stmt: OpaquePointer, fileID: Int64) -> Int {
    sqlite3_bind_int64(stmt, 1, fileID)
    var length = 0
    while sqlite3_step(stmt) == SQLITE_ROW { length += Int(sqlite3_column_bytes(stmt, 0)) + 1 }
    sqlite3_reset(stmt)
    return length
}

func bench(_ path: String) {
    let db = DB(path)
    let total = db.scalar("SELECT count(*) FROM files")
    print("rows: \(total)")

    // Queries are sampled from the index itself and never printed. Each is typed
    // one character at a time, as a user would.
    var rng = SystemRandomNumberGenerator()
    var terms: [String] = []
    let pick = db.prepare("SELECT name FROM files WHERE id = ?")
    while terms.count < 25 {
        sqlite3_bind_int64(pick, 1, Int64.random(in: 1...total, using: &rng))
        if sqlite3_step(pick) == SQLITE_ROW {
            let stem = (String(cString: sqlite3_column_text(pick, 0)) as NSString).deletingPathExtension.lowercased()
            if stem.count >= 6 && stem.allSatisfy({ $0.isASCII }) { terms.append(String(stem.prefix(8))) }
        }
        sqlite3_reset(pick)
    }
    sqlite3_finalize(pick)
    terms += ["a", "the", "report", "invoice", "readme", "png", ".json", "zzqxv", "img_", "config"]
    var keystrokes: [String] = []
    for t in terms { for i in 1...t.count { keystrokes.append(String(t.prefix(i))) } }
    print("keystroke queries: \(keystrokes.count)")

    let pathStmt = db.prepare("""
        WITH RECURSIVE up(dir, name, depth) AS (
          SELECT dir, name, 0 FROM files WHERE id = ?
          UNION ALL SELECT d.parent, d.name, depth+1 FROM dirs d JOIN up ON d.id = up.dir WHERE d.id > 1)
        SELECT name FROM up ORDER BY depth DESC
        """)

    func report(_ label: String, _ ms: [Double]) {
        print(String(format: "%@: p50 %.1f ms, p95 %.1f ms, max %.1f ms", label, pct(ms, 0.5), pct(ms, 0.95), pct(ms, 1)))
    }

    // A: LIKE over the base table (what DriveIndexStore.search does, minus ORDER BY name).
    // B: the same pattern through the FTS5 trigram index.
    for (label, sql) in [
        ("sqlite LIKE scan, ranked", "SELECT id FROM files WHERE name LIKE ?1 ESCAPE '\\' ORDER BY length(name) LIMIT 50"),
        ("sqlite LIKE as DriveIndexStore", "SELECT id FROM files WHERE name LIKE ?1 ESCAPE '\\' ORDER BY name LIMIT 100"),
        ("fts5 trigram, first 50 unranked", "SELECT rowid FROM names WHERE name LIKE ?1 LIMIT 50"),
        ("fts5 trigram, ranked", "SELECT rowid FROM names WHERE name LIKE ?1 ORDER BY length(name) LIMIT 50"),
    ] {
        // ESCAPE stops FTS5 using the trigram index, so it is only on the plain-table queries.
        let s = db.prepare(sql)
        var all: [Double] = [], long: [Double] = []
        for q in keystrokes {
            let start = now()
            let escaped = sql.contains("ESCAPE") ? q.replacingOccurrences(of: "_", with: "\\_") : q
            sqlite3_bind_text(s, 1, "%\(escaped)%", -1, TRANSIENT)
            var ids: [Int64] = []
            while sqlite3_step(s) == SQLITE_ROW { ids.append(sqlite3_column_int64(s, 0)) }
            sqlite3_reset(s)
            for id in ids.prefix(50) { _ = pathFor(db, pathStmt, fileID: id) }
            let ms = (now() - start) * 1000
            all.append(ms)
            if q.count >= 3 { long.append(ms) }
        }
        sqlite3_finalize(s)
        report(label + " (all)", all)
        report(label + " (3+ chars)", long)
    }

    let before = footprintMB()
    let t = now()
    let table = NameTable.load(db)
    print(String(format: "in-memory table: load %.2f s, +%.0f MB, %d names", now() - t, footprintMB() - before, table.count))
    for (label, mode) in [("in-memory substring", NameTable.Mode.substring), ("in-memory substring+subsequence", .fuzzy)] {
        var all: [Double] = []
        for q in keystrokes {
            let start = now()
            let r = table.search(Array(q.utf8), mode)
            for id in r.top { _ = pathFor(db, pathStmt, fileID: id) }
            all.append((now() - start) * 1000)
        }
        report(label + " (all)", all)
    }
}

// MARK: - Synthetic index (made-up names only)

func synth(_ count: Int, _ path: String) {
    let db = DB(path)
    db.createSchema()
    let w = Writer(db)
    let words = ["report", "invoice", "draft", "final", "photo", "scan", "notes", "budget", "plan", "config",
                 "index", "main", "test", "view", "model", "utils", "image", "screen", "backup", "export",
                 "Halo", "Finder", "client", "meeting", "summary", "design", "asset", "icon", "readme", "data"]
    let exts = ["pdf", "png", "jpg", "swift", "js", "json", "txt", "md", "docx", "xlsx", "mov", "zip", "plist", "h", ""]
    var g = SystemRandomNumberGenerator()
    func word() -> String { words.randomElement(using: &g)! }
    var dirIDs: [Int64] = [1]
    for i in 0..<count {
        var name: String
        switch i % 4 {
        case 0: name = "\(word())_\(word())_\(Int.random(in: 0...9999))"
        case 1: name = "\(word().capitalized)\(word().capitalized)\(Int.random(in: 0...99))"
        case 2: name = "\(word()) \(word()) \(Int.random(in: 2018...2026))"
        default: name = String(UUID().uuidString.lowercased().prefix(Int.random(in: 8...36)))
        }
        let isDir = i % 9 == 0
        if !isDir { let e = exts.randomElement(using: &g)!; if !e.isEmpty { name += "." + e } }
        let parent = dirIDs[Int.random(in: max(0, dirIDs.count - 20_000)..<dirIDs.count, using: &g)]
        if isDir {
            let id = Int64(dirIDs.count + 1)
            w.addDir(id, parent, name)
            dirIDs.append(id)
        }
        w.add(parent, Entry(name: name, type: isDir ? VDIR : VREG, dev: 0, btime: 1_700_000_000,
                            mtime: 1_700_000_000, flags: 0, inode: UInt64(i), size: Int64(i)))
    }
    w.finish()
    print("synthetic rows: \(count)")
    finishIndex(db)
}

// MARK: - Main

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "scan":
    let root = args[2], dbPath = args[3], threads = Int(args[4])!
    let db = DB(dbPath)
    db.createSchema()
    let w = Writer(db)
    let c = Crawler()
    c.sink = { rows, dirs in
        for d in dirs { w.addDir(d.0, d.1, d.2) }
        for r in rows { w.add(r.0, r.1) }
    }
    let t = now()
    c.run(root: root, threads: threads)
    w.finish()
    let elapsed = now() - t
    print(String(format: "scan+insert: %.1f s with %d threads, %d files, %d folders, %.0f entries/s",
                 elapsed, threads, c.files, c.dirs, Double(c.files + c.dirs) / elapsed))
    let errs = c.errors.map { "\(String(cString: strerror($0.key)))=\($0.value)" }.sorted().joined(separator: ", ")
    print("unreadable folders: \(errs.isEmpty ? "none" : errs)")
    print("skipped: \(c.skippedPrompting) prompting folders, \(c.skippedMounts) mount points; dataless entries: \(c.dataless)")
    print(String(format: "peak footprint now: %.0f MB", footprintMB()))
    finishIndex(db)
case "scanonly":
    let c = Crawler()
    c.sink = { _, _ in }
    let t = now()
    c.run(root: args[2], threads: Int(args[3])!)
    print(String(format: "walk only: %.1f s with %@ threads, %d entries", now() - t, args[3], c.files + c.dirs))
case "foundation":
    let root = URL(fileURLWithPath: args[2])
    let skip = Set(promptingSubpaths.map { args[2] + "/" + $0 })
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    let keys: [URLResourceKey] = [.nameKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
    let t = now()
    var n = 0
    let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })!
    while let url = en.nextObject() as? URL {
        autoreleasepool {
            if skip.contains(url.path) { en.skipDescendants() }
            _ = try? url.resourceValues(forKeys: Set(keys))
            n += 1
        }
    }
    print(String(format: "FileManager enumerator: %.1f s, %d entries", now() - t, n))
case "synth":
    synth(Int(args[2])!, args[3])
case "bench":
    bench(args[2])
default:
    print("usage: s1 scan <root> <db> <threads> | scanonly <root> <threads> | foundation <root> | synth <n> <db> | bench <db>")
}
