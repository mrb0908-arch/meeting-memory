import Foundation

/// Where a claim in an answer came from: a meeting and a moment in it.
public struct Citation: Hashable, Codable, Sendable, Identifiable {
    public var meetingID: UUID
    public var meetingTitle: String
    public var meetingDate: Date
    public var timestamp: TimeInterval
    public var segmentID: Int64?

    public var id: String { "\(meetingID.uuidString)-\(Int(timestamp * 10))" }

    public init(meetingID: UUID, meetingTitle: String, meetingDate: Date, timestamp: TimeInterval, segmentID: Int64? = nil) {
        self.meetingID = meetingID
        self.meetingTitle = meetingTitle
        self.meetingDate = meetingDate
        self.timestamp = timestamp
        self.segmentID = segmentID
    }

    /// "Launch Planning Sync · 2:41"
    public var label: String { "\(meetingTitle) · \(TimeFormat.clock(timestamp))" }
}

public struct AnswerClaim: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    /// Set when the claim is a direct quote.
    public var speakerName: String?
    public var citations: [Citation]

    public init(id: UUID = UUID(), text: String, speakerName: String? = nil, citations: [Citation]) {
        self.id = id
        self.text = text
        self.speakerName = speakerName
        self.citations = citations
    }
}

public struct AskAnswer: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var question: String
    public var claims: [AnswerClaim]
    public var origin: InsightsOrigin
    public var note: String?
    public var createdAt: Date

    public var notFound: Bool { claims.isEmpty }

    public init(id: UUID = UUID(), question: String, claims: [AnswerClaim], origin: InsightsOrigin, note: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.question = question
        self.claims = claims
        self.origin = origin
        self.note = note
        self.createdAt = createdAt
    }

    public static let notFoundMessage = "I couldn't find that in your meetings."
}

/// One excerpt offered to the answer writer.
public struct Evidence: Hashable, Sendable, Identifiable {
    public var id: String
    public var meetingID: UUID
    public var meetingTitle: String
    public var meetingDate: Date
    public var timestamp: TimeInterval
    public var segmentID: Int64
    public var speakerName: String
    public var text: String
    /// The line plus its neighbours, for a remote model's context.
    public var context: String

    public var citation: Citation {
        Citation(meetingID: meetingID, meetingTitle: meetingTitle, meetingDate: meetingDate, timestamp: timestamp, segmentID: segmentID)
    }
}

public struct RemoteClaim: Hashable, Sendable {
    public var text: String
    public var evidenceIDs: [String]

    public init(text: String, evidenceIDs: [String]) {
        self.text = text
        self.evidenceIDs = evidenceIDs
    }
}

public protocol RemoteAnswerGenerating: Sendable {
    /// Returns claims citing evidence ids, or an empty array when the excerpts don't answer it.
    func answer(question: String, evidence: [Evidence]) async throws -> [RemoteClaim]
}

/// Answers questions only from the user's meetings. Every claim carries a citation
/// (meeting + timestamp); claims that can't be cited are dropped.
public final class AskEngine: @unchecked Sendable {
    public let store: MeetingStore
    public let search: SearchEngine
    public var remote: (any RemoteAnswerGenerating)?
    public var maxClaims = 3
    /// Minimum relevance for an on-device answer sentence (0...1).
    public var minimumScore = 0.34
    /// Meaning-only similarity that counts as an answer when no subject word matches.
    public var strongSimilarity = 0.6

    public init(store: MeetingStore, search: SearchEngine, remote: (any RemoteAnswerGenerating)? = nil) {
        self.store = store
        self.search = search
        self.remote = remote
    }

    public func answer(_ question: String, filter: SearchFilter = SearchFilter()) async -> AskAnswer {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return AskAnswer(question: question, claims: [], origin: .onDevice) }
        let evidence: [Evidence]
        do {
            evidence = try gatherEvidence(for: trimmed, filter: filter)
        } catch {
            return AskAnswer(question: trimmed, claims: [], origin: .onDevice, note: "Search failed: \(error.localizedDescription)")
        }
        guard !evidence.isEmpty else { return AskAnswer(question: trimmed, claims: [], origin: .onDevice) }

