import Foundation
import SQLite3

// MARK: - FileIndexDatabase  (F-077)
//
// The persisted copy of the name index. System SQLite, no package. Names of
// every file are private: the folder is owner-only and left out of backups,
// and nothing here is ever logged.
//
// Not thread safe on its own: `FileIndex` (an actor) owns it.

enum FileIndexError: Error {
    case open
    case sql(Int32)
}

struct StoredFolder: Sendable, Equatable {
    var id: Int32
    /// 0 for a chosen root, whose `name` is then its full path.
    var parent: Int32
    var name: String
    var hidden: Bool
}

final class FileIndexDatabase {

    static let schemaVersion = "1"
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    init(folder: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        var excluded = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)

        let path = folder.appendingPathComponent("index.sqlite3").path
        guard sqlite3_open(path, &handle) == SQLITE_OK else { throw FileIndexError.open }
        chmod(path, 0o600)
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        try createSchema()
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(handle)
    }

    private func createSchema() throws {
        try execute("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);")
        if let version = meta("schema"), version != Self.schemaVersion {
            try execute("DROP TABLE IF EXISTS files; DROP TABLE IF EXISTS folders; DELETE FROM meta;")
        }
        try execute("""
        CREATE TABLE IF NOT EXISTS folders(
            id INTEGER PRIMARY KEY, parent INTEGER NOT NULL, name TEXT NOT NULL, hidden INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS files(
            id INTEGER PRIMARY KEY AUTOINCREMENT, folder INTEGER NOT NULL, name TEXT NOT NULL,
            size INTEGER NOT NULL, modified INTEGER NOT NULL, created INTEGER NOT NULL, flags INTEGER NOT NULL);
        CREATE INDEX IF NOT EXISTS files_folder ON files(folder);
        """)
        try setMeta("schema", Self.schemaVersion)
    }

    // MARK: Meta

    func meta(_ key: String) -> String? {
        guard let s = try? statement("SELECT value FROM meta WHERE key = ?") else { return nil }
        defer { sqlite3_reset(s) }
        bind(s, 1, key)
        return sqlite3_step(s) == SQLITE_ROW ? text(s, 0) : nil
    }

    func setMeta(_ key: String, _ value: String) throws {
        let s = try statement("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value")
        bind(s, 1, key)
        bind(s, 2, value)
        try run(s)
    }

    // MARK: Writing

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func insert(_ folder: StoredFolder) throws {
        let s = try statement("INSERT OR REPLACE INTO folders(id, parent, name, hidden) VALUES(?, ?, ?, ?)")
        sqlite3_bind_int(s, 1, folder.id)
        sqlite3_bind_int(s, 2, folder.parent)
        bind(s, 3, folder.name)
        sqlite3_bind_int(s, 4, folder.hidden ? 1 : 0)
        try run(s)
    }

    /// Returns the new row's id, always larger than every earlier one.
    func insertFile(folder: Int32, name: String, size: Int64, modified: Int64,
                    created: Int64, flags: IndexFlags) throws -> Int32 {
        let s = try statement("INSERT INTO files(folder, name, size, modified, created, flags) VALUES(?, ?, ?, ?, ?, ?)")
        sqlite3_bind_int(s, 1, folder)
        bind(s, 2, name)
        sqlite3_bind_int64(s, 3, size)
        sqlite3_bind_int64(s, 4, modified)
        sqlite3_bind_int64(s, 5, created)
        sqlite3_bind_int(s, 6, Int32(flags.rawValue))
        try run(s)
        return Int32(sqlite3_last_insert_rowid(handle))
    }

    func deleteFile(id: Int32) throws {
        let s = try statement("DELETE FROM files WHERE id = ?")
        sqlite3_bind_int(s, 1, id)
        try run(s)
    }

    /// Forgets one folder's own row and the files listed directly in it.
    func deleteFolder(id: Int32) throws {
        let files = try statement("DELETE FROM files WHERE folder = ?")
        sqlite3_bind_int(files, 1, id)
        try run(files)
        let folder = try statement("DELETE FROM folders WHERE id = ?")
        sqlite3_bind_int(folder, 1, id)
        try run(folder)
    }

    /// Removes every indexed name. The database file stays.
    func clear() throws {
        try execute("DELETE FROM files; DELETE FROM folders; DELETE FROM meta WHERE key != 'schema';")
        try execute("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
    }

    // MARK: Reading

    func allFolders() throws -> [StoredFolder] {
        let s = try statement("SELECT id, parent, name, hidden FROM folders ORDER BY id")
        defer { sqlite3_reset(s) }
        var out: [StoredFolder] = []
        while sqlite3_step(s) == SQLITE_ROW {
            out.append(StoredFolder(id: sqlite3_column_int(s, 0), parent: sqlite3_column_int(s, 1), name: text(s, 2),
                                    hidden: sqlite3_column_int(s, 3) != 0))
        }
        return out
    }

    func fileCount() -> Int {
        guard let s = try? statement("SELECT count(*) FROM files") else { return 0 }
        defer { sqlite3_reset(s) }
        return sqlite3_step(s) == SQLITE_ROW ? Int(sqlite3_column_int64(s, 0)) : 0
    }

    func forEachFile(_ body: (IndexRow) -> Void) throws {
        let s = try statement("SELECT id, folder, name, size, modified, created, flags FROM files ORDER BY id")
        defer { sqlite3_reset(s) }
        while sqlite3_step(s) == SQLITE_ROW { body(row(s)) }
    }

    func files(in folder: Int32) throws -> [IndexRow] {
        let s = try statement("SELECT id, folder, name, size, modified, created, flags FROM files WHERE folder = ?")
        defer { sqlite3_reset(s) }
        sqlite3_bind_int(s, 1, folder)
        var out: [IndexRow] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(row(s)) }
        return out
    }

    func file(id: Int32) -> IndexRow? {
        guard let s = try? statement("SELECT id, folder, name, size, modified, created, flags FROM files WHERE id = ?") else { return nil }
        defer { sqlite3_reset(s) }
        sqlite3_bind_int(s, 1, id)
        return sqlite3_step(s) == SQLITE_ROW ? row(s) : nil
    }

    // MARK: Plumbing

    private func row(_ s: OpaquePointer) -> IndexRow {
        IndexRow(id: sqlite3_column_int(s, 0), directory: sqlite3_column_int(s, 1), name: text(s, 2),
                 size: sqlite3_column_int64(s, 3), modified: sqlite3_column_int64(s, 4),
                 created: sqlite3_column_int64(s, 5),
                 flags: IndexFlags(rawValue: UInt8(truncatingIfNeeded: sqlite3_column_int(s, 6))))
    }

    private func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw FileIndexError.sql(code) }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var s: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &s, nil)
        guard code == SQLITE_OK, let s else { throw FileIndexError.sql(code) }
        statements[sql] = s
        return s
    }

    private func run(_ s: OpaquePointer) throws {
        let code = sqlite3_step(s)
        sqlite3_reset(s)
        guard code == SQLITE_DONE else { throw FileIndexError.sql(code) }
    }

    private func bind(_ s: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(s, index, value, -1, Self.transient)
    }

    private func text(_ s: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(s, column).map { String(cString: $0) } ?? ""
    }
}
