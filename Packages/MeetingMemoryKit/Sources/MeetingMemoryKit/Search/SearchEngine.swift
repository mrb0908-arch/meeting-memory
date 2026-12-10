import Foundation

public struct SearchFilter: Sendable, Equatable {
    public var meetingIDs: Set<UUID>?
    public var from: Date?
    public var to: Date?
    public var sources: Set<MeetingSource>?

    public init(meetingIDs: Set<UUID>? = nil, from: Date? = nil, to: Date? = nil, sources: Set<MeetingSource>? = nil) {
        self.meetingIDs = meetingIDs
        self.from = from
        self.to = to
        self.sources = sources
    }

    func allows(_ meeting: Meeting) -> Bool {
        if let meetingIDs, !meetingIDs.contains(meeting.id) { return false }
        if let from, meeting.date < from { return false }
        if let to, meeting.date > to { return false }
        if let sources, !sources.contains(meeting.source) { return false }
        return true
    }
}

public struct SearchHit: Identifiable, Hashable, Sendable {
    public var segmentID: Int64
    public var meetingID: UUID
    public var meetingTitle: String
    public var meetingDate: Date
    public var start: TimeInterval
    public var speakerName: String
    public var text: String
    public var score: Double
    public var isKeywordMatch: Bool
    public var isPhraseMatch: Bool
    public var similarity: Float
    /// Query words found in `text`, for highlighting.
    public var matchedWords: [String]

    public var id: Int64 { segmentID }
}

/// Hybrid search over every transcript line: SQLite FTS5 (BM25) for words and phrases, plus
/// on-device embeddings for meaning, fused with reciprocal-rank fusion.
public final class SearchEngine: @unchecked Sendable {
    public let store: MeetingStore
    public let embedder: any TextEmbedder

    private let cacheLock = NSLock()
    private var vectorCache: [(segmentID: Int64, meetingID: UUID, vector: [Float])]?

    /// Tuning knobs (exposed for tests).
    public var rrfK: Double = 60
    public var keywordWeight: Double = 1.0
    public var semanticWeight: Double = 0.8
    public var minimumSimilarity: Float = 0.3

    public init(store: MeetingStore, embedder: any TextEmbedder) {
        self.store = store
        self.embedder = embedder
    }

    public func invalidateCache() {
        cacheLock.lock()
        vectorCache = nil
        cacheLock.unlock()
    }

