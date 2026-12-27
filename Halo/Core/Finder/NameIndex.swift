import Foundation

// MARK: - NameIndex  (F-077)
//
// Every indexed name, held in flat arrays so a keystroke can scan them all on
// every core. SQLite (`FileIndexStore`) is only the persisted copy: spike S1
// found that SQL name search cannot meet the per-keystroke target at this
// size, and cannot match subsequences or initials at all.
//
// Not thread safe on its own: `FileIndex` (an actor) owns it.

/// One row as stored.
struct IndexRow: Sendable, Equatable {
    var id: Int32
    var directory: Int32
    var name: String
    var size: Int64
    var modified: Int64
    var created: Int64
    var flags: IndexFlags
}

struct IndexFlags: OptionSet, Sendable {
    let rawValue: UInt8
    static let directory = IndexFlags(rawValue: 1)
    static let hidden = IndexFlags(rawValue: 2)
    static let cloudOnly = IndexFlags(rawValue: 4)
    static let symlink = IndexFlags(rawValue: 8)
    fileprivate static let removed = IndexFlags(rawValue: 128)
}

/// How a name matched, best first.
enum MatchQuality: Int, Comparable, Sendable {
    case exact, stem, prefix, wordStart, substring, initials, subsequence, typo, filterOnly
    static func < (a: MatchQuality, b: MatchQuality) -> Bool { a.rawValue < b.rawValue }
}

struct NameMatch: Sendable {
    var id: Int32
    var quality: MatchQuality
    var score: Int
}

struct NameIndex {

    private var ids: [Int32] = []          // ascending: rows are only appended
    private var directories: [Int32] = []
    private var sizes: [Int64] = []
    private var modified: [UInt32] = []  // seconds since 1970, clamped
    private var created: [UInt32] = []
    private var flags: [IndexFlags] = []
    private var bytes: [UInt8] = []        // folded names, back to back
    private var offsets: [UInt32] = [0]
    private var initials: [UInt8] = []     // "hfr" for HaloFinderReport
    private var initialOffsets: [UInt32] = [0]
    private var removedCount = 0

    var count: Int { ids.count - removedCount }
    /// Worth rebuilding once a quarter of the rows are dead.
    var needsCompaction: Bool { removedCount > 10_000 && removedCount * 4 > ids.count }

    mutating func reserve(_ n: Int) {
        ids.reserveCapacity(n); directories.reserveCapacity(n); sizes.reserveCapacity(n)
        modified.reserveCapacity(n); created.reserveCapacity(n); flags.reserveCapacity(n)
        offsets.reserveCapacity(n + 1); initialOffsets.reserveCapacity(n + 1)
        bytes.reserveCapacity(n * 22)
    }

    /// `row.id` must be larger than every id already present.
    mutating func append(_ row: IndexRow) {
        precondition(row.id > (ids.last ?? 0), "index rows must arrive in id order")
        ids.append(row.id)
        directories.append(row.directory)
        sizes.append(row.size)
        modified.append(Self.seconds(row.modified))
        created.append(Self.seconds(row.created))
        flags.append(row.flags)
        Self.fold(row.name, into: &bytes)
        offsets.append(UInt32(clamping: bytes.count))
        Self.initials(of: row.name, into: &initials)
        initialOffsets.append(UInt32(clamping: initials.count))
    }

    mutating func remove(id: Int32) {
        var low = 0, high = ids.count
        while low < high {
            let mid = (low + high) / 2
            if ids[mid] < id { low = mid + 1 } else { high = mid }
        }
        guard low < ids.count, ids[low] == id, !flags[low].contains(.removed) else { return }
        flags[low].insert(.removed)
        removedCount += 1
    }

    private static func seconds(_ value: Int64) -> UInt32 { UInt32(clamping: value) }

    // MARK: Folding

