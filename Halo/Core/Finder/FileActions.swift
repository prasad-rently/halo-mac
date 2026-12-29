import AppKit
import UniformTypeIdentifiers

// MARK: - FileActions  (F-077)
//
// What can be done with a search result. Changing files is FileOperationEngine's
// job; the only thing changed from here is tags.

struct TrashPlan: Identifiable, Sendable, Equatable {
    let id = UUID()
    var items: [IndexedItem] = []
    /// System files, which are never moved.
    var refused: [IndexedItem] = []
    /// On a drive with no Trash, so they stay where they are.
    var noTrash: [IndexedItem] = []
    var warnings: [String] = []

    var totalSize: Int64 { items.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) } }

    static func make(_ selected: [IndexedItem], home: String = NSHomeDirectory(),
                     hasTrash: (URL) -> Bool = TrashPlan.volumeHasTrash) -> TrashPlan {
        var plan = TrashPlan()
        var kept: [String] = []
        // A folder takes its contents with it, so a selected child is not listed twice.
        for item in selected.sorted(by: { $0.path.count < $1.path.count }) {
            if kept.contains(where: { item.path == $0 || item.path.hasPrefix($0 + "/") }) { continue }
            kept.append(item.path)
            if PathRules.isProtected(item.path, home: home) {
                plan.refused.append(item)
            } else if !hasTrash(item.url) {
                plan.noTrash.append(item)
            } else {
                plan.items.append(item)
            }
        }
        let paths = plan.items.map(\.path)
        if paths.contains(where: { $0.hasSuffix(".app") }) {
            plan.warnings.append("This removes an app. Its settings and caches stay; Applications can remove those too.")
        }
        if paths.contains(where: { $0.hasPrefix(home + "/Library/") }) {
            plan.warnings.append("Files in your Library folder are used by apps, which may stop working.")
        }
        if paths.contains(where: { $0.contains(".app/") || $0.contains(".photoslibrary/") }) {
            plan.warnings.append("Some of these are inside an app or library package and removing them can damage it.")
        }
        return plan
    }

    static func volumeHasTrash(_ url: URL) -> Bool {
        (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                      appropriateFor: url, create: false)) != nil
    }
}

struct TrashResult: Sendable, Equatable {
    var moved: [String] = []
    /// Names that could not be moved and are still where they were.
    var failed: [String] = []

    var message: String? {
        guard !failed.isEmpty else { return nil }
        let what = failed.count == 1 ? "“\(failed[0])” was" : "\(failed.count) files were"
        return "\(what) left in place: the Trash did not accept \(failed.count == 1 ? "it" : "them")."
    }
}

enum FileActions {

    // MARK: Opening

    static func open(_ items: [IndexedItem]) {
        for item in items { NSWorkspace.shared.open(item.url) }
    }

    static func open(_ items: [IndexedItem], with app: URL) {
        NSWorkspace.shared.open(items.map(\.url), withApplicationAt: app,
                                configuration: NSWorkspace.OpenConfiguration())
    }

    static func applications(toOpen item: IndexedItem) -> [URL] {
        Array(NSWorkspace.shared.urlsForApplications(toOpen: item.url).prefix(15))
    }

    static func reveal(_ items: [IndexedItem]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    static func openInTerminal(_ item: IndexedItem) {
        let folder = item.isDirectory ? item.url : item.url.deletingLastPathComponent()
        NSWorkspace.shared.open([folder], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Copying

    static func copyFiles(_ items: [IndexedItem]) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects(items.map { $0.url as NSURL })
    }

    enum TextForm: String, CaseIterable {
        case path, quotedPath, fileURL, name, relativePath, folderPath, size, details

        var title: String {
            switch self {
            case .path: return "Path"
            case .quotedPath: return "Quoted Path"
            case .fileURL: return "File URL"
            case .name: return "Name"
            case .relativePath: return "Path from Home"
            case .folderPath: return "Folder Path"
            case .size: return "Size"
            case .details: return "Details"
            }
        }

        func text(for item: IndexedItem, home: String = NSHomeDirectory()) -> String {
            switch self {
            case .path: return item.path
            case .quotedPath: return "'" + item.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            case .fileURL: return item.url.absoluteString
            case .name: return item.name
            case .relativePath:
                return item.path.hasPrefix(home + "/") ? "~" + item.path.dropFirst(home.count) : item.path
            case .folderPath: return item.parentPath
            case .size:
                return item.isDirectory ? "Folder" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
            case .details:
                var lines = ["Name: \(item.name)", "Path: \(item.path)"]
                if !item.isDirectory { lines.append("Size: \(TextForm.size.text(for: item))") }
                lines.append("Created: \(item.created.formatted(date: .abbreviated, time: .shortened))")
                lines.append("Modified: \(item.modified.formatted(date: .abbreviated, time: .shortened))")
                return lines.joined(separator: "\n")
            }
        }
    }

    /// One line per item; details get a blank line between items.
    static func text(of items: [IndexedItem], as form: TextForm) -> String {
        items.map { form.text(for: $0) }.joined(separator: form == .details ? "\n\n" : "\n")
    }

    static func copy(_ items: [IndexedItem], as form: TextForm) {
        copy(text: text(of: items, as: form))
    }

    static func copy(text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    // MARK: Sharing

    @MainActor
    static func share(_ items: [IndexedItem], from view: NSView) {
        NSSharingServicePicker(items: items.map(\.url))
            .show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    @MainActor
    static func airDrop(_ items: [IndexedItem]) {
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: items.map(\.url))
    }

    @MainActor
    static func mail(_ items: [IndexedItem]) {
        NSSharingService(named: .composeEmail)?.perform(withItems: items.map(\.url))
    }

    // MARK: Tags

    static func tags(of item: IndexedItem) -> [String] {
        (try? item.url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
    }

    /// Replaces the file's tags. False when the file or drive refuses.
    static func setTags(_ tags: [String], on item: IndexedItem) -> Bool {
        (try? (item.url as NSURL).setResourceValue(tags as NSArray, forKey: .tagNamesKey)) != nil
    }
}