    private func vectors() throws -> [(segmentID: Int64, meetingID: UUID, vector: [Float])] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let vectorCache { return vectorCache }
        let loaded = try store.allSegmentEmbeddings()
        vectorCache = loaded
        return loaded
    }

    // MARK: Indexing

    /// Text used to embed a line: the line plus a little of its neighbours for context.
    static func contextText(for segments: [TranscriptSegment], at index: Int) -> String {
        var parts: [String] = []
        if index > 0 { parts.append(String(segments[index - 1].text.suffix(160))) }
        parts.append(segments[index].text)
        parts.append(segments[index].text) // weight the line itself
        if index + 1 < segments.count { parts.append(String(segments[index + 1].text.prefix(160))) }
        return parts.joined(separator: " ")
    }

    /// Computes and stores vectors for every line of a meeting.
    public func index(meetingID: UUID) throws {
        let segments = try store.segments(meetingID: meetingID)
        var vectors: [(segmentID: Int64, vector: [Float])] = []
        for index in segments.indices {
            vectors.append((segments[index].id, embedder.embed(Self.contextText(for: segments, at: index))))
        }
        try store.setEmbeddings(vectors)
        invalidateCache()
    }

    /// Re-embeds everything if the embedder changed since the library was indexed.
    public func reindexIfNeeded() throws {
        let stored = try store.metadata("embedder")
        if stored != embedder.identifier {
            for meeting in try store.meetings() where meeting.status == .ready {
                try index(meetingID: meeting.id)
            }
            try store.setMetadata("embedder", embedder.identifier)
        } else {
            for meetingID in try store.segmentIDsMissingEmbeddings() {
                try index(meetingID: meetingID)
            }
        }
    }

    // MARK: Query

    static func queryWords(_ query: String) -> [String] {
        TextTools.words(query).filter { $0.count > 1 || Int($0) != nil }
    }

    /// FTS5 query: every word must appear; the last word also matches as a prefix.
    static func ftsQuery(_ words: [String], requireAll: Bool) -> String {
        guard !words.isEmpty else { return "" }
        let quoted = words.enumerated().map { index, word -> String in
            let escaped = word.replacingOccurrences(of: "\"", with: "")
            return index == words.count - 1 && escaped.count >= 3 ? "\"\(escaped)\"*" : "\"\(escaped)\""
        }
        return quoted.joined(separator: requireAll ? " AND " : " OR ")
    }

    public func search(_ query: String, filter: SearchFilter = SearchFilter(), limit: Int = 40) throws -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let allWords = Self.queryWords(trimmed)
        let contentWords = allWords.filter { !TextTools.stopWords.contains($0) }
        let keywordWords = contentWords.isEmpty ? allWords : contentWords

        // 1. Keyword ranking (all words first, then any word).
        var keywordRanks: [Int64: Int] = [:]
        var keywordOrder: [Int64] = []
        if !keywordWords.isEmpty {
            for requireAll in [true, false] {
                if !requireAll && keywordWords.count < 2 { break }
                let results = try store.fullTextSearch(Self.ftsQuery(keywordWords, requireAll: requireAll), limit: 200)
                for result in results where keywordRanks[result.segmentID] == nil {
                    keywordRanks[result.segmentID] = keywordOrder.count
                    keywordOrder.append(result.segmentID)
                }
            }
        }

        // 2. Semantic ranking.
        let queryVector = embedder.embed(trimmed)
        var semantic: [(Int64, Float)] = []
        for item in try vectors() {
            let similarity = VectorMath.cosine(queryVector, item.vector)
            if similarity >= minimumSimilarity { semantic.append((item.segmentID, similarity)) }
        }
        semantic.sort { $0.1 > $1.1 }
        if let best = semantic.first?.1 {
            // Keep only results reasonably close to the best one.
            semantic = Array(semantic.prefix { $0.1 >= best - 0.25 }.prefix(150))
        }
        var semanticRanks: [Int64: Int] = [:]
        var similarities: [Int64: Float] = [:]
        for (rank, item) in semantic.enumerated() {
            semanticRanks[item.0] = rank
            similarities[item.0] = item.1
        }

        // 3. Fuse.
        let candidateIDs = Array(Set(keywordOrder).union(semanticRanks.keys))
        let segments = try store.segments(ids: candidateIDs)
        let meetings = try store.meetings(ids: Array(Set(segments.values.map(\.meetingID))))
        let names = try store.speakerNames(meetingIDs: Array(meetings.keys))
        let phrase = keywordWords.count > 1 ? allWords.joined(separator: " ") : nil
        let stems = Set(keywordWords.map(TextTools.stem))

        var hits: [SearchHit] = []
        for id in candidateIDs {
            guard let segment = segments[id], let meeting = meetings[segment.meetingID], filter.allows(meeting) else { continue }
            var score = 0.0
            if let rank = keywordRanks[id] { score += keywordWeight / (rrfK + Double(rank + 1)) }
            if let rank = semanticRanks[id] { score += semanticWeight / (rrfK + Double(rank + 1)) }
            let lowered = segment.text.lowercased()
            let segmentWords = TextTools.words(segment.text)
            let isPhrase = phrase.map { lowered.contains($0) } ?? false
            let matched = segmentWords.filter { stems.contains(TextTools.stem($0)) }
            let coverage = stems.isEmpty ? 0 : Double(Set(matched.map(TextTools.stem)).count) / Double(stems.count)
            if isPhrase { score += 0.02 }
            score += 0.01 * coverage
            if meeting.title.lowercased().contains(trimmed.lowercased()) { score += 0.003 }
            hits.append(SearchHit(
                segmentID: id,
                meetingID: meeting.id,
                meetingTitle: meeting.title,
                meetingDate: meeting.date,
                start: segment.start,
                speakerName: names[meeting.id]?[segment.speakerKey] ?? Speaker.defaultName(for: segment.speakerKey),
                text: segment.text,
                score: score,
                isKeywordMatch: keywordRanks[id] != nil,
                isPhraseMatch: isPhrase,
                similarity: similarities[id] ?? 0,
                matchedWords: Array(Set(matched))
            ))
        }
        hits.sort { $0.score == $1.score ? $0.start < $1.start : $0.score > $1.score }
        return Array(hits.prefix(limit))
    }
}
