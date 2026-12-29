import Foundation

// MARK: - Permanent Delete and Empty Trash  (F-077, spec SAFE-10)
//
// The only file in Halo Files that destroys anything, and the only one allowed
// to call `removeItem` (a test enforces this). Owner requirement, 2026-12-28.
//
// The rules every caller must keep:
// - build a plan, show its items, count and size, say it cannot be undone, make
//   Cancel the default, and pass the plan here only after the user confirms;
// - never call this for ⌘⌫, as a fallback when trashing fails, or from an AI
//   tool, Shortcut or automation.
// Nothing calls it yet: the confirmation screen is still to be designed.

struct PermanentDeletePlan: Sendable, Equatable {
    struct Item: Sendable, Equatable {
        var path: String
        var stamp: FileStamp
        var name: String { PathRules.name(path) }
        var size: Int64 { stamp.bytes }
    }

    var items: [Item] = []
    /// System and main folders, folders holding another drive, and links that
    /// could not be judged. They are never deleted.
    var refused: [String] = []
    /// Trash folders that could not be listed.
    var unreadable: [String] = []

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
}

struct PermanentDeleteResult: Sendable, Equatable {
    var deleted: [String] = []
    var failures: [FileOperationError] = []
}

enum PermanentDelete {

    static func plan(_ paths: [String], home: String = NSHomeDirectory()) -> PermanentDeletePlan {
        var plan = PermanentDeletePlan()
        var kept: [String] = []
        for path in paths.sorted(by: { $0.count < $1.count }) {
            // A folder takes its contents with it.
            if kept.contains(where: { PathRules.isInside(path, $0) }) { continue }
            kept.append(path)
            // Refused before it is measured: measuring "/System" takes minutes.
            if PathRules.isProtected(path, home: home) {
                plan.refused.append(path)
                continue
            }
            guard let stamp = FileStamp.of(path) else { continue }
            if stamp.crossesVolumes {
                plan.refused.append(path)
            } else {
                plan.items.append(.init(path: path, stamp: stamp))
            }
        }
        return plan
    }

    /// The user's Trash and their Trash on each mounted drive.
    static func userTrashDirectories() -> [String] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                            options: [.skipHiddenVolumes]) ?? []
        let perDrive = volumes.map { $0.appendingPathComponent(".Trashes/\(getuid())").path }
        return ([NSHomeDirectory() + "/.Trash"] + perDrive).filter { FileStamp.exists($0) }
    }

    /// Everything in the given Trash folders, as they are now. Anything trashed
    /// after this is not in the plan and stays.
    static func planEmptyTrash(_ directories: [String]) -> PermanentDeletePlan {
        var plan = PermanentDeletePlan()
        for directory in directories {
            guard isTrash(directory),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else {
                plan.unreadable.append(directory)
                continue
            }
            for name in names.sorted() where name != ".DS_Store" {
                let path = PathRules.join(directory, name)
                guard let stamp = FileStamp.of(path) else { continue }
                if stamp.crossesVolumes {
                    plan.refused.append(path)
                } else {
                    plan.items.append(.init(path: path, stamp: stamp))
                }
            }
        }
        return plan
    }

    /// A real folder named `.Trash`, or one inside `.Trashes`.
    static func isTrash(_ path: String) -> Bool {
        guard let info = FileStamp.info(path), info.st_mode & S_IFMT == S_IFDIR else { return false }
        return PathRules.name(path) == ".Trash" || PathRules.name(PathRules.parent(path)) == ".Trashes"
    }

    fileprivate static func run(_ plan: PermanentDeletePlan, home: String,
                                control: OperationControl) -> PermanentDeleteResult {
        var result = PermanentDeleteResult()
        for item in plan.items {
            guard control.proceed() else { break }
            guard !PathRules.isProtected(item.path, home: home) else {
                result.failures.append(.protected(item.name))
                continue
            }
            // The list was confirmed a while ago: anything that changed stays.
            guard let now = FileStamp.of(item.path), now.matches(item.stamp), !now.crossesVolumes else {
                result.failures.append(.changed(item.name))
                continue
            }
            do {
                // Removes a symlink itself, never what it points to (SAFE-9).
                try FileManager.default.removeItem(atPath: item.path)
                result.deleted.append(item.path)
            } catch {
                result.failures.append(.failed(item.name, error.localizedDescription))
            }
        }
        return result
    }
}

extension FileOperationEngine {
    /// Call only after the user has confirmed this exact plan. Cannot be undone.
    func deletePermanently(confirmed plan: PermanentDeletePlan,
                           control: OperationControl = OperationControl()) async -> PermanentDeleteResult {
        await perform { [home] in PermanentDelete.run(plan, home: home, control: control) }
    }
}
