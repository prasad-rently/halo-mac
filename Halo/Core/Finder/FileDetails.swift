import CryptoKit
import Foundation
import UniformTypeIdentifiers
import AppKit

// MARK: - FileDetails  (F-077 inspector)
//
// Everything the inspector shows about one file. Reads only. A file that is
// only in the cloud is described from its listing and never downloaded.

struct FileDetails: Sendable, Equatable {
    struct Row: Sendable, Equatable, Identifiable {
        var label: String
        var value: String
        var id: String { label }
    }

    var kind = ""
    var general: [Row] = []
    /// Dimensions, duration, pages, camera and the like.
    var media: [Row] = []
    /// Where the file came from, as recorded by apps.
    var origin: [Row] = []
    var tags: [String] = []

    static func load(_ item: IndexedItem) -> FileDetails {
        var details = FileDetails()
        let url = item.url
        details.kind = item.isDirectory ? "Folder"
            : UTType(filenameExtension: url.pathExtension)?.localizedDescription ?? "Document"

        func add(_ rows: inout [Row], _ label: String, _ value: String?) {
            if let value, !value.isEmpty { rows.append(Row(label: label, value: value)) }
        }
        func date(_ value: Date?) -> String? {
            value.map { $0.formatted(date: .abbreviated, time: .shortened) }
        }

        add(&details.general, "Kind", details.kind)
        if !item.isDirectory {
            add(&details.general, "Size", ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
        }
        add(&details.general, "Created", date(item.created))
        add(&details.general, "Modified", date(item.modified))

        let metadata = NSMetadataItem(url: url)
        func value(_ key: String) -> Any? { metadata?.value(forAttribute: key) }

        add(&details.general, "Last opened", date(value("kMDItemLastUsedDate") as? Date))
        if let app = NSWorkspace.shared.urlForApplication(toOpen: url) {
            add(&details.general, "Opens with", app.deletingPathExtension().lastPathComponent)
        }
        if let mode = (try? FileManager.default.attributesOfItem(atPath: item.path))?[.posixPermissions] as? Int {
            let can = FileManager.default.isWritableFile(atPath: item.path) ? "Read and write" : "Read only"
            add(&details.general, "Access", "\(can) (\(String(mode, radix: 8)))")
        }
        if item.isCloudOnly { add(&details.general, "iCloud", "Not downloaded") }

        if let w = value("kMDItemPixelWidth") as? Int, let h = value("kMDItemPixelHeight") as? Int {
            add(&details.media, "Dimensions", "\(w) × \(h)")
        }
        if let seconds = value("kMDItemDurationSeconds") as? Double {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.hour, .minute, .second]
            formatter.unitsStyle = .abbreviated
            add(&details.media, "Duration", formatter.string(from: seconds))
        }
        add(&details.media, "Codec", (value("kMDItemCodecs") as? [String])?.joined(separator: ", "))
        add(&details.media, "Pages", (value("kMDItemNumberOfPages") as? Int).map(String.init))
        add(&details.media, "Author", (value("kMDItemAuthors") as? [String])?.joined(separator: ", "))
        add(&details.media, "Camera", value("kMDItemAcquisitionModel") as? String)
        if let lat = value("kMDItemLatitude") as? Double, let lon = value("kMDItemLongitude") as? Double {
            add(&details.media, "Location", String(format: "%.4f, %.4f", lat, lon))
        }

        add(&details.origin, "From", (value("kMDItemWhereFroms") as? [String])?.first)
        if getxattr(item.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) >= 0 {
            add(&details.origin, "Quarantine", "Marked as downloaded")
        }

        details.tags = FileActions.tags(of: item)
        return details
    }

    /// Streams the file, so size is no limit. Nil if it cannot be read or the
    /// task is cancelled.
    static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            if Task.isCancelled { return nil }
            // A read that returns nothing is the end of the file, not a failure.
            let more: Bool? = autoreleasepool {
                do {
                    guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                    hash.update(data: chunk)
                    return true
                } catch {
                    return nil
                }
            }
            guard let more else { return nil }
            if !more { break }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Whether a pasted checksum is this file's.
    static func matches(_ pasted: String, digest: String) -> Bool {
        pasted.lowercased().filter(\.isHexDigit) == digest
    }

    struct FolderSize: Sendable, Equatable {
        var bytes: Int64 = 0
        var files = 0
        var finished = false
    }

    /// Adds up a folder, reporting as it goes so the figure can be shown as partial.
    static func folderSize(of path: String, progress: @escaping @Sendable (FolderSize) -> Void) -> FolderSize {
        var total = FolderSize()
        var pending = [path]
        let reader = BulkDirectoryReader()
        BulkDirectoryReader.preventCloudDownloadsOnCurrentThread()
        var sinceReport = 0
        while let folder = pending.popLast() {
            if Task.isCancelled { return total }
            guard case .success(let entries) = reader.contents(of: folder) else { continue }
            for entry in entries {
                if entry.isDirectory {
                    pending.append(folder + "/" + entry.name)
                } else {
                    total.bytes += entry.size
                    total.files += 1
                }
            }
            sinceReport += entries.count
            if sinceReport > 5_000 { sinceReport = 0; progress(total) }
        }
        total.finished = true
        return total
    }

    /// One line about several files: totals and what they share.
    static func summary(of items: [IndexedItem]) -> [Row] {
        var rows = [Row(label: "Selected", value: "\(items.count) items")]
        let size = items.filter { !$0.isDirectory }.reduce(0) { $0 + $1.size }
        rows.append(Row(label: "Total size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                        + (items.contains(where: \.isDirectory) ? " (folders not counted)" : "")))
        if Set(items.map(\.parentPath)).count == 1, let parent = items.first?.parentPath {
            rows.append(Row(label: "All in", value: FileActions.TextForm.relativePath.text(
                for: IndexedItem(id: 0, path: parent, name: "", size: 0, modified: .distantPast, created: .distantPast,
                                 isDirectory: true, isHidden: false, isCloudOnly: false))))
        }
        let kinds = Set(items.map { $0.url.pathExtension.lowercased() })
        if kinds.count == 1, let ext = kinds.first, !ext.isEmpty {
            rows.append(Row(label: "All", value: ext.uppercased() + " files"))
        }
        return rows
    }
}
