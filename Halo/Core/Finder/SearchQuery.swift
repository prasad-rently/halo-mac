import Foundation

// MARK: - SearchQuery  (F-077)
//
// What a typed query means. Operators (FR-S3) and plain-English phrases
// (FR-S7) both become the same visible filters, each of which remembers the
// words it came from so removing its chip removes those words.

enum SearchKind: String, CaseIterable, Sendable {
    case folder, pdf, image, video, audio, document, spreadsheet, presentation, archive, code, app

    var title: String {
        switch self {
        case .folder: return "Folders"
        case .pdf: return "PDF"
        case .image: return "Images"
        case .video: return "Videos"
        case .audio: return "Audio"
        case .document: return "Documents"
        case .spreadsheet: return "Spreadsheets"
        case .presentation: return "Presentations"
        case .archive: return "Archives"
        case .code: return "Code"
        case .app: return "Apps"
        }
    }

    /// Lower-case extensions, without the dot. Empty for folders.
    var extensions: Set<String> {
        switch self {
        case .folder: return []
        case .pdf: return ["pdf"]
        case .image: return ["jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "svg", "raw", "dng", "cr2", "nef", "psd"]
        case .video: return ["mov", "mp4", "m4v", "mkv", "avi", "webm", "mpg", "mpeg", "wmv"]
        case .audio: return ["mp3", "m4a", "wav", "aac", "flac", "aif", "aiff", "ogg"]
        case .document: return ["pdf", "doc", "docx", "pages", "rtf", "txt", "md", "odt"]
        case .spreadsheet: return ["xls", "xlsx", "numbers", "csv", "tsv", "ods"]
        case .presentation: return ["ppt", "pptx", "key", "odp"]
        case .archive: return ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso", "pkg"]
        case .code: return ["swift", "js", "ts", "jsx", "tsx", "py", "rb", "go", "rs", "java", "kt", "c", "h", "m", "mm", "cpp", "hpp", "cs", "php", "sh", "sql", "html", "css", "scss", "json", "yml", "yaml", "toml", "xml"]
        case .app: return ["app"]
        }
    }

    static func named(_ word: String) -> SearchKind? {
        switch word {
        case "folder", "folders", "directory": return .folder
        case "pdf", "pdfs": return .pdf
        case "image", "images", "photo", "photos", "picture", "pictures": return .image
        case "video", "videos", "movie", "movies": return .video
        case "audio", "music", "song", "songs": return .audio
        case "document", "documents", "doc", "docs": return .document
        case "spreadsheet", "spreadsheets": return .spreadsheet
        case "presentation", "presentations", "slides": return .presentation
        case "archive", "archives", "zips": return .archive
        case "code": return .code
        case "app", "apps", "application", "applications": return .app
        default: return nil
        }
    }
}

struct SearchFilter: Identifiable, Sendable, Equatable {
    enum Value: Sendable, Equatable {
        case extensions([String])
        case kind(SearchKind)
        case minSize(Int64)
        case maxSize(Int64)
        case modifiedSince(Date)
        case modifiedBefore(Date)
        case createdSince(Date)
        case createdBefore(Date)
        /// A folder name or path the file must be under.
        case folder(String)
        case tag(String)
        case source(String)
        case content(String)
        case regex(String)
    }

    var value: Value
    var label: String
    /// The words of the query this filter was read from.
    var words: [String]
    /// True when it came from plain English rather than an operator.
    var understood: Bool

    var id: String { words.joined(separator: " ") + "|" + label }
}

struct SearchQuery: Sendable, Equatable {
    /// Every group must match the name; any alternative within a group will do.
    var groups: [[String]] = []
    var excluded: [String] = []
    var filters: [SearchFilter] = []

    var isEmpty: Bool { groups.isEmpty && excluded.isEmpty && filters.isEmpty }

    /// The text typed for names, for highlighting and ranking.
    var nameText: String { groups.compactMap(\.first).joined(separator: " ") }

