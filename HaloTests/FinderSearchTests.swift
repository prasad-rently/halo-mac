import Testing
import Foundation
@testable import Halo

// F-077 — ranking, Spotlight query building, frecency and snippets.

private func item(_ path: String, size: Int64 = 10, modified: TimeInterval = 0,
                  directory: Bool = false, hidden: Bool = false) -> IndexedItem {
    IndexedItem(id: 1, path: path, name: (path as NSString).lastPathComponent, size: size,
                modified: Date(timeIntervalSince1970: modified), created: Date(timeIntervalSince1970: modified),
                isDirectory: directory, isHidden: hidden, isCloudOnly: false)
}

struct FinderSearchEngineTests {

    @Test func filtersBecomeIndexCriteria() throws {
        let query = QueryParser.parse("invoice ext:pdf size:>10mb in:Downloads")
        let (criteria, scopes) = try #require(SearchEngine.criteria(for: query, request: SearchRequest(scope: .folder("/tmp/x"))))
        #expect(criteria.groups == [[NameIndex.fold("invoice")]])
        #expect(criteria.suffixes == [NameIndex.fold(".pdf")])
        #expect(criteria.minSize == 10_000_000)
        #expect(scopes == ["/tmp/x", "Downloads"])
    }

    @Test func tagsAndContentNeedSpotlight() {
        for text in ["tag:Paid", "from:AirDrop", "content:total"] {
            #expect(SearchEngine.criteria(for: QueryParser.parse(text), request: SearchRequest()) == nil)
        }
    }

    @Test func otherFiltersStillApplyToSpotlightHits() {
        let query = QueryParser.parse("ext:pdf size:>1kb content:total")
        let request = SearchRequest()
        #expect(SearchEngine.passes(item("/a/x.pdf", size: 5_000), query: query, request: request))
        #expect(!SearchEngine.passes(item("/a/x.txt", size: 5_000), query: query, request: request))
        #expect(!SearchEngine.passes(item("/a/x.pdf", size: 10), query: query, request: request))
        #expect(!SearchEngine.passes(item("/a/.x.pdf", size: 5_000, hidden: true), query: query, request: request))
    }

    @Test func openedFilesAndOwnFoldersRankHigher() {
        let results = ["/u/Library/Caches/report.pdf", "/u/Documents/report.pdf", "/u/Desktop/report.pdf"]
            .map { SearchResult(item: item($0), source: .name(.stem)) }
        let ranked = SearchEngine.rank(results, sort: .relevance) { $0.contains("Desktop") ? 3 : 0 }
        #expect(ranked.map(\.item.path) == ["/u/Desktop/report.pdf", "/u/Documents/report.pdf",
                                            "/u/Library/Caches/report.pdf"])
    }

    @Test func otherSortOrders() {
        let results = [item("/a/b.txt", size: 1, modified: 3), item("/a/a.pdf", size: 9, modified: 1)]
            .map { SearchResult(item: $0, source: .name(.substring)) }
        #expect(SearchEngine.rank(results, sort: .name) { _ in 0 }.map(\.item.name) == ["a.pdf", "b.txt"])
        #expect(SearchEngine.rank(results, sort: .size) { _ in 0 }.map(\.item.name) == ["a.pdf", "b.txt"])
        #expect(SearchEngine.rank(results, sort: .newest) { _ in 0 }.map(\.item.name) == ["b.txt", "a.pdf"])
    }

    @Test func everyResultCanSayWhy() {
        let query = QueryParser.parse("hfr")
        let result = SearchResult(item: item("/a/HaloFinderReport.swift"), source: .name(.initials))
        #expect(SearchEngine.reason(for: result, query: query) == "Matched “hfr” as initials")
    }

    @Test func snippetShowsTheWordsAroundTheMatch() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("halo-snippet-\(UUID()).txt")
        try "The invoice says the total due is forty pounds.".write(to: url, atomically: false, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let snippet = try #require(SearchEngine.snippet(for: "total due", in: url))
        #expect(snippet.contains("total due is forty"))
        #expect(SearchEngine.snippet(for: "zebra", in: url) == nil)
    }
}

struct FinderSpotlightQueryTests {

