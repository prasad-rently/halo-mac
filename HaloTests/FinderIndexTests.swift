import Testing
import Foundation
@testable import Halo

// F-077 — Halo Files: query parsing, name matching and the file index.
// Every test works on made-up names in its own temporary folder.

// MARK: - Helpers

private func makeIndex(_ names: [String], folderFlags: Set<String> = []) -> NameIndex {
    var index = NameIndex()
    for (i, name) in names.enumerated() {
        index.append(IndexRow(id: Int32(i + 1), directory: 1, name: name, size: Int64((i + 1) * 1000),
                              modified: 1_000 + Int64(i), created: 1_000,
                              flags: folderFlags.contains(name) ? .directory : []))
    }
    return index
}

private func hits(_ index: NameIndex, _ words: [String], typo: Bool = false,
                  _ configure: (inout NameIndex.Criteria) -> Void = { _ in }) -> [Int32] {
    var criteria = NameIndex.Criteria()
    criteria.groups = words.map { [NameIndex.fold($0)] }
    criteria.allowTypo = typo
    configure(&criteria)
    return index.search(criteria).best.map(\.id)
}

/// A folder under the system temporary directory, removed with the test's data.
private final class Scratch {
    let root: URL
    let store: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("halo-finder-\(UUID().uuidString)")
        root = base.appendingPathComponent("files")
        store = base.appendingPathComponent("store")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

    @discardableResult
    func write(_ path: String, _ text: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: false, encoding: .utf8)
        return url
    }

    func index(rules: ExclusionRules = ExclusionRules()) async throws -> FileIndex {
        let index = try FileIndex(folder: store)
        await index.rebuild(roots: [root.path], rules: rules, threads: 2)
        return index
    }
}

private func names(_ index: FileIndex, _ word: String, hidden: Bool = false,
                   scope: [String] = []) async -> [String] {
    var criteria = NameIndex.Criteria()
    criteria.groups = [[NameIndex.fold(word)]]
    criteria.includeHidden = hidden
    criteria.subsequence = false
    return await index.search(criteria, folderScope: scope).hits.map(\.item.name).sorted()
}

// MARK: - Query parser

struct FinderQueryParserTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func plainEnglishBecomesFilters() {
        let query = QueryParser.parse("invoice pdfs from last week over 2 mb", now: now)
        #expect(query.groups == [["invoice"]])
        #expect(query.filters.map(\.label) == ["PDF", "Last 7 days", "Over 2 MB"])
        #expect(query.filters.allSatisfy { $0.understood })
    }

    @Test func aLoneWordStaysAName() {
        let query = QueryParser.parse("music")
        #expect(query.groups == [["music"]])
        #expect(query.filters.isEmpty)
    }

    @Test func quotingKeepsAWordLiteral() {
        let query = QueryParser.parse("\"pdf\" notes")
        #expect(query.groups == [["pdf"], ["notes"]])
        #expect(query.filters.isEmpty)
    }

    @Test func operators() {
        let query = QueryParser.parse("report ext:pdf,docx size:>10mb in:Downloads tag:Paid from:AirDrop content:\"total due\" -draft", now: now)
        #expect(query.groups == [["report"]])
        #expect(query.excluded == ["draft"])
        #expect(query.filters.map(\.value) == [
            .extensions(["pdf", "docx"]), .minSize(10_000_000), .folder("Downloads"),
            .tag("Paid"), .source("AirDrop"), .content("total due"),
        ])
        #expect(query.needsSpotlight)
    }

    @Test func dateOperators() {
        let recent = QueryParser.parse("modified:7d", now: now).filters.first?.value
        #expect(recent == .modifiedSince(now.addingTimeInterval(-7 * 86_400)))
        let older = QueryParser.parse("created:>2w", now: now).filters.first?.value
        #expect(older == .createdBefore(now.addingTimeInterval(-14 * 86_400)))
    }

    @Test func orJoinsAlternatives() {
        #expect(QueryParser.parse("invoice OR receipt march").groups == [["invoice", "receipt"], ["march"]])
    }

    @Test func removingAChipRemovesItsWords() {
        let text = "invoice from last week over 2 mb"
        let query = QueryParser.parse(text, now: now)
        #expect(QueryParser.removing(query.filters[0], from: text) == "invoice over 2 mb")
    }

    @Test func nonsenseOperatorsAreNames() {
        #expect(QueryParser.parse("kind:banana").groups == [["kind:banana"]])
        #expect(QueryParser.parse("12:30").groups == [["12:30"]])
        #expect(QueryParser.parse("size:>abc").filters.isEmpty)
    }
}

// MARK: - Name matching

struct FinderNameIndexTests {

    private let index = makeIndex(["report.pdf", "Annual Report.pdf", "reporting.txt", "HaloFinderReport.swift",
                                   "Résumé.docx", "screenshot.png"])

