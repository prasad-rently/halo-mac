import Foundation

// MARK: - SpotlightSearcher  (F-077)
//
// The questions only Spotlight can answer: text inside files, tags and where a
// file came from. Spike S2: word-prefix predicates give first results in
// milliseconds where substring ones take a second, and a broad word can take
// over 20 s to finish, so a query is stopped at a time limit and keeps what it
// has.

struct SpotlightQuery: Sendable, Equatable {
    var content: [String] = []
    var tags: [String] = []
    var sources: [String] = []

    var isEmpty: Bool { content.isEmpty && tags.isEmpty && sources.isEmpty }

    /// Metadata query syntax. Typed text is escaped, so it cannot change the
    /// query's structure.
    var predicateString: String {
        var parts: [String] = []
        for phrase in content {
            // Each word of a phrase must start a word in the text.
            for word in phrase.split(whereSeparator: \.isWhitespace) {
                parts.append("kMDItemTextContent == \"\(Self.escape(String(word)))*\"cdw")
            }
        }
        parts += tags.map { "kMDItemUserTags == \"\(Self.escape($0))\"cd" }
        parts += sources.map { "kMDItemWhereFroms == \"*\(Self.escape($0))*\"cd" }
        return parts.joined(separator: " && ")
    }

    static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            if "\\\"*?'".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }
}

@MainActor
final class SpotlightSearcher {

    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var finish: (([String]) -> Void)?

    /// Paths of matching files under `scopes`, newest search wins: starting a
    /// search ends the one before it.
    func search(_ request: SpotlightQuery, scopes: [String], limit: Int = 200,
                timeout: TimeInterval = 4) async -> [String] {
        cancel()
        guard !request.isEmpty, !scopes.isEmpty,
              let predicate = NSPredicate(fromMetadataQueryString: request.predicateString) else { return [] }
        let query = NSMetadataQuery()
        query.predicate = predicate
        query.searchScopes = scopes.map { URL(fileURLWithPath: $0, isDirectory: true) }
        query.notificationBatchingInterval = 0.1
        self.query = query

        return await withCheckedContinuation { continuation in
            var done = false
            let complete: ([String]) -> Void = { paths in
                guard !done else { return }
                done = true
                continuation.resume(returning: paths)
            }
            finish = complete
            observer = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop(limit: limit) }
            }
            guard query.start() else { complete([]); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak query] in
                MainActor.assumeIsolated {
                    if let self, let query, self.query === query { self.stop(limit: limit) }
                }
            }
        }
    }

    func cancel() {
        stop(limit: 0)
    }

    private func stop(limit: Int) {
        guard let query else { return }
        query.disableUpdates()
        var paths: [String] = []
        for i in 0..<min(query.resultCount, limit) {
            if let item = query.result(at: i) as? NSMetadataItem,
               let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                paths.append(path)
            }
        }
        query.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        self.query = nil
        finish?(paths)
        finish = nil
    }
}
