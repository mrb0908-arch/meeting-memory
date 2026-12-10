import Foundation
import NaturalLanguage

/// On-device summary: ranks the meeting's own sentences (TextRank over TF-IDF vectors)
/// and stitches the best ones into a short summary. Nothing leaves the Mac.
public struct ExtractiveSummarizer: Sendable {
    public init() {}

    struct Candidate {
        var text: String
        var start: TimeInterval
        var speaker: String
        var terms: [String]
        var position: Int
    }

    private static let lowValue = Rx(#"\b(?:thanks for joining|thank you for joining|let['’]?s get started|can you hear me|can everyone see|you're on mute|you’re on mute|good morning|good afternoon|how are you|talk soon|see you|have a good one|thanks,? everyone|thank you,? everyone)\b"#)
    private static let decisionCue = Rx(#"\b(?:decided|agreed|decision|let['’]?s go with|we'll go with|we will go with|going with|approved|settled)\b"#)
    private static let actionCue = Rx(#"\b(?:i'll|i will|can you|could you|need to|by (?:monday|tuesday|wednesday|thursday|friday|tomorrow|next week|end of))\b"#)
    private static let numberCue = Rx(#"\b(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten|twenty|thirty|forty|fifty|hundred|thousand|million|percent|dollars?)\b"#)

    public func summarize(_ transcript: MeetingTranscript, decisions: [DecisionDraft], actionItems: [ActionItemDraft]) -> (summary: String, keyPoints: [KeyPoint], topics: [String]) {
        guard !transcript.isEmpty else {
            return ("No speech was detected in this recording.", [], [])
        }
        let topics = Self.topics(in: transcript)

        var candidates: [Candidate] = []
        for line in transcript.lines {
            for (sentence, start) in TranscriptParser.timedSentences(of: line) {
                let terms = TextTools.terms(sentence)
                guard TextTools.words(sentence).count >= 5, terms.count >= 2, !TextTools.isFiller(sentence) else { continue }
                candidates.append(Candidate(text: sentence, start: start, speaker: line.speakerName, terms: terms, position: candidates.count))
            }
        }

        let ranked = rank(candidates, topics: topics)
        let targetCount = min(max(Int(Double(candidates.count).squareRoot().rounded()), 3), 7)
        let chosen = selectDiverse(ranked, candidates: candidates, count: targetCount)
        let keyPoints = chosen.sorted { $0.start < $1.start }.map { KeyPoint(text: $0.text, timestamp: $0.start) }

        // Summary: one framing sentence, then the two highest-ranked points in the order they were said.
        var parts: [String] = []
        let names = transcript.speakerNames
        let people: String
        switch names.count {
        case 0: people = ""
        case 1: people = " with \(names[0])"
        case 2...4: people = " with " + Self.list(names)
        default: people = " with \(names.count) speakers"
        }
        let length = transcript.duration > 0 ? TimeFormat.durationAdjective(transcript.duration) + " meeting" : "Meeting"
        let topicPhrase = topics.isEmpty ? "" : " covering " + Self.list(Array(topics.prefix(3)))
        parts.append(TextTools.capitalizeFirst(length + people + topicPhrase) + ".")
        let highlights = chosen.prefix(2).sorted { $0.start < $1.start }.map(\.text)
        parts.append(contentsOf: highlights.map(Self.terminated))
        var tally: [String] = []
        if !decisions.isEmpty { tally.append(decisions.count == 1 ? "1 decision" : "\(decisions.count) decisions") }
        if !actionItems.isEmpty { tally.append(actionItems.count == 1 ? "1 action item" : "\(actionItems.count) action items") }
        if !tally.isEmpty { parts.append(TextTools.capitalizeFirst(tally.joined(separator: " and ")) + " captured.") }
        return (parts.joined(separator: " "), keyPoints, topics)
    }

    private static func terminated(_ sentence: String) -> String {
        guard let last = sentence.last else { return sentence }
        return ".!?".contains(last) ? sentence : sentence + "."
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }

    /// TextRank over TF-IDF cosine similarity, with light cue-based boosts.
    private func rank(_ candidates: [Candidate], topics: [String]) -> [(index: Int, score: Double)] {
        let count = candidates.count
        guard count > 0 else { return [] }
        var documentFrequency: [String: Int] = [:]
        for candidate in candidates {
            for term in Set(candidate.terms) { documentFrequency[term, default: 0] += 1 }
        }
        let vectors: [[String: Double]] = candidates.map { candidate in
            var tf: [String: Double] = [:]
            for term in candidate.terms { tf[term, default: 0] += 1 }
            var vector: [String: Double] = [:]
            for (term, frequency) in tf {
                let idf = log(Double(count + 1) / Double((documentFrequency[term] ?? 0) + 1)) + 1
                vector[term] = frequency * idf
            }
            let norm = sqrt(vector.values.reduce(0) { $0 + $1 * $1 })
            return norm > 0 ? vector.mapValues { $0 / norm } : vector
        }
        var similarity = Array(repeating: Array(repeating: 0.0, count: count), count: count)
        for i in 0..<count {
            for j in (i + 1)..<max(i + 1, count) where j < count {
                var dot = 0.0
                let (small, large) = vectors[i].count < vectors[j].count ? (vectors[i], vectors[j]) : (vectors[j], vectors[i])
                for (term, weight) in small { dot += weight * (large[term] ?? 0) }
                similarity[i][j] = dot
                similarity[j][i] = dot
            }
        }
        let rowSums = similarity.map { $0.reduce(0, +) }
        var scores = Array(repeating: 1.0 / Double(count), count: count)
        for _ in 0..<40 {
            var next = Array(repeating: (1 - 0.85) / Double(count), count: count)
            for i in 0..<count {
                for j in 0..<count where similarity[j][i] > 0 && rowSums[j] > 0 {
                    next[i] += 0.85 * similarity[j][i] / rowSums[j] * scores[j]
                }
            }
            scores = next
        }
        let topicTerms = Set(topics.flatMap { TextTools.terms($0) })
        return candidates.enumerated().map { index, candidate in
            var score = scores[index]
            let text = candidate.text
            if Self.decisionCue.contains(text) { score *= 1.35 }
            if Self.actionCue.contains(text) { score *= 1.15 }
            if Self.numberCue.contains(text) { score *= 1.08 }
            if !topicTerms.isDisjoint(with: candidate.terms) { score *= 1.1 }
            if text.hasSuffix("?") { score *= 0.6 }
            if Self.lowValue.contains(text) { score *= 0.25 }
            // Very long sentences make poor bullet points.
            let wordCount = TextTools.words(text).count
            if wordCount > 40 { score *= 0.7 }
            return (index, score)
        }.sorted { $0.score > $1.score }
    }

    /// Maximal marginal relevance so key points don't repeat each other.
    private func selectDiverse(_ ranked: [(index: Int, score: Double)], candidates: [Candidate], count: Int) -> [Candidate] {
        var chosen: [Candidate] = []
        for item in ranked {
            let candidate = candidates[item.index]
            let terms = Set(candidate.terms)
            let redundant = chosen.contains { other in
                let otherTerms = Set(other.terms)
                let union = terms.union(otherTerms)
                return !union.isEmpty && Double(terms.intersection(otherTerms).count) / Double(union.count) > 0.5
            }
            if !redundant { chosen.append(candidate) }
            if chosen.count == count { break }
        }
        return chosen
    }

    /// Up to five topic phrases: frequent noun phrases, preferring two-word ones.
    public static func topics(in transcript: MeetingTranscript, limit: Int = 5) -> [String] {
        let text = transcript.lines.map(\.text).joined(separator: " ")
        guard !text.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        var tokens: [(word: String, tag: NLTag?)] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace]) { tag, range in
            tokens.append((String(text[range]).lowercased(), tag))
            return true
        }
        let generic: Set<String> = [
            "time", "times", "people", "way", "thing", "things", "lot", "bit", "side", "question", "questions", "topic",
            "today", "week", "day", "days", "everyone", "anyone", "update", "point", "part", "kind", "sort", "stuff", "idea",
            "minute", "minutes", "second", "seconds", "hour", "hours", "year", "years", "number", "end", "start", "first", "last",
            "meeting", "call", "sync", "guys", "team", "risk", "feedback", "recap", "dollars", "version",
        ]
        // Dates are when things happen, not what a meeting was about.
        let temporal: Set<String> = [
            "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
            "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
            "november", "december", "tomorrow", "yesterday", "tonight", "morning", "afternoon", "evening",
            "month", "months", "quarter", "weekend", "weekday", "noon", "midnight",
        ]
        // People are who spoke or was mentioned, not what the meeting covered.
        var people = Set(transcript.speakerNames.flatMap { $0.lowercased().split(separator: " ").map(String.init) })
        let nameTagger = NLTagger(tagSchemes: [.nameType])
        nameTagger.string = text
        nameTagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                                 options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .personalName {
                people.formUnion(text[range].lowercased().split(separator: " ").map(String.init))
            }
            return true
        }
        var unigram: [String: Int] = [:]
        var bigram: [String: Int] = [:]
        var display: [String: String] = [:]
        var previousNoun: String?
        var previousAdjective: String?
        for token in tokens {
            let word = token.word
            let isNoun = token.tag == .noun
            let isAdjective = token.tag == .adjective
            let usable = word.count > 2 && !TextTools.stopWords.contains(word) && !temporal.contains(word) && !people.contains(word)
                && word.allSatisfy({ $0.isLetter || $0 == "-" })
            if isNoun && usable {
                let key = TextTools.stem(word)
                if !generic.contains(word) {
                    unigram[key, default: 0] += 1
                    display[key] = display[key] ?? word
                }
                if let modifier = previousNoun ?? previousAdjective {
                    let phrase = "\(modifier) \(word)"
                    let phraseKey = TextTools.stem(modifier) + " " + key
                    bigram[phraseKey, default: 0] += 1
                    display[phraseKey] = display[phraseKey] ?? phrase
                }
                previousNoun = word
                previousAdjective = nil
            } else if isAdjective && usable {
                previousAdjective = word
                previousNoun = nil
            } else {
                previousNoun = nil
                previousAdjective = nil
            }
        }
        var scored: [(key: String, score: Double)] = []
        for (key, count) in bigram where count >= 2 {
            scored.append((key, Double(count) * 2.2))
        }
        for (key, count) in unigram where count >= 2 {
            scored.append((key, Double(count)))
        }
        if scored.isEmpty {
            scored = unigram.map { ($0.key, Double($0.value)) }
        }
        scored.sort { $0.score == $1.score ? $0.key < $1.key : $0.score > $1.score }
        var result: [String] = []
        var usedStems = Set<String>()
        for item in scored {
            let parts = Set(item.key.split(separator: " ").map(String.init))
            if !usedStems.isDisjoint(with: parts) { continue }
            usedStems.formUnion(parts)
            result.append(display[item.key] ?? item.key)
            if result.count == limit { break }
        }
        return result
    }
}