    @Test func ranksExactThenPrefixThenWord() {
        #expect(hits(index, ["report"]) == [1, 3, 2, 4])
    }

    @Test func initialsAndCamelCase() {
        #expect(hits(index, ["hfr"]).first == 4)
    }

    @Test func ignoresCaseAndAccents() {
        #expect(hits(index, ["resume"]) == [5])
    }

    @Test func subsequence() {
        #expect(hits(index, ["scrnshot"]) == [6])
    }

    @Test(arguments: ["sreenshot", "screnshot", "screenshoot", "screensoht", "scerenshot"])
    func toleratesOneMistake(_ typed: String) {
        #expect(hits(index, [typed], typo: true) == [6])
    }

    @Test func typoToleranceHasALimit() {
        #expect(hits(index, ["scranshat"], typo: true).isEmpty)
    }

    @Test func wildcards() {
        #expect(hits(index, ["*.pdf"]).sorted() == [1, 2])
        #expect(hits(index, ["report.???"]).sorted() == [1])
    }

    @Test func allWordsMustMatch() {
        #expect(hits(index, ["annual", "report"]) == [2])
        #expect(hits(index, ["annual", "zebra"]).isEmpty)
    }

    @Test func filters() {
        #expect(hits(index, []) { $0.suffixes = [NameIndex.fold(".pdf")] }.sorted() == [1, 2])
        #expect(hits(index, ["report"]) { $0.minSize = 3_000 }.sorted() == [3, 4])
        #expect(hits(index, ["report"]) { $0.excluded = [NameIndex.fold("annual")] }.sorted() == [1, 3, 4])
    }

    @Test func removedRowsStayGone() {
        var index = makeIndex(["alpha.txt", "beta.txt"])
        index.remove(id: 1)
        #expect(hits(index, ["txt"]) == [2])
        #expect(index.count == 1)
    }

    @Test func largeIndexSearchesEveryRow() {
        let index = makeIndex((0..<30_000).map { "file\($0).txt" })
        #expect(hits(index, ["file29999"]) == [30_000])
        var criteria = NameIndex.Criteria()
        criteria.groups = [[NameIndex.fold("file")]]
        #expect(index.search(criteria).total == 30_000)
    }
}

// MARK: - File index

struct FinderFileIndexTests {

    @Test func findsFilesInNestedFolders() async throws {
        let scratch = try Scratch()
        try scratch.write("a/b/c/needle.txt")
        let index = try await scratch.index()
        #expect(await names(index, "needle") == ["needle.txt"])
        #expect(await index.summary().complete)
    }

    @Test func hiddenFilesNeedTheToggle() async throws {
        let scratch = try Scratch()
        try scratch.write(".secretneedle")
        try scratch.write(".config/plainneedle.txt")
        let index = try await scratch.index()
        #expect(await names(index, "needle").isEmpty)
        #expect(await names(index, "needle", hidden: true) == [".secretneedle", "plainneedle.txt"])
    }

    @Test func excludedFoldersAreListedButNotEntered() async throws {
        let scratch = try Scratch()
        try scratch.write("node_modules/package/needle.js")
        var rules = ExclusionRules()
        rules.folderNames = ["node_modules"]
        let index = try await scratch.index(rules: rules)
        #expect(await names(index, "needle").isEmpty)
        #expect(await names(index, "node_modules") == ["node_modules"])
    }

    @Test func symlinksAreNotFollowed() async throws {
        let scratch = try Scratch()
        try scratch.write("real/needle.txt")
        try FileManager.default.createSymbolicLink(
            at: scratch.root.appendingPathComponent("loop"), withDestinationURL: scratch.root)
        let index = try await scratch.index()
        #expect(await names(index, "needle") == ["needle.txt"])
    }

    @Test func scopeLimitsToAFolderByNameOrPath() async throws {
        let scratch = try Scratch()
        try scratch.write("Downloads/sub/needle-one.txt")
        try scratch.write("Documents/needle-two.txt")
        let index = try await scratch.index()
        #expect(await names(index, "needle", scope: ["downloads"]) == ["needle-one.txt"])
        let path = FileIndex.canonical(scratch.root.appendingPathComponent("Documents").path)
        #expect(await names(index, "needle", scope: [path]) == ["needle-two.txt"])
    }

    @Test func changesAreReconciled() async throws {
        let scratch = try Scratch()
        let old = try scratch.write("docs/before-needle.txt")
        try scratch.write("docs/gone-needle.txt")
        let index = try await scratch.index()

        try FileManager.default.moveItem(at: old, to: old.deletingLastPathComponent().appendingPathComponent("after-needle.txt"))
        try FileManager.default.removeItem(at: scratch.root.appendingPathComponent("docs/gone-needle.txt"))
        try scratch.write("docs/new-needle.txt")
        await index.apply(changes: [(FileIndex.canonical(old.deletingLastPathComponent().path), false)])

        #expect(await names(index, "needle") == ["after-needle.txt", "new-needle.txt"])
    }