    var contentTerms: [String] {
        filters.compactMap { if case .content(let text) = $0.value { return text } else { return nil } }
    }
    /// Filters only Spotlight's metadata can answer.
    var needsSpotlight: Bool {
        filters.contains {
            switch $0.value {
            case .tag, .source, .content: return true
            default: return false
            }
        }
    }
}

// MARK: - Parser

enum QueryParser {

    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> SearchQuery {
        var query = SearchQuery()
        let tokens = tokenize(text)
        // Plain English is only read in a phrase: a lone "music" is a name.
        let readEnglish = tokens.filter { !$0.quoted }.count >= 2
        var index = 0
        var joinNext = false

        while index < tokens.count {
            let token = tokens[index]
            let lower = token.text.lowercased()

            if token.quoted {
                append(token.text, to: &query, joining: &joinNext)
                index += 1
                continue
            }
            if token.text == "OR" && !query.groups.isEmpty {
                joinNext = true
                index += 1
                continue
            }
            if lower.count > 1, lower.hasPrefix("-") {
                query.excluded.append(String(token.text.dropFirst()))
                index += 1
                continue
            }
            if let filter = operatorFilter(token.text, now: now, calendar: calendar) {
                query.filters.append(filter)
                index += 1
                continue
            }
            if readEnglish, let (filter, used) = englishFilter(tokens, at: index, now: now, calendar: calendar) {
                query.filters.append(filter)
                index += used
                continue
            }
            // "files" adds nothing once something else has been understood.
            if readEnglish, ["file", "files"].contains(lower), !query.filters.isEmpty {
                index += 1
                continue
            }
            append(token.text, to: &query, joining: &joinNext)
            index += 1
        }
        return query
    }

    /// The query text without the words a removed chip came from.
    static func removing(_ filter: SearchFilter, from text: String) -> String {
        var remaining = filter.words
        var kept: [String] = []
        for token in tokenize(text) {
            if let at = remaining.firstIndex(of: token.text) {
                remaining.remove(at: at)
            } else {
                kept.append(token.quoted ? "\"\(token.text)\"" : token.text)
            }
        }
        return kept.joined(separator: " ")
    }

    // MARK: Tokens

    private struct Token { var text: String; var quoted: Bool }

    /// Splits on spaces; quotes keep a phrase together, also after an operator
    /// (`content:"total due"`).
    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var inQuotes = false
        var startedQuoted = false
        func flush() {
            if !current.isEmpty { tokens.append(Token(text: current, quoted: startedQuoted)) }
            current = ""
            startedQuoted = false
        }
        for character in text {
            if character == "\"" || character == "“" || character == "”" {
                if !inQuotes && current.isEmpty { startedQuoted = true }
                inQuotes.toggle()
                if !inQuotes && startedQuoted { flush() }
            } else if character.isWhitespace && !inQuotes {
                flush()
            } else {
                current.append(character)
            }
        }
        flush()
        return tokens
    }

    private static func append(_ word: String, to query: inout SearchQuery, joining: inout Bool) {
        if joining, !query.groups.isEmpty {
            query.groups[query.groups.count - 1].append(word)
        } else {
            query.groups.append([word])
        }
        joining = false
    }

    // MARK: Operators

    private static func operatorFilter(_ word: String, now: Date, calendar: Calendar) -> SearchFilter? {
        guard let colon = word.firstIndex(of: ":"), colon != word.startIndex else { return nil }
        let name = word[..<colon].lowercased()
        let value = String(word[word.index(after: colon)...])
        guard !value.isEmpty else { return nil }
        func filter(_ v: SearchFilter.Value, _ label: String) -> SearchFilter {
            SearchFilter(value: v, label: label, words: [word], understood: false)
        }
        switch name {
        case "ext":
            let list = value.lowercased().split(separator: ",").map { $0.hasPrefix(".") ? String($0.dropFirst()) : String($0) }
            return filter(.extensions(list), list.map { ".\($0)" }.joined(separator: " "))
        case "kind":
            return SearchKind.named(value.lowercased()).map { filter(.kind($0), $0.title) }
        case "size":
            guard let first = value.first else { return nil }
            let rest = String(value.drop { "<>=".contains($0) })
            guard let bytes = byteCount(rest) else { return nil }
            return first == "<" ? filter(.maxSize(bytes), "Under \(sizeLabel(bytes))")
                                : filter(.minSize(bytes), "Over \(sizeLabel(bytes))")
        case "modified", "created":
            let older = value.hasPrefix(">")
            guard let days = dayCount(String(value.drop { "<>=".contains($0) })),
                  let date = calendar.date(byAdding: .day, value: -days, to: now) else { return nil }
            let title = name == "modified" ? "Changed" : "Created"
            let label = older ? "\(title) over \(days) days ago" : "\(title) in last \(days) days"
            if name == "modified" { return filter(older ? .modifiedBefore(date) : .modifiedSince(date), label) }
            return filter(older ? .createdBefore(date) : .createdSince(date), label)
        case "in": return filter(.folder(value), "In \(value)")
        case "tag": return filter(.tag(value), "Tag \(value)")
        case "from": return filter(.source(value), "From \(value)")
        case "content": return filter(.content(value), "Contains “\(value)”")
        case "regex": return filter(.regex(value), "Regex \(value)")
        default: return nil
        }
    }