    /// Lower case, accents removed, so "resume" finds "Résumé".
    static func fold(_ name: String, into out: inout [UInt8]) {
        var ascii = true
        for byte in name.utf8 where byte >= 0x80 { ascii = false; break }
        if ascii {
            for byte in name.utf8 { out.append(byte >= 65 && byte <= 90 ? byte + 32 : byte) }
        } else {
            out.append(contentsOf: name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
        }
    }

    static func fold(_ name: String) -> [UInt8] {
        var out: [UInt8] = []
        fold(name, into: &out)
        return out
    }

    /// First letter of each word: capitals in camelCase, and after - _ . space.
    static func initials(of name: String, into out: inout [UInt8]) {
        let start = out.count
        var previous: UInt8 = 0x20
        for byte in name.utf8 {
            let isUpper = byte >= 65 && byte <= 90
            let isLower = byte >= 97 && byte <= 122
            let isDigit = byte >= 48 && byte <= 57
            let afterBreak = previous == 0x20 || previous == 0x2D || previous == 0x5F || previous == 0x2E
            let hump = isUpper && previous >= 97 && previous <= 122
            if (isUpper || isLower || isDigit) && (afterBreak || hump) {
                out.append(isUpper ? byte + 32 : byte)
                if out.count - start == 12 { break }
            }
            previous = byte
        }
        // A single word's initial matches nothing useful.
        if out.count - start < 2 { out.removeSubrange(start...) }
    }

    // MARK: Search

    /// Which matches are kept when there are more than `limit`.
    enum Order: Sendable { case relevance, newest, largest }

    struct Criteria: Sendable {
        /// All groups must match; any alternative within a group will do. Folded.
        var groups: [[[UInt8]]] = []
        var excluded: [[UInt8]] = []
        /// Name must end with one of these (".pdf"), when not empty.
        var suffixes: [[UInt8]] = []
        var foldersOnly = false
        var includeFolderSuffixes = false
        var minSize: Int64?
        var maxSize: Int64?
        var modifiedSince: Int64?
        var modifiedBefore: Int64?
        var createdSince: Int64?
        var createdBefore: Int64?
        var includeHidden = false
        /// Only rows in these folders, when set.
        var allowedDirectories: Set<Int32>?
        /// Rows in these folders are left out.
        var hiddenDirectories: Set<Int32> = []
        /// Rows in these folders are always left out (a disconnected drive).
        var offlineDirectories: Set<Int32> = []
        var subsequence = true
        /// Also allow one wrong, missing or extra letter.
        var allowTypo = false
        var limit = 200
        var order = Order.relevance
        /// Tested against the folded (lower-case) name.
        var regex: NSRegularExpression?
    }

    struct Matches: Sendable {
        var total: Int
        var best: [NameMatch]
    }

    /// One typed word, prepared once per search so the per-name loop allocates
    /// nothing.
    private struct Needle {
        let bytes: UnsafeBufferPointer<UInt8>
        let isWildcard: Bool
        /// Bit positions of each byte value, for the one-edit match.
        let masks: UnsafeBufferPointer<UInt64>?
    }

    /// The columns as raw pointers: threads share them without reference counting.
    private struct Columns {
        let ids: UnsafeBufferPointer<Int32>
        let directories: UnsafeBufferPointer<Int32>
        let sizes: UnsafeBufferPointer<Int64>
        let modified: UnsafeBufferPointer<UInt32>
        let created: UnsafeBufferPointer<UInt32>
        let flags: UnsafeBufferPointer<IndexFlags>
        let bytes: UnsafeBufferPointer<UInt8>
        let offsets: UnsafeBufferPointer<UInt32>
        let initials: UnsafeBufferPointer<UInt8>
        let initialOffsets: UnsafeBufferPointer<UInt32>
    }

    func search(_ criteria: Criteria) -> Matches {
        let n = ids.count
        guard n > 0 else { return Matches(total: 0, best: []) }

        var allocations: [UnsafeMutableRawBufferPointer] = []
        defer { allocations.forEach { $0.deallocate() } }
        func copy<T>(_ values: [T]) -> UnsafeBufferPointer<T> {
            let raw = UnsafeMutableRawBufferPointer.allocate(
                byteCount: max(1, values.count) * MemoryLayout<T>.stride, alignment: 16)
            allocations.append(raw)
            let typed = raw.bindMemory(to: T.self)
            _ = typed.initialize(from: values)
            return UnsafeBufferPointer(start: typed.baseAddress, count: values.count)
        }
        func needle(_ word: [UInt8]) -> Needle {
            var masks: UnsafeBufferPointer<UInt64>?
            if criteria.allowTypo && word.count >= 4 && word.count < 63 {
                var table = [UInt64](repeating: 0, count: 256)
                for (i, byte) in word.enumerated() { table[Int(byte)] |= 1 << UInt64(i) }
                masks = copy(table)
            }
            return Needle(bytes: copy(word), isWildcard: word.contains(0x2A) || word.contains(0x3F), masks: masks)
        }
        let groups = copy(criteria.groups.map { copy($0.map(needle)) })
        let excluded = copy(criteria.excluded.map { copy($0) })
        let suffixes = copy(criteria.suffixes.map { copy($0) })

        let slices = n < 20_000 ? 1 : ProcessInfo.processInfo.activeProcessorCount * 2
        let per = (n + slices - 1) / slices
        var results = [Matches](repeating: Matches(total: 0, best: []), count: slices)
        ids.withUnsafeBufferPointer { ids in
        directories.withUnsafeBufferPointer { directories in
        sizes.withUnsafeBufferPointer { sizes in
        modified.withUnsafeBufferPointer { modified in
        created.withUnsafeBufferPointer { created in
        flags.withUnsafeBufferPointer { flags in
        bytes.withUnsafeBufferPointer { bytes in
        offsets.withUnsafeBufferPointer { offsets in
        initials.withUnsafeBufferPointer { initials in
        initialOffsets.withUnsafeBufferPointer { initialOffsets in
            let columns = Columns(ids: ids, directories: directories, sizes: sizes, modified: modified,
                                  created: created, flags: flags, bytes: bytes, offsets: offsets,
                                  initials: initials, initialOffsets: initialOffsets)
            results.withUnsafeMutableBufferPointer { out in
                DispatchQueue.concurrentPerform(iterations: slices) { slice in
                    let range = min(n, slice * per) ..< min(n, (slice + 1) * per)
                    out[slice] = Self.scan(range, columns, criteria, groups, excluded, suffixes)
                }
            }
        }}}}}}}}}}
        var best = results.flatMap(\.best)
        best.sort { ($0.score, $0.id) < ($1.score, $1.id) }
        if best.count > criteria.limit { best.removeSubrange(criteria.limit...) }
        return Matches(total: results.reduce(0) { $0 + $1.total }, best: best)
    }

    private static func scan(_ range: Range<Int>, _ col: Columns, _ c: Criteria,
                             _ groups: UnsafeBufferPointer<UnsafeBufferPointer<Needle>>,
                             _ excluded: UnsafeBufferPointer<UnsafeBufferPointer<UInt8>>,
                             _ suffixes: UnsafeBufferPointer<UnsafeBufferPointer<UInt8>>) -> Matches {
        var total = 0
        var best: [NameMatch] = []
        best.reserveCapacity(c.limit + 1)
        guard let base = col.bytes.baseAddress else { return Matches(total: 0, best: []) }

        // Optionals and set emptiness are read once, not once per name.
        let minSize = c.minSize ?? Int64.min, maxSize = c.maxSize ?? Int64.max
        let sizeFiltered = c.minSize != nil || c.maxSize != nil
        let modifiedFrom = c.modifiedSince.map(seconds) ?? 0
        let modifiedTo = c.modifiedBefore.map(seconds) ?? UInt32.max
        let createdFrom = c.createdSince.map(seconds) ?? 0
        let createdTo = c.createdBefore.map(seconds) ?? UInt32.max
        let checkOffline = !c.offlineDirectories.isEmpty
        let checkHiddenFolders = !c.includeHidden && !c.hiddenDirectories.isEmpty
        let scoped = c.allowedDirectories != nil
        // With nothing typed there is no relevance to rank by: newest first.
        let order: Order = c.order == .relevance && groups.isEmpty ? .newest : c.order

        for i in range {
            let f = col.flags[i]
            if f.contains(.removed) { continue }
            if !c.includeHidden && f.contains(.hidden) { continue }
            if checkHiddenFolders && c.hiddenDirectories.contains(col.directories[i]) { continue }
            if checkOffline && c.offlineDirectories.contains(col.directories[i]) { continue }
            if scoped && c.allowedDirectories?.contains(col.directories[i]) != true { continue }
            let isFolder = f.contains(.directory)
            if c.foldersOnly && !isFolder { continue }
            if sizeFiltered && (isFolder || col.sizes[i] < minSize || col.sizes[i] > maxSize) { continue }
            if col.modified[i] < modifiedFrom || col.modified[i] >= modifiedTo { continue }
            if col.created[i] < createdFrom || col.created[i] >= createdTo { continue }

            let start = Int(col.offsets[i])
            let name = UnsafeBufferPointer(start: base + start, count: Int(col.offsets[i + 1]) - start)
            if !suffixes.isEmpty {
                if isFolder && !c.includeFolderSuffixes { continue }
                var ends = false
                for s in 0..<suffixes.count where hasSuffix(name, suffixes[s]) { ends = true; break }
                if !ends { continue }
            }
            var rejected = false
            for e in 0..<excluded.count where find(excluded[e], in: name) != nil { rejected = true; break }
            if rejected { continue }
            if let regex = c.regex {
                // Last and only when asked: it builds a String per name.
                let text = String(decoding: name, as: UTF8.self)
                if regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil { continue }
            }

            var quality = MatchQuality.filterOnly
            var extra = 0
            var matched = true
            for g in 0..<groups.count {
                var found: (MatchQuality, Int)?
                let group = groups[g]
                for a in 0..<group.count {
                    if let m = match(group[a], name: name, row: i, col, c.subsequence),
                       found == nil || m.0 < found!.0 {
                        found = m
                    }
                }
                guard let found else { matched = false; break }
                // The weakest word decides how good the whole match is.
                quality = g == 0 ? found.0 : max(quality, found.0)
                extra += found.1
            }
            if !matched { continue }
            total += 1

            let score: Int
            switch order {
            case .relevance: score = quality.rawValue * 100_000 + min(extra, 999) * 100 + min(name.count, 99)
            case .newest: score = Int(UInt32.max - col.modified[i])
            case .largest: score = Int.max - Int(clamping: col.sizes[i])
            }
            if best.count < c.limit || score < best[best.count - 1].score {
                var low = 0, high = best.count
                while low < high {
                    let mid = (low + high) / 2
                    if best[mid].score <= score { low = mid + 1 } else { high = mid }
                }
                best.insert(NameMatch(id: col.ids[i], quality: quality, score: score), at: low)
                if best.count > c.limit { best.removeLast() }
            }
        }
        return Matches(total: total, best: best)
    }

    /// Quality and a penalty (position or spread) for one word.
    private static func match(_ needle: Needle, name: UnsafeBufferPointer<UInt8>, row: Int,
                              _ col: Columns, _ subsequence: Bool) -> (MatchQuality, Int)? {
        let word = needle.bytes
        if needle.isWildcard { return wildcard(word, name) ? (.substring, 0) : nil }
        if let at = find(word, in: name) {
            if at == 0 {
                if word.count == name.count { return (.exact, 0) }
                if name[word.count] == 0x2E {
                    var moreDots = false
                    for i in (word.count + 1)..<name.count where name[i] == 0x2E { moreDots = true; break }
                    if !moreDots { return (.stem, 0) }
                }
                return (.prefix, 0)
            }
            let before = name[at - 1]
            let boundary = before == 0x20 || before == 0x2D || before == 0x5F || before == 0x2E || before == 0x28
            return (boundary ? .wordStart : .substring, at)
        }
        let start = Int(col.initialOffsets[row]), length = Int(col.initialOffsets[row + 1]) - start
        if word.count >= 2 && length >= word.count {
            var i = 0
            while i < word.count && col.initials[start + i] == word[i] { i += 1 }
            if i == word.count { return (.initials, length - word.count) }
        }
        if subsequence && word.count >= 3 && word.count <= name.count {
            var k = 0, first = -1, j = 0
            while j < name.count && k < word.count {
                if name[j] == word[k] {
                    if k == 0 { first = j }
                    k += 1
                }
                j += 1
            }
            // Letters scattered over a whole sentence are noise, not a match.
            if k == word.count && j - first <= word.count * 3 { return (.subsequence, j - first - word.count) }
        }
        if let masks = needle.masks, withinOneEdit(length: word.count, masks: masks, name) {
            return (.typo, 0)
        }
        return nil
    }

    // MARK: Byte matching

    static func find(_ needle: UnsafeBufferPointer<UInt8>, in name: UnsafeBufferPointer<UInt8>) -> Int? {
        let length = needle.count
        guard length > 0, length <= name.count else { return nil }
        let first = needle[0]
        var i = 0
        let last = name.count - length
        // Names are short: a plain loop beats the set-up cost of memmem.
        while i <= last {
            if name[i] == first {
                var j = 1
                while j < length && name[i + j] == needle[j] { j += 1 }
                if j == length { return i }
            }
            i += 1
        }
        return nil
    }

    static func hasSuffix(_ name: UnsafeBufferPointer<UInt8>, _ suffix: UnsafeBufferPointer<UInt8>) -> Bool {
        let start = name.count - suffix.count
        // ".pdf" alone is a hidden file called "pdf", not a PDF.
        guard start > 0 else { return false }
        for i in 0..<suffix.count where name[start + i] != suffix[i] { return false }
        return true
    }

    /// `*` and `?` over the whole name.
    static func wildcard(_ pattern: UnsafeBufferPointer<UInt8>, _ name: UnsafeBufferPointer<UInt8>) -> Bool {
        var p = 0, n = 0, star = -1, resume = 0
        while n < name.count {
            if p < pattern.count && (pattern[p] == 0x3F || pattern[p] == name[n]) {
                p += 1; n += 1
            } else if p < pattern.count && pattern[p] == 0x2A {
                star = p; resume = n; p += 1
            } else if star >= 0 {
                p = star + 1; resume += 1; n = resume
            } else {
                return false
            }
        }
        while p < pattern.count && pattern[p] == 0x2A { p += 1 }
        return p == pattern.count
    }

    /// Bitap: does the word described by `masks` occur somewhere with at most
    /// one wrong, extra or missing letter, or two neighbouring letters swapped?
    static func withinOneEdit(length: Int, masks: UnsafeBufferPointer<UInt64>,
                              _ name: UnsafeBufferPointer<UInt8>) -> Bool {
        let goal: UInt64 = 1 << UInt64(length - 1)
        var exact: UInt64 = 0, one: UInt64 = 0, swapPending: UInt64 = 0
        for byte in name {
            let mask = masks[Int(byte)]
            let previousExact = exact, previousOne = one
            exact = ((previousExact << 1) | 1) & mask
            let substituted = (previousExact << 1) | 1
            let extraLetter = previousExact
            let missingLetter = (exact << 1) | 1
            // Swapped pair: this byte was expected one place later, or earlier.
            let swapStarts = ((previousExact << 1) | 1) & (mask >> 1)
            let swapEnds = swapPending & mask
            one = (((previousOne << 1) | 1) & mask) | substituted | extraLetter | missingLetter | (swapEnds << 1)
            swapPending = swapStarts
            if (exact | one) & goal != 0 { return true }
        }
        return false
    }
}
