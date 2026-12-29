import Foundation
import Testing
@testable import Halo

// F-077 — Halo Files: copy, move, rename, trash, undo and permanent delete.
// Everything happens inside a temporary folder each test creates, with a
// stand-in Trash. The real Trash is never used.

private final class Sandbox: @unchecked Sendable {
    let root: String
    var trash: String { root + "/.Trash" }
    let journal: OperationJournal
    private let lock = NSLock()
    private var count = 0

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("halo-ops-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent(".Trash"),
                                                withIntermediateDirectories: true)
        root = PathRules.resolved(url.path)
        journal = OperationJournal(file: URL(fileURLWithPath: root + "/journal.json"))
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    private func nextSlot(_ name: String) -> String {
        lock.lock(); defer { lock.unlock() }
        count += 1
        return "\(trash)/\(count)-\(name)"
    }

    /// `crossDevice` makes moves of files named there behave as between drives.
    func engine(crossDevice: Set<String> = [], trashFails: Bool = false) -> FileOperationEngine {
        FileOperationEngine(journal: journal, home: root + "/home", trash: { [self] url in
            if trashFails { throw CocoaError(.featureUnsupported) }
            let resting = nextSlot(url.lastPathComponent)
            try FileManager.default.moveItem(atPath: url.path, toPath: resting)
            return URL(fileURLWithPath: resting)
        }, rename: { from, to in
            crossDevice.contains(from) ? EXDEV : FileOperationEngine.systemRename(from, to)
        })
    }

    @discardableResult
    func file(_ path: String, _ text: String = "x") throws -> String {
        let full = root + "/" + path
        try FileManager.default.createDirectory(atPath: PathRules.parent(full), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: full))
        return full
    }

    @discardableResult
    func folder(_ path: String) throws -> String {
        let full = root + "/" + path
        try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        return full
    }

    func text(_ path: String) -> String? {
        try? String(contentsOfFile: path.hasPrefix("/") ? path : root + "/" + path, encoding: .utf8)
    }

    func names(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root + "/" + path)) ?? []).sorted()
    }
}

struct FinderOperationTests {

    @Test func renameUndoRedo() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        let file = try box.file("a.txt", "one")

        let result = await engine.rename(file, to: "b.txt")
        #expect(result.done == [box.root + "/b.txt"])
        #expect(box.text("b.txt") == "one")