        if let remote {
            do {
                let claims = try await remote.answer(question: trimmed, evidence: evidence)
                return AskAnswer(question: trimmed, claims: Self.cite(claims, evidence: evidence), origin: .claude)
            } catch {
                var local = localAnswer(question: trimmed, evidence: evidence)
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                local.note = "Claude couldn't answer (\(reason)), so this answer was found on-device."
                return local
            }
        }
        return localAnswer(question: trimmed, evidence: evidence)
    }

    /// Keeps only claims whose evidence ids exist, and attaches their citations.
    static func cite(_ claims: [RemoteClaim], evidence: [Evidence]) -> [AnswerClaim] {
        let byID = Dictionary(evidence.map { ($0.id.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        return claims.compactMap { claim in
            let text = claim.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            var seen = Set<String>()
            let citations = claim.evidenceIDs.compactMap { id -> Citation? in
                let key = id.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).uppercased()
                guard let item = byID[key], seen.insert(key).inserted else { return nil }
                return item.citation
            }
            guard !citations.isEmpty else { return nil }
            return AnswerClaim(text: text, citations: citations)
        }
    }

    /// The most relevant transcript lines for a question.
    public func gatherEvidence(for question: String, filter: SearchFilter = SearchFilter(), limit: Int = 10) throws -> [Evidence] {
        let hits = try search.search(question, filter: filter, limit: limit)
        let names = try store.speakerNames(meetingIDs: Array(Set(hits.map(\.meetingID))))
        let segments = try store.segments(ids: hits.map(\.segmentID))
        var result: [Evidence] = []
        for (index, hit) in hits.enumerated() {
            guard let segment = segments[hit.segmentID] else { continue }
            let neighbors = try store.neighbors(of: segment, radius: 1)
            let context = neighbors.map { neighbor -> String in
                let name = names[hit.meetingID]?[neighbor.speakerKey] ?? Speaker.defaultName(for: neighbor.speakerKey)
                return neighbor.id == segment.id ? "\(name): \(neighbor.text)" : "(\(name): \(neighbor.text))"
            }.joined(separator: " ")
            result.append(Evidence(
                id: "E\(index + 1)", meetingID: hit.meetingID, meetingTitle: hit.meetingTitle, meetingDate: hit.meetingDate,
                timestamp: hit.start, segmentID: hit.segmentID, speakerName: hit.speakerName, text: hit.text, context: context
            ))
        }
        return result
    }

    private static let whenWords = Rx(#"\b(?:january|february|march|april|may|june|july|august|september|october|november|december|monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|today|next week|next month|week|month|quarter|q[1-4]|\d{1,2}(?:st|nd|rd|th)|first|second|third|fourth|fifth|tenth|twentieth|deadline|date)\b"#)
    private static let amountWords = Rx(#"(?:\$|\b(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|dollars?|euros?|percent|price|cost|budget)\b)"#)
    private static let whoWords = Rx(#"\b(?:i'll|i will|i can|can you|will you|owner|assigned|responsible|take care of|handle|cover)\b"#)
    private static let decisionWords = Rx(#"\b(?:decided|agreed|decision|let's go with|going with|approved|settled|lock)\b"#)
    /// Sentences that only open a topic ("Next topic is pricing") name the subject without answering.
    private static let topicOpeners = Rx(#"\b(?:(?:next|first|last|another|new|final)\s+(?:topic|item|thing|question|point)|let's talk about|moving on to|turning to|on to the|(?:big|main|open|key) question|question (?:today |now )?is)\b"#)

    /// Words that describe the question rather than its subject ("what did we decide about X").
    private static let questionMetaTerms: Set<String> = Set([
        "decide", "decided", "decision", "decisions", "agree", "agreed", "agreement", "talk", "talked", "discuss",
        "discussed", "discussion", "mention", "mentioned", "meeting", "meetings", "tell", "told", "happen", "happened",
        "remember", "recap", "summary", "summarize", "come", "came",
    ].map(TextTools.stem))

    /// Builds an answer from the meetings' own sentences, each with its citation.
    /// A sentence must share a subject word with the question, or be very close in meaning;
    /// otherwise the answer is "not found" rather than a guess.
    public func localAnswer(question: String, evidence: [Evidence]) -> AskAnswer {
        let questionWords = TextTools.words(question)
        let allTerms = Set(TextTools.terms(question))
        let subjectTerms = allTerms.subtracting(Self.questionMetaTerms)
        let questionTerms = subjectTerms.isEmpty ? allTerms : subjectTerms
        let lowered = question.lowercased()
        let wantsWhen = lowered.hasPrefix("when") || lowered.contains("what date") || lowered.contains("what day") || lowered.contains("deadline")
        let wantsAmount = lowered.hasPrefix("how much") || lowered.hasPrefix("how many") || lowered.contains("how expensive")
            || ["price", "pricing", "priced", "cost", "budget", "charge", "fee"].contains { lowered.contains($0) }
        let wantsWho = questionWords.first == "who"
        let wantsDecision = lowered.contains("decide") || lowered.contains("decision") || lowered.contains("agree")
        let questionVector = search.embedder.embed(question)

        // Weight question terms by how rare they are across the evidence.
        var frequency: [String: Int] = [:]
        for item in evidence { for term in Set(TextTools.terms(item.text)) { frequency[term, default: 0] += 1 } }
        func weight(_ term: String) -> Double { 1 + log(Double(evidence.count + 1) / Double((frequency[term] ?? 0) + 1)) }
        let totalWeight = questionTerms.reduce(0) { $0 + weight($1) }

        struct Scored {
            var sentence: String
            var evidence: Evidence
            var score: Double
            var terms: Set<String>
        }
        var scored: [Scored] = []
        var seenSentences = Set<String>()
        func consider(_ sentence: String, from item: Evidence, rank: Int, inherited: Double) {
            guard TextTools.words(sentence).count >= 4, !TextTools.isFiller(sentence) else { return }
            guard seenSentences.insert("\(item.segmentID)|\(sentence)").inserted else { return }
            let terms = Set(TextTools.terms(sentence))
            let overlap = questionTerms.intersection(terms).reduce(0) { $0 + weight($1) }
            // A sentence right after a matching one is about the same subject, at a discount.
            let lexical = max(totalWeight > 0 ? overlap / totalWeight : 0, inherited)
            let semantic = Double(max(0, VectorMath.cosine(questionVector, search.embedder.embed(sentence))))
            // Unrelated sentences never answer, however well they match the question's shape.
            if lexical == 0 && semantic < strongSimilarity { return }
            var score = 0.55 * lexical + 0.35 * semantic + 0.1 / Double(rank + 1)
            if wantsWhen && Self.whenWords.contains(sentence) { score += 0.15 }
            if wantsAmount && Self.amountWords.contains(sentence) { score += 0.15 }
            if wantsWho && Self.whoWords.contains(sentence) { score += 0.1 }
            if wantsDecision && Self.decisionWords.contains(sentence) { score += 0.15 }
            if Self.topicOpeners.contains(sentence) { score -= 0.3 }
            if sentence.hasSuffix("?") { score -= 0.15 }
            scored.append(Scored(sentence: sentence, evidence: item, score: score, terms: terms))
        }

        for (rank, item) in evidence.enumerated() {
            // The matching line, sentence by sentence; later sentences inherit part of the first match.
            var lineMatch = 0.0
            for sentence in TextTools.sentences(item.text) {
                let terms = Set(TextTools.terms(sentence))
                let overlap = totalWeight > 0 ? questionTerms.intersection(terms).reduce(0) { $0 + weight($1) } / totalWeight : 0
                consider(sentence, from: item, rank: rank, inherited: lineMatch * 0.9)
                lineMatch = max(lineMatch, overlap)
            }
            // When the matching line only raised the subject (a new topic, a question, or no date,
            // amount, owner or decision the question asks for), the answer usually follows it.
            guard lineMatch > 0 else { continue }
            let raisesOnly = Self.topicOpeners.contains(item.text) || item.text.contains("?")
            let missesIntent = (wantsWhen && !Self.whenWords.contains(item.text))
                || (wantsAmount && !Self.amountWords.contains(item.text))
                || (wantsWho && !Self.whoWords.contains(item.text))
                || (wantsDecision && !Self.decisionWords.contains(item.text))
            guard raisesOnly || missesIntent else { continue }
            for (offset, next) in followingLines(after: item).enumerated() {
                let decay = [0.75, 0.6, 0.5][offset]
                for sentence in TextTools.sentences(next.text) {
                    consider(sentence, from: next, rank: rank, inherited: lineMatch * decay)
                }
            }
        }
        scored.sort { $0.score > $1.score }

        // Keep only claims close to the best one, so a strong answer isn't padded with weak ones.
        let floor = max(minimumScore, (scored.first?.score ?? 0) * 0.75)
        var eligible = scored.filter { $0.score >= floor }
        // "What did we decide…" is answered by the decision itself, not the discussion around it.
        if wantsDecision {
            let decisions = eligible.filter { Self.decisionWords.contains($0.sentence) }
            if !decisions.isEmpty { eligible = decisions }
        }
        var claims: [AnswerClaim] = []
        var usedTerms: [Set<String>] = []
        for candidate in eligible {
            let redundant = usedTerms.contains { other in
                let union = other.union(candidate.terms)
                return !union.isEmpty && Double(other.intersection(candidate.terms).count) / Double(union.count) > 0.6
            }
            if redundant { continue }
            usedTerms.append(candidate.terms)
            claims.append(AnswerClaim(
                text: candidate.sentence,
                speakerName: candidate.evidence.speakerName,
                citations: [candidate.evidence.citation]
            ))
            if claims.count == maxClaims { break }
        }
        return AskAnswer(question: question, claims: claims, origin: .onDevice)
    }

    /// Up to three lines that follow `item` in its meeting, as evidence of their own.
    private func followingLines(after item: Evidence) -> [Evidence] {
        guard let segment = (try? store.segments(ids: [item.segmentID]))?[item.segmentID],
              let nearby = try? store.neighbors(of: segment, radius: 3) else { return [] }
        let names = (try? store.speakerNames(meetingIDs: [item.meetingID]))?[item.meetingID] ?? [:]
        return nearby.filter { $0.index > segment.index }.prefix(3).map { next in
            Evidence(
                id: "\(item.id)+\(next.index - segment.index)", meetingID: item.meetingID, meetingTitle: item.meetingTitle,
                meetingDate: item.meetingDate, timestamp: next.start, segmentID: next.id,
                speakerName: names[next.speakerKey] ?? Speaker.defaultName(for: next.speakerKey), text: next.text, context: next.text
            )
        }
    }
}
