import Foundation

// MARK: - SearchEngine  (F-077)
//
// Turns a typed query into ranked results: names from Halo's index first,
// text/tag/origin matches from Spotlight after. Each result can say why it is
// there, and an empty result can say what was left out.

enum SearchScope: Sendable, Equatable {
    /// Every chosen place.
    case everywhere
    case home
    case folder(String)
}

enum ResultSort: String, CaseIterable, Sendable {
    case relevance, newest, name, size, kind

    var title: String {
        switch self {
        case .relevance: return "Relevance"
        case .newest: return "Newest"
        case .name: return "Name"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
}

struct SearchRequest: Sendable, Equatable {
    var text = ""
    var scope = SearchScope.everywhere
    var includeHidden = false
    var sort = ResultSort.relevance
}

struct SearchResult: Identifiable, Sendable, Equatable {
    enum Source: Sendable, Equatable {
        case name(MatchQuality)
        /// Found by Spotlight, with the line of text around the match if known.
        case spotlight(snippet: String?)
        case recent
    }

    var item: IndexedItem
    var source: Source
    /// Words to highlight in the name.
    var highlights: [String] = []
    var reason = ""

    var id: String { item.path }
}

/// Why a search found little, and what would widen it (FR-S8).
struct SearchDiagnosis: Sendable, Equatable {
    /// Matches among hidden files, when the toggle is off.
    var hiddenMatches = 0
    /// Matches if the folder scope were dropped.
    var matchesElsewhere = 0
    /// Matches on the typed name alone, ignoring every filter.
    var matchesWithoutFilters = 0
    var indexIncomplete = false
    var offlineRoots: [String] = []
    var skippedFolderNames: [String] = []
    var unreadableFolders = 0
    var needsFullDiskAccess = false
}

struct SearchOutcome: Sendable, Equatable {
    var query = SearchQuery()
    var names: [SearchResult] = []
    var contents: [SearchResult] = []
    var total = 0
    var seconds: Double = 0

    var all: [SearchResult] { names + contents }
}

enum SearchEngine {

    static let limit = 200

    /// What the name index is asked for. Nil when only Spotlight can answer.
    static func criteria(for query: SearchQuery, request: SearchRequest) -> (NameIndex.Criteria, [String])? {
        var c = NameIndex.Criteria()
        c.limit = limit
        c.includeHidden = request.includeHidden
        c.groups = query.groups.map { $0.map(NameIndex.fold) }.filter { !$0.allSatisfy(\.isEmpty) }
        c.excluded = query.excluded.map(NameIndex.fold)
        c.order = request.sort == .newest ? .newest : request.sort == .size ? .largest : .relevance

        var scopes: [String] = []
        switch request.scope {
        case .everywhere: break
        case .home: scopes.append(NSHomeDirectory())
        case .folder(let path): scopes.append(path)
        }
        var kinds: Set<String> = []
        var folderKind = false
        for filter in query.filters {
            switch filter.value {
            case .extensions(let list): kinds.formUnion(list); c.includeFolderSuffixes = true
            case .kind(.folder): folderKind = true
            case .kind(let kind):
                kinds.formUnion(kind.extensions)
                if kind == .app { c.includeFolderSuffixes = true }
            case .minSize(let v): c.minSize = v
            case .maxSize(let v): c.maxSize = v
            case .modifiedSince(let d): c.modifiedSince = Int64(d.timeIntervalSince1970)
            case .modifiedBefore(let d): c.modifiedBefore = Int64(d.timeIntervalSince1970)
            case .createdSince(let d): c.createdSince = Int64(d.timeIntervalSince1970)
            case .createdBefore(let d): c.createdBefore = Int64(d.timeIntervalSince1970)
            case .folder(let f): scopes.append(f)
            case .regex(let pattern):
                c.regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
                if c.regex == nil { return nil }
            case .tag, .source, .content: return nil
            }
        }
        c.foldersOnly = folderKind && kinds.isEmpty
        c.suffixes = kinds.sorted().map { NameIndex.fold("." + $0) }
        return (c, scopes)
    }

    /// Whether a file found by Spotlight also satisfies the other filters.
    static func passes(_ item: IndexedItem, query: SearchQuery, request: SearchRequest) -> Bool {
        if item.isHidden && !request.includeHidden { return false }
        let name = String(decoding: NameIndex.fold(item.name), as: UTF8.self)
        let words = query.groups.allSatisfy { group in
            group.contains { name.contains(String(decoding: NameIndex.fold($0), as: UTF8.self)) }
        }
        if !words { return false }
        if query.excluded.contains(where: { name.contains(String(decoding: NameIndex.fold($0), as: UTF8.self)) }) { return false }
        let ext = (item.name as NSString).pathExtension.lowercased()
        var kinds: Set<String> = []
        for filter in query.filters {
            switch filter.value {
            case .extensions(let list): kinds.formUnion(list)
            case .kind(.folder): if !item.isDirectory { return false }
            case .kind(let kind): kinds.formUnion(kind.extensions)
            case .minSize(let v): if item.isDirectory || item.size < v { return false }
            case .maxSize(let v): if item.isDirectory || item.size > v { return false }
            case .modifiedSince(let d): if item.modified < d { return false }
            case .modifiedBefore(let d): if item.modified >= d { return false }
            case .createdSince(let d): if item.created < d { return false }
            case .createdBefore(let d): if item.created >= d { return false }
            case .folder(let folder):
                let wanted = (folder as NSString).expandingTildeInPath
                let parts = item.parentPath.lowercased().split(separator: "/")
                if wanted.hasPrefix("/") { if !(item.parentPath + "/").hasPrefix(wanted + "/") { return false } }
                else if !parts.contains(Substring(wanted.lowercased())) { return false }
            default: break
            }
        }
        return kinds.isEmpty || kinds.contains(ext)
    }

    /// Orders by how well it matched, then how often the user opens it, then
    /// whether it sits somewhere a person keeps files.
    static func rank(_ results: [SearchResult], sort: ResultSort,
                     frecency: (String) -> Double) -> [SearchResult] {
        switch sort {
        case .relevance:
            let keyed = results.enumerated().map { offset, result -> (SearchResult, Double) in
                var score = 0.0
                if case .name(let quality) = result.source { score = Double(quality.rawValue) * 10 }
                score -= min(frecency(result.item.path), 9)
                score += locationPenalty(result.item.path)
                return (result, score + Double(offset) / 10_000)
            }
            return keyed.sorted { $0.1 < $1.1 }.map(\.0)
        case .newest: return results.sorted { $0.item.modified > $1.item.modified }
        case .size: return results.sorted { $0.item.size > $1.item.size }
        case .name:
            return results.sorted { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
        case .kind:
            return results.sorted {
                let a = ($0.item.name as NSString).pathExtension.lowercased()
                let b = ($1.item.name as NSString).pathExtension.lowercased()
                return a == b ? $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending : a < b
            }
        }
    }

    /// Caches, build output and app internals rank below people's own folders.
    static func locationPenalty(_ path: String) -> Double {
        var penalty = 0.0
        for part in ["/Library/", "/Caches/", "/node_modules/", "/DerivedData/", "/.build/", ".app/"]
        where path.contains(part) {
            penalty += 3
        }
        return min(penalty, 6) + Double(min(path.filter { $0 == "/" }.count, 20)) * 0.1
    }

    static func reason(for result: SearchResult, query: SearchQuery) -> String {
        let word = query.nameText
        switch result.source {
        case .recent: return "Opened recently from Halo"
        case .spotlight(let snippet):
            if let content = query.contentTerms.first { return "“\(content)” is in the file’s text\(snippet == nil ? "" : " · " + snippet!)" }
            return "Matched by Spotlight’s tag or origin data"
        case .name(let quality):
            switch quality {
            case .exact, .stem: return "The name is “\(word)”"
            case .prefix: return "The name starts with “\(word)”"
            case .wordStart, .substring: return "Matched “\(word)” in the name"
            case .initials: return "Matched “\(word)” as initials"
            case .subsequence: return "The letters of “\(word)” appear in order in the name"
            case .typo: return "One letter away from “\(word)”"
            case .filterOnly: return "Matches the filters"
            }
        }
    }

    /// The words around the first place `phrase` occurs in the file's text.
    static func snippet(for phrase: String, in url: URL, maxBytes: Int = 10_000_000) -> String? {
        guard let parser = DocumentParsers.parser(forExtension: url.pathExtension),
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxBytes,
              let document = try? parser.parse(url) else { return nil }
        let first = phrase.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? phrase
        for section in document.sections {
            let text = section.text
            guard let hit = text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive])
                    ?? text.range(of: first, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            let from = text.index(hit.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
            let to = text.index(hit.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
            let excerpt = text[from..<to].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return "…\(excerpt)…"
        }
        return nil
    }
}

// MARK: - Frecency

/// What the user opens through Halo, weighted towards recent use (FR-S5).
/// Paths are private: stored beside the index, never synced.
struct FrecencyStore: Sendable {
    struct Entry: Codable, Sendable, Equatable { var count: Int; var last: Date }

    private(set) var entries: [String: Entry] = [:]
    static let capacity = 500

    mutating func record(_ path: String, at date: Date = Date()) {
        var entry = entries[path] ?? Entry(count: 0, last: date)
        entry.count += 1
        entry.last = date
        entries[path] = entry
        if entries.count > Self.capacity, let oldest = entries.min(by: { $0.value.last < $1.value.last }) {
            entries[oldest.key] = nil
        }
    }

    func score(_ path: String, now: Date = Date()) -> Double {
        guard let entry = entries[path] else { return 0 }
        let days = max(0, now.timeIntervalSince(entry.last) / 86_400)
        return Double(min(entry.count, 20)) * pow(0.5, days / 14) + 1 / (1 + days)
    }

    func recent(_ limit: Int, now: Date = Date()) -> [String] {
        entries.keys.sorted { score($0, now: now) > score($1, now: now) }.prefix(limit).map { $0 }
    }

    init() {}

    init(contentsOf url: URL) {
        entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: url))) ?? [:]
    }

    func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