        _ = await engine.undo()
        #expect(box.text("a.txt") == "one")
        #expect(box.text("b.txt") == nil)
        _ = await engine.redo()
        #expect(box.text("b.txt") == "one")
    }

    @Test func renameNeverOverwritesAndRefusesBadNames() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        let a = try box.file("a", "a")
        try box.file("b", "b")
        #expect(await engine.rename(a, to: "b").failures == [.exists("b")])
        #expect(await engine.rename(a, to: "../c").failures == [.badName])
        #expect(box.text("a") == "a" && box.text("b") == "b")
        // Only the letter case changes.
        #expect(await engine.rename(a, to: "A").failures.isEmpty)
        #expect(box.names("").contains("A"))
    }

    @Test func copiesATreeKeepingLinksAsLinks() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        try box.file("src/deep/file.txt", "hello")
        try box.file("outside.txt", "outside")
        try FileManager.default.createSymbolicLink(atPath: box.root + "/src/link",
                                                   withDestinationPath: box.root + "/outside.txt")
        let into = try box.folder("into")

        let result = await engine.copy([box.root + "/src"], into: into, conflict: .stop)
        #expect(result.failures.isEmpty)
        #expect(box.text("into/src/deep/file.txt") == "hello")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: into + "/src/link") == box.root + "/outside.txt")
        #expect(box.names("into") == ["src"])

        _ = await engine.undo()
        #expect(box.names("into").isEmpty)
        #expect(box.text("src/deep/file.txt") == "hello")
        _ = await engine.redo()
        #expect(box.text("into/src/deep/file.txt") == "hello")
    }

    @Test func conflictChoices() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        let source = try box.file("new/a.txt", "new")
        let into = try box.folder("old")
        try box.file("old/a.txt", "old")

        #expect(await engine.copy([source], into: into, conflict: .skip).skipped == [source])
        #expect(await engine.copy([source], into: into, conflict: .stop).failures == [.exists("a.txt")])
        _ = await engine.copy([source], into: into, conflict: .keepBoth)
        #expect(box.text("old/a 2.txt") == "new")
        #expect(box.text("old/a.txt") == "old")

        _ = await engine.copy([source], into: into, conflict: .replace)
        #expect(box.text("old/a.txt") == "new")
        #expect(box.names(".Trash").count == 1)  // the replaced file, not gone
        _ = await engine.undo()
        #expect(box.text("old/a.txt") == "old")
        _ = await engine.redo()
        #expect(box.text("old/a.txt") == "new")
    }

    @Test func moveWithinADriveAndUndo() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        let source = try box.file("from/a", "new")
        let into = try box.folder("to")
        try box.file("to/a", "old")

        _ = await engine.move([source], into: into, conflict: .replace)
        #expect(box.text("to/a") == "new" && box.text("from/a") == nil)
        _ = await engine.undo()
        #expect(box.text("to/a") == "old" && box.text("from/a") == "new")
    }

    @Test func moveAcrossDrivesKeepsTheOriginalInTheTrash() async throws {
        let box = try Sandbox()
        try box.file("from/dir/a", "data")
        let source = box.root + "/from/dir"
        let into = try box.folder("to")
        let engine = box.engine(crossDevice: [source])

        let result = await engine.move([source], into: into, conflict: .stop)
        #expect(result.failures.isEmpty)
        #expect(box.text("to/dir/a") == "data")
        #expect(box.names("from").isEmpty)
        #expect(box.names(".Trash").count == 1)

        _ = await engine.undo()
        #expect(box.text("from/dir/a") == "data")
        #expect(box.names("to").isEmpty)
    }

    @Test func withoutATrashNothingIsLost() async throws {
        let box = try Sandbox()
        let source = try box.file("a", "new")
        let into = try box.folder("to")
        try box.file("to/a", "old")
        let engine = box.engine(crossDevice: [source], trashFails: true)

        #expect(await engine.trash([source]).failures == [.noTrash("a")])
        let replace = await engine.move([source], into: into, conflict: .replace)
        #expect(replace.failures == [.noTrash("a")])
        #expect(box.text("a") == "new" && box.text("to/a") == "old")
        // A copy that cannot replace the old file cannot be trashed either: it
        // is reported, not deleted.
        let copied = await engine.copy([source], into: into, conflict: .replace)
        #expect(copied.failures == [.noTrash("a")])
        #expect(copied.leftovers.count == 1)
        #expect(box.text("to/a") == "old")

        // Moving between drives keeps both copies and says so.
        let other = try box.folder("other")
        let moved = await engine.move([source], into: other, conflict: .stop)
        #expect(moved.failures == [.noTrash("a")])
        #expect(box.text("a") == "new" && box.text("other/a") == "new")
    }

    @Test func cancellingLeavesBothSidesAsTheyWere() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        let source = try box.file("a", "data")
        let into = try box.folder("to")
        let control = OperationControl()
        control.cancel()
        let result = await engine.copy([source], into: into, conflict: .stop, control: control)
        #expect(result.cancelled)
        #expect(box.names("to").isEmpty)
        #expect(box.text("a") == "data")
        #expect(engine.journal.lastUndoable == nil)
    }

    @Test func refusesFoldersIntoThemselvesAndProtectedPlaces() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        try box.file("dir/sub/a")
        let dir = box.root + "/dir"
        #expect(await engine.copy([dir], into: dir + "/sub", conflict: .keepBoth).failures == [.insideItself("dir")])
        let documents = try box.folder("home/Documents")
        #expect(await engine.trash([documents]).failures == [.protected("Documents")])
        #expect(await engine.rename("/System/Library", to: "x").failures == [.protected("Library")])
        #expect(PathRules.isProtected("/"))
        #expect(PathRules.isProtected("/Users/someone"))
        #expect(PathRules.isProtected("/Volumes/Drive"))
    }

    @Test func duplicateNewFolderAndTrash() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        let file = try box.file("a.txt", "1")
        _ = await engine.duplicate([file])
        _ = await engine.duplicate([file])
        #expect(box.text("a copy.txt") == "1" && box.text("a copy 2.txt") == "1")
        _ = await engine.newFolder(in: box.root, name: "made")
        _ = await engine.newFolder(in: box.root, name: "made")
        #expect(box.names("").contains("made 2"))

        _ = await engine.trash([file])
        #expect(box.text("a.txt") == nil)
        _ = await engine.undo()  // Put Back
        #expect(box.text("a.txt") == "1")
    }

    @Test func undoStopsWhenTheFileChanged() async throws {
        let box = try Sandbox()
        let engine = box.engine()
        let file = try box.file("a", "1")
        _ = await engine.rename(file, to: "b")
        try Data("edited since".utf8).write(to: URL(fileURLWithPath: box.root + "/b"))
        guard case .failure(let error) = await engine.undo() else { Issue.record("undid a changed file"); return }
        #expect(error == .changed("b"))
        #expect(box.text("b") == "edited since" && box.text("a") == nil)
    }

    @Test func journalSurvivesARelaunchAndIsPrivate() async throws {
        let box = try Sandbox()
        _ = await box.engine().rename(try box.file("a"), to: "b")
        let file = URL(fileURLWithPath: box.root + "/journal.json")
        #expect(OperationJournal(file: file).lastUndoable?.kind == .rename)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}

/// SAFE-10 and AC-12: only ever files the test made, in a stand-in Trash.
struct FinderPermanentDeleteTests {

    @Test func deletesOnlyWhatWasConfirmed() async throws {
        let box = try Sandbox()
        let a = try box.file("work/a", "1")
        try box.file("work/dir/b", "22")
        let keep = try box.file("work/keep", "3")
        let plan = PermanentDelete.plan([a, box.root + "/work/dir", box.root + "/work/dir/b"], home: box.root + "/home")
        #expect(plan.items.count == 2)
        #expect(plan.totalSize == 3)

        let result = await box.engine().deletePermanently(confirmed: plan)
        #expect(result.failures.isEmpty)
        #expect(box.names("work") == ["keep"])
        #expect(box.text(keep) == "3")
    }

    @Test func aLinkIsRemovedButNotItsTarget() async throws {
        let box = try Sandbox()
        try box.file("target/a", "safe")
        let link = box.root + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: box.root + "/target")
        try box.folder("dir")
        try FileManager.default.createSymbolicLink(atPath: box.root + "/dir/inner", withDestinationPath: box.root + "/target")

        let plan = PermanentDelete.plan([link, box.root + "/dir"], home: box.root + "/home")
        _ = await box.engine().deletePermanently(confirmed: plan)
        #expect(!FileStamp.exists(link) && !FileStamp.exists(box.root + "/dir"))
        #expect(box.text("target/a") == "safe")
    }

    @Test func aFileChangedAfterTheListWasShownStays() async throws {
        let box = try Sandbox()
        let a = try box.file("a", "1")
        let plan = PermanentDelete.plan([a], home: box.root + "/home")
        try Data("new work".utf8).write(to: URL(fileURLWithPath: a))
        let result = await box.engine().deletePermanently(confirmed: plan)
        #expect(result.failures == [.changed("a")])
        #expect(box.text("a") == "new work")
    }

    @Test func protectedPlacesAreRefused() throws {
        let box = try Sandbox()
        let documents = try box.folder("home/Documents")
        let plan = PermanentDelete.plan([documents, "/System", "/Users"], home: box.root + "/home")
        #expect(plan.items.isEmpty)
        #expect(plan.refused.count == 3)
    }

    @Test func emptiesOnlyTrashFoldersAndOnlyWhatWasListed() async throws {
        let box = try Sandbox()
        try box.file(".Trash/old", "1")
        try box.file(".Trash/folder/in", "2")
        let ordinary = try box.folder("ordinary")
        try box.file("ordinary/precious", "p")

        let plan = PermanentDelete.planEmptyTrash([box.trash, ordinary])
        #expect(plan.items.map(\.name) == ["folder", "old"])
        #expect(plan.unreadable == [ordinary])
        try box.file(".Trash/later", "3")

        _ = await box.engine().deletePermanently(confirmed: plan)
        #expect(box.names(".Trash") == ["later"])
        #expect(box.text("ordinary/precious") == "p")
    }
}