    /// A new folder and its own change event arrive together.
    @Test func aNewFolderIsIndexedOnce() async throws {
        let scratch = try Scratch()
        let index = try await scratch.index()
        try scratch.write("fresh/deeper/needle.txt")
        let root = FileIndex.canonical(scratch.root.path)
        await index.apply(changes: [(root, false), (root + "/fresh", false), (root + "/fresh/deeper", true)])
        #expect(await names(index, "needle") == ["needle.txt"])
    }

    @Test func aRemovedFolderTakesItsContents() async throws {
        let scratch = try Scratch()
        try scratch.write("old/deep/needle.txt")
        let index = try await scratch.index()
        try FileManager.default.removeItem(at: scratch.root.appendingPathComponent("old"))
        await index.apply(changes: [(FileIndex.canonical(scratch.root.path), false)])
        #expect(await names(index, "needle").isEmpty)
        #expect(await index.summary().files == 0)
    }

    @Test func survivesARestart() async throws {
        let scratch = try Scratch()
        try scratch.write("a/needle.txt")
        _ = try await scratch.index()
        let reopened = try FileIndex(folder: scratch.store)
        #expect(try await reopened.load(rules: ExclusionRules()))
        #expect(await names(reopened, "needle") == ["needle.txt"])
    }

    @Test func aMissingRootIsHiddenNotForgotten() async throws {
        let scratch = try Scratch()
        try scratch.write("needle.txt")
        _ = try await scratch.index()
        let moved = scratch.root.deletingLastPathComponent().appendingPathComponent("unplugged")
        try FileManager.default.moveItem(at: scratch.root, to: moved)
        let reopened = try FileIndex(folder: scratch.store)
        try await reopened.load(rules: ExclusionRules())
        #expect(await names(reopened, "needle").isEmpty)
        #expect(await reopened.summary().offlineRoots.count == 1)
        try FileManager.default.moveItem(at: moved, to: scratch.root)
        await reopened.refreshOfflineRoots()
        #expect(await names(reopened, "needle") == ["needle.txt"])
    }

    @Test func forgetEmptiesTheIndex() async throws {
        let scratch = try Scratch()
        try scratch.write("needle.txt")
        let index = try await scratch.index()
        await index.forget()
        #expect(await index.summary().files == 0)
        #expect(await names(index, "needle").isEmpty)
    }

    @Test func theStoreIsPrivate() async throws {
        let scratch = try Scratch()
        _ = try await scratch.index()
        let path = scratch.store.appendingPathComponent("index.sqlite3").path
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func nestedRootsAreNotIndexedTwice() {
        #expect(FileIndex.outermost(["/a/b", "/a", "/ab", "/a/"]) == ["/a", "/ab"])
    }
}

// MARK: - Safety rules over the source

struct FinderSourceRuleTests {

    private static func sources() throws -> [(String, String)] {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var out: [(String, String)] = []
        for folder in ["Halo/Core/Finder", "Halo/Features/Finder"] {
            let url = repo.appendingPathComponent(folder)
            let files = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            for file in files where file.hasSuffix(".swift") {
                out.append((file, try String(contentsOf: url.appendingPathComponent(file), encoding: .utf8)))
            }
        }
        return out
    }

    /// AC-5, SAFE-1 and SAFE-10: only the Permanent Delete file destroys anything.
    @Test func onlyPermanentDeleteRemoves() throws {
        let sources = try Self.sources()
        #expect(sources.contains { $0.0 == "PermanentDelete.swift" })
        for (file, text) in sources {
            for call in ["removeItem(", "removeItem(at", "unlink(", "rmdir(", "removefile(", "replaceItemAt("] {
                if file == "PermanentDelete.swift" && call.hasPrefix("removeItem") { continue }
                #expect(!text.contains(call), "\(file) calls \(call)")
            }
        }
    }

    /// SAFE-10: nothing outside the operation layer can reach Permanent Delete,
    /// so no Shortcut or AI tool can run it.
    @Test func nothingElseCallsPermanentDelete() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Halo")
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        var checked = 0
        for case let url as URL in files where url.pathExtension == "swift" && url.lastPathComponent != "PermanentDelete.swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            checked += 1
            #expect(!text.contains("deletePermanently("), "\(url.lastPathComponent) deletes permanently")
        }
        #expect(checked > 100)
    }

    /// AC-10: no names, paths or queries in logs or telemetry.
    @Test func neverLogs() throws {
        for (file, text) in try Self.sources() {
            for call in ["print(", "NSLog(", "os_log(", "Logger(", "SentrySDK", "debugPrint("] {
                #expect(!text.contains(call), "\(file) uses \(call)")
            }
        }
    }
}