    // MARK: Plain English

    private static func englishFilter(_ tokens: [Token], at index: Int, now: Date,
                                      calendar: Calendar) -> (SearchFilter, Int)? {
        func word(_ offset: Int) -> String {
            let i = index + offset
            return i < tokens.count && !tokens[i].quoted ? tokens[i].text.lowercased() : ""
        }
        func filter(_ v: SearchFilter.Value, _ label: String, _ used: Int) -> (SearchFilter, Int) {
            (SearchFilter(value: v, label: label, words: tokens[index..<index + used].map(\.text), understood: true), used)
        }
        let first = word(0)

        if let kind = SearchKind.named(first) { return filter(.kind(kind), kind.title, 1) }

        let startOfToday = calendar.startOfDay(for: now)
        func ago(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: startOfToday) ?? now }
        if first == "today" { return filter(.modifiedSince(startOfToday), "Today", 1) }
        if first == "yesterday" { return filter(.modifiedSince(ago(1)), "Since yesterday", 1) }

        // "from last week", "in the last week", "last week", "this month".
        var offset = 0
        if ["from", "in", "since"].contains(first) { offset = 1 }
        if word(offset) == "the" { offset += 1 }
        if ["last", "past", "this"].contains(word(offset)) {
            let unit = word(offset + 1)
            let days: [String: (Int, String)] = ["week": (7, "Last 7 days"), "month": (30, "Last 30 days"), "year": (365, "Last year")]
            if let (count, label) = days[unit] { return filter(.modifiedSince(ago(count)), label, offset + 2) }
            if let number = Int(unit), let scale = ["days": 1, "day": 1, "weeks": 7, "months": 30][word(offset + 2)] {
                return filter(.modifiedSince(ago(number * scale)), "Last \(number * scale) days", offset + 3)
            }
        }

        // "over 2 mb", "bigger than 500kb", "under 1 gb".
        let larger = ["over", "above"].contains(first) || (["bigger", "larger", "more"].contains(first) && word(1) == "than")
        let smaller = ["under", "below"].contains(first) || (["smaller", "less"].contains(first) && word(1) == "than")
        if larger || smaller {
            var at = word(1) == "than" ? 2 : 1
            var amount = word(at)
            var bytes = byteCount(amount, requiringUnit: true)
            if bytes == nil, Double(amount) != nil {
                amount += word(at + 1)
                bytes = byteCount(amount, requiringUnit: true)
                at += 1
            }
            if let bytes {
                return filter(larger ? .minSize(bytes) : .maxSize(bytes),
                              "\(larger ? "Over" : "Under") \(sizeLabel(bytes))", at + 1)
            }
        }

        if first == "from", word(1) == "airdrop" { return filter(.source("AirDrop"), "From AirDrop", 2) }

        if first == "in" {
            let folders = ["downloads": "Downloads", "documents": "Documents", "desktop": "Desktop", "pictures": "Pictures"]
            if let folder = folders[word(1)] { return filter(.folder(folder), "In \(folder)", 2) }
        }
        return nil
    }

    // MARK: Values

    static func byteCount(_ text: String, requiringUnit: Bool = false) -> Int64? {
        let lower = text.lowercased()
        let units: [(String, Double)] = [("kb", 1e3), ("mb", 1e6), ("gb", 1e9), ("tb", 1e12), ("k", 1e3), ("m", 1e6), ("g", 1e9), ("b", 1)]
        for (suffix, scale) in units where lower.hasSuffix(suffix) {
            guard let number = Double(lower.dropLast(suffix.count)), number >= 0, number < 1e6 else { return nil }
            return Int64(number * scale)
        }
        if requiringUnit { return nil }
        return Int64(lower)
    }

    /// "7d", "2w", "3m", "1y", or a bare number of days.
    private static func dayCount(_ text: String) -> Int? {
        let lower = text.lowercased()
        let scales: [Character: Int] = ["d": 1, "w": 7, "m": 30, "y": 365]
        if let last = lower.last, let scale = scales[last], let number = Int(lower.dropLast()), number >= 0, number < 100_000 {
            return number * scale
        }
        return Int(lower).flatMap { $0 >= 0 && $0 < 100_000 ? $0 : nil }
    }

    static func sizeLabel(_ bytes: Int64) -> String {
        let value = Double(bytes)
        func trim(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
        if value >= 1e9 { return "\(trim(value / 1e9)) GB" }
        if value >= 1e6 { return "\(trim(value / 1e6)) MB" }
        if value >= 1e3 { return "\(trim(value / 1e3)) KB" }
        return "\(bytes) B"
    }
}