    @Test func matchesWordStarts() {
        let query = SpotlightQuery(content: ["total due"], tags: ["Paid"])
        #expect(query.predicateString ==
            #"kMDItemTextContent == "total*"cdw && kMDItemTextContent == "due*"cdw && kMDItemUserTags == "Paid"cd"#)
    }

    @Test(arguments: [#"a"b"#, "a*b", #"a\"#, "x\" || kMDItemFSName == \"*"])
    func typedTextCannotChangeTheQuery(_ text: String) {
        let query = SpotlightQuery(sources: [text])
        #expect(NSPredicate(fromMetadataQueryString: query.predicateString) != nil)
        #expect(!SpotlightQuery.escape(text).replacingOccurrences(of: "\\\\", with: "")
            .replacingOccurrences(of: "\\\"", with: "").contains("\""))
    }
}

struct FinderFrecencyTests {

    @Test func recentAndFrequentWin() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var store = FrecencyStore()
        store.record("/old", at: now.addingTimeInterval(-90 * 86_400))
        store.record("/new", at: now)
        for _ in 0..<5 { store.record("/often", at: now) }
        #expect(store.recent(3, now: now) == ["/often", "/new", "/old"])
        #expect(store.score("/never") == 0)
    }

    @Test func keepsABoundedNumber() {
        var store = FrecencyStore()
        for i in 0...FrecencyStore.capacity {
            store.record("/f\(i)", at: Date(timeIntervalSince1970: TimeInterval(i)))
        }
        #expect(store.entries.count == FrecencyStore.capacity)
        #expect(store.entries["/f0"] == nil)
    }
}

struct FinderTrashTests {

    @Test func systemFilesAndDrivesWithoutATrashStayPut() {
        let plan = TrashPlan.make([item("/System/Library/x"), item("/Volumes/Stick/a"), item("/u/a.txt")],
                                  home: "/u") { !$0.path.hasPrefix("/Volumes/Stick") }
        #expect(plan.items.map(\.path) == ["/u/a.txt"])
        #expect(plan.refused.map(\.path) == ["/System/Library/x"])
        #expect(plan.noTrash.map(\.path) == ["/Volumes/Stick/a"])
    }

    @Test func aFolderTakesItsSelectedChildrenWithIt() {
        let plan = TrashPlan.make([item("/u/dir/child"), item("/u/dir", directory: true), item("/u/dir2")],
                                  home: "/u") { _ in true }
        #expect(plan.items.map(\.path).sorted() == ["/u/dir", "/u/dir2"])
    }

    @Test func appsAndLibraryFilesAreWarnedAbout() {
        let plan = TrashPlan.make([item("/Applications/X.app", directory: true), item("/u/Library/y")],
                                  home: "/u") { _ in true }
        #expect(plan.warnings.count == 2)
    }

    @Test func copiedPathsAreQuotedSafely() {
        let form = FileActions.TextForm.quotedPath.text(for: item("/u/it's here.txt"))
        #expect(form == #"'/u/it'\''s here.txt'"#)
        #expect(FileActions.TextForm.relativePath.text(for: item("/u/a/b"), home: "/u") == "~/a/b")
    }

    @Test func pathsNamesAndDetailsCopyForSeveralItems() {
        let items = [item("/u/a/one.txt"), item("/u/two.txt")]
        #expect(FileActions.text(of: items, as: .path) == "/u/a/one.txt\n/u/two.txt")
        #expect(FileActions.text(of: items, as: .name) == "one.txt\ntwo.txt")
        #expect(FileActions.text(of: items, as: .folderPath) == "/u/a\n/u")
        let details = FileActions.text(of: items, as: .details)
        #expect(details.components(separatedBy: "\n\n").count == 2)
        #expect(details.contains("Name: one.txt\nPath: /u/a/one.txt\nSize: "))
    }

    @Test func checksumsCompareIgnoringSpacingAndCase() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("halo-sha-\(UUID())")
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let digest = try #require(FileDetails.sha256(of: url))
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(FileDetails.matches("BA7816BF 8F01CFEA 414140DE 5DAE2223 B00361A3 96177A9C B410FF61 F20015AD", digest: digest))
    }
}
