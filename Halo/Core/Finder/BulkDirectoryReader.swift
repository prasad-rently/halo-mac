import Darwin
import Foundation

// MARK: - BulkDirectoryReader  (F-077)
//
// Lists one folder with getattrlistbulk: names and file-system metadata for
// many entries per system call. Spike S1 measured it at about four times the
// speed of FileManager's enumerator.

/// One entry of a folder, as the file system reports it.
struct DirectoryEntry: Sendable, Equatable {
    var name: String
    var isDirectory: Bool
    var isSymlink: Bool
    var device: Int32
    var size: Int64
    /// Seconds since 1970.
    var modified: Int64
    var created: Int64
    /// BSD file flags (`UF_HIDDEN`, `SF_DATALESS`, …).
    var flags: UInt32

    var isHidden: Bool { name.hasPrefix(".") || flags & UInt32(UF_HIDDEN) != 0 }
    /// Cloud-only: the contents are not on this Mac.
    var isDataless: Bool { flags & UInt32(SF_DATALESS) != 0 }
}

enum DirectoryReadError: Error, Equatable {
    case notFound
    case noAccess
    case other(Int32)

    init(errno code: Int32) {
        switch code {
        case ENOENT, ENOTDIR: self = .notFound
        case EACCES, EPERM: self = .noAccess
        default: self = .other(code)
        }
    }
}

/// Not thread safe: each crawling thread owns one.
final class BulkDirectoryReader {

    private static let bufferSize = 256 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)

    deinit { buffer.deallocate() }

    /// Listing a cloud-only folder must never download it. Call once on every
    /// thread that reads folders.
    static func preventCloudDownloadsOnCurrentThread() {
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                       IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    /// Entries of `path`, without "." and "..". A symlinked `path` is refused.
    func contents(of path: String) -> Result<[DirectoryEntry], DirectoryReadError> {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return .failure(DirectoryReadError(errno: errno)) }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_ERROR)
        request.fileattr = attrgroup_t(ATTR_FILE_TOTALSIZE)

        var entries: [DirectoryEntry] = []
        while true {
            let count = getattrlistbulk(fd, &request, buffer, Self.bufferSize, 0)
            if count == 0 { return .success(entries) }
            if count < 0 { return .failure(DirectoryReadError(errno: errno)) }
            var record = buffer
            for _ in 0..<count {
                let length = record.loadUnaligned(as: UInt32.self)
                if let entry = Self.parse(record) { entries.append(entry) }
                record += Int(length)
            }
        }
    }

    /// Attributes follow the length word in the order of their bit values,
    /// except ATTR_CMN_ERROR, which comes first.
    private static func parse(_ record: UnsafeMutableRawPointer) -> DirectoryEntry? {
        var p = record + MemoryLayout<UInt32>.size
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size

        func has(_ bit: Int32) -> Bool { returned.commonattr & attrgroup_t(bitPattern: bit) != 0 }
        func read<T>(_ type: T.Type) -> T {
            let value = p.loadUnaligned(as: T.self)
            p += MemoryLayout<T>.size
            return value
        }

        if has(ATTR_CMN_ERROR) { _ = read(UInt32.self) }
        var entry = DirectoryEntry(name: "", isDirectory: false, isSymlink: false,
                                   device: 0, size: 0, modified: 0, created: 0, flags: 0)
        if has(ATTR_CMN_NAME) {
            let start = p
            let reference = read(attrreference_t.self)
            entry.name = String(cString: (start + Int(reference.attr_dataoffset))
                .assumingMemoryBound(to: CChar.self))
        }
        if has(ATTR_CMN_DEVID) { entry.device = read(Int32.self) }
        if has(ATTR_CMN_OBJTYPE) {
            let type = read(UInt32.self)
            entry.isDirectory = type == VDIR.rawValue
            entry.isSymlink = type == VLNK.rawValue
        }
        if has(ATTR_CMN_CRTIME) { entry.created = Int64(read(timespec.self).tv_sec) }
        if has(ATTR_CMN_MODTIME) { entry.modified = Int64(read(timespec.self).tv_sec) }
        if has(ATTR_CMN_FLAGS) { entry.flags = read(UInt32.self) }
        if returned.fileattr & attrgroup_t(ATTR_FILE_TOTALSIZE) != 0 { entry.size = read(Int64.self) }
        return entry.name.isEmpty ? nil : entry
    }
}
