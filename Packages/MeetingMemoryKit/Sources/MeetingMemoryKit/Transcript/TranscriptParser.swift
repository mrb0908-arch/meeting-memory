import Foundation

/// A word as it comes out of the speech recognizer (text may carry a leading space).
public struct RawWord: Hashable, Sendable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval
    public var probability: Float

    public init(text: String, start: TimeInterval, end: TimeInterval, probability: Float = 1) {
        self.text = text
        self.start = start
        self.end = end
        self.probability = probability
    }
}

/// A recognizer segment: text plus optional word timings.
public struct RawSegment: Hashable, Sendable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval
    public var words: [RawWord]

    public init(text: String, start: TimeInterval, end: TimeInterval, words: [RawWord] = []) {
        self.text = text
        self.start = start
        self.end = end
        self.words = words
    }
}

/// One stretch of audio attributed to a speaker by diarization.
public struct SpeakerTurn: Hashable, Sendable {
    public var speaker: Int
    public var start: TimeInterval
    public var end: TimeInterval

    public init(speaker: Int, start: TimeInterval, end: TimeInterval) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

/// A transcript line ready to store.
public struct SegmentDraft: Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var speakerKey: String
    public var text: String
    public var words: [Word]

    public init(start: TimeInterval, end: TimeInterval, speakerKey: String, text: String, words: [Word] = []) {
        self.start = start
        self.end = end
        self.speakerKey = speakerKey
        self.text = text
        self.words = words
    }
}

/// Turns raw recognizer output plus diarization turns into clean, speaker-attributed lines.
public enum TranscriptParser {
    public struct Options: Sendable {
        /// A pause longer than this starts a new line.
        public var maxGap: TimeInterval = 1.5
        /// Lines longer than this break at the next sentence end.
        public var softMaxDuration: TimeInterval = 14
        /// Lines never grow past this.
        public var hardMaxDuration: TimeInterval = 28
        /// A word with no overlapping turn takes the nearest turn within this distance.
        public var nearestTurnTolerance: TimeInterval = 1.0

        public init() {}
    }

    private static let specialToken = Rx(#"<\|[^|>]*\|>"#)
    private static let annotation = Rx(#"[\[\(\*♪]+\s*(blank[_ ]audio|music|applause|laughter|laughs|silence|inaudible|noise|background noise|no speech|sound|static|beep|cough|coughs|sighs|typing|clears throat)\s*[\]\)\*♪]+"#)
    private static let spaceBeforePunctuation = Rx(#"\s+([,.;:!?%])"#)
    private static let knownHallucinations: Set<String> = [
        "thanks for watching", "thank you for watching", "thanks for watching!", "please subscribe",
        "subtitles by the amara.org community", "transcription by castingwords", "you",
    ]

    /// Removes recognizer control tokens and non-speech annotations, and tidies spacing.
    public static func cleanText(_ raw: String) -> String {
        var text = raw
        for match in specialToken.matches(in: text).reversed() {
            text.replaceSubrange(match.range, with: " ")
        }
        for match in annotation.matches(in: text).reversed() {
            text.replaceSubrange(match.range, with: " ")
        }
        text = text.replacingOccurrences(of: "♪", with: " ")
        text = TextTools.collapseWhitespace(text)
        for match in spaceBeforePunctuation.matches(in: text).reversed() {
            text.replaceSubrange(match.range, with: match.group(1) ?? "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a line holds nothing a person said.
    public static func isNonSpeech(_ text: String) -> Bool {
        let cleaned = cleanText(text)
        if TextTools.words(cleaned).isEmpty { return true }
        let normalized = cleaned.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        return knownHallucinations.contains(normalized)
    }

    /// Flattens segments into words; segments without word timings get evenly spaced words.
    public static func flattenWords(_ segments: [RawSegment]) -> [RawWord] {
        var words: [RawWord] = []
        for segment in segments.sorted(by: { $0.start < $1.start }) {
            if !segment.words.isEmpty {
                for word in segment.words {
                    let stripped = cleanText(word.text)
                    guard !stripped.isEmpty, !TextTools.words(stripped).isEmpty || stripped.allSatisfy({ ",.;:!?".contains($0) }) else { continue }
                    // Keep the recognizer's leading space so words join back naturally.
                    let leadingSpace = word.text.first?.isWhitespace == true
                    words.append(RawWord(text: (leadingSpace ? " " : "") + stripped, start: word.start, end: max(word.end, word.start), probability: word.probability))
                }
            } else {
                let text = cleanText(segment.text)
                let pieces = text.split(separator: " ").map(String.init)
                guard !pieces.isEmpty else { continue }
                let span = max(segment.end - segment.start, 0.1)
                let step = span / Double(pieces.count)
                for (index, piece) in pieces.enumerated() {
                    let start = segment.start + Double(index) * step
                    words.append(RawWord(text: " " + piece, start: start, end: start + step))
                }
            }
        }
        return words
    }

    /// The diarization speaker for each word (nil when nothing is close enough).
    public static func assignSpeakers(words: [RawWord], turns: [SpeakerTurn], tolerance: TimeInterval = 1.0) -> [Int?] {
        guard !turns.isEmpty else { return Array(repeating: nil, count: words.count) }
        let sortedTurns = turns.sorted { $0.start < $1.start }
        return words.map { word in
            var best: (speaker: Int, overlap: TimeInterval)?
            for turn in sortedTurns {
                if turn.start > word.end { break }
                let overlap = min(turn.end, word.end) - max(turn.start, word.start)
                if overlap > 0, overlap > (best?.overlap ?? 0) {
                    best = (turn.speaker, overlap)
                }
            }
            if let best { return best.speaker }
            // Zero-length or gap words: use the turn containing the midpoint, else the nearest turn.
            let mid = (word.start + word.end) / 2
            var nearest: (speaker: Int, distance: TimeInterval)?
            for turn in sortedTurns {
                let distance = mid < turn.start ? turn.start - mid : (mid > turn.end ? mid - turn.end : 0)
                if distance < (nearest?.distance ?? .infinity) {
                    nearest = (turn.speaker, distance)
                }
            }
            if let nearest, nearest.distance <= tolerance { return nearest.speaker }
            return nil
        }
    }

    /// Builds clean transcript lines. Speakers become keys S1, S2… in order of first appearance.
    /// - Returns: the lines plus the raw diarization speaker id behind each key.
    public static func build(segments: [RawSegment], turns: [SpeakerTurn], options: Options = Options()) -> (lines: [SegmentDraft], speakerIDs: [String: Int]) {
        let words = flattenWords(segments)
        guard !words.isEmpty else { return ([], [:]) }
        var speakers = assignSpeakers(words: words, turns: turns, tolerance: options.nearestTurnTolerance)

        // Fill gaps from neighbours so every word has a speaker.
        var last: Int?
        for index in speakers.indices {
            if let value = speakers[index] { last = value } else { speakers[index] = last }
        }
        var next: Int?
        for index in speakers.indices.reversed() {
            if let value = speakers[index] { next = value } else { speakers[index] = next }
        }

        // Keys by order of first appearance.
        var keyForSpeaker: [Int: String] = [:]
        var speakerIDs: [String: Int] = [:]
        for speaker in speakers {
            let id = speaker ?? -1
            if keyForSpeaker[id] == nil {
                let key = "S\(keyForSpeaker.count + 1)"
                keyForSpeaker[id] = key
                speakerIDs[key] = id
            }
        }

        var lines: [SegmentDraft] = []
        var current: [RawWord] = []
        var currentSpeaker: Int?

        func flush() {
            guard let first = current.first, let lastWord = current.last else { return }
            let text = cleanText(current.map(\.text).joined())
            if !text.isEmpty, !isNonSpeech(text) {
                lines.append(SegmentDraft(
                    start: first.start,
                    end: max(lastWord.end, first.start),
                    speakerKey: keyForSpeaker[currentSpeaker ?? -1] ?? "S1",
                    text: TextTools.capitalizeFirst(text),
                    words: current.map { Word(text: $0.text.trimmingCharacters(in: .whitespaces), start: $0.start, end: $0.end) }
                ))
            }
            current = []
        }

        for (index, word) in words.enumerated() {
            let speaker = speakers[index]
            if let previous = current.last {
                let gap = word.start - previous.end
                let duration = previous.end - (current.first?.start ?? previous.start)
                let endsSentence = previous.text.trimmingCharacters(in: .whitespaces).last.map { ".?!".contains($0) } ?? false
                let speakerChanged = speaker != currentSpeaker
                if speakerChanged || gap > options.maxGap || (duration > options.softMaxDuration && endsSentence) || duration > options.hardMaxDuration {
                    flush()
                }
            }
            if current.isEmpty { currentSpeaker = speaker }
            current.append(word)
        }
        flush()
        return (mergeFragments(lines), speakerIDs)
    }

    /// Joins tiny same-speaker fragments ("Yes." split from its sentence) into the previous line.
    private static func mergeFragments(_ lines: [SegmentDraft]) -> [SegmentDraft] {
        var result: [SegmentDraft] = []
        for line in lines {
            if var previous = result.last, previous.speakerKey == line.speakerKey,
               line.start - previous.end < 0.8, TextTools.words(line.text).count <= 2,
               previous.end - previous.start < 20 {
                previous.text = previous.text + " " + line.text
                previous.end = line.end
                previous.words += line.words
                result[result.count - 1] = previous
            } else {
                result.append(line)
            }
        }
        return result
    }

    /// Sentences of a line with their start times (from word timings when available).
    public static func timedSentences(of line: TranscriptLine) -> [(text: String, start: TimeInterval)] {
        let pieces = TextTools.sentenceRanges(line.text)
        guard pieces.count > 1 else {
            return pieces.isEmpty ? [] : pieces.map { ($0.sentence, line.start) }
        }
        if line.words.isEmpty {
            // No word timings (imported text): estimate from the sentence's position in the line.
            let totalCharacters = Double(max(1, line.text.count))
            let span = max(0, line.end - line.start)
            return pieces.map { piece in
                let offset = Double(line.text.distance(from: line.text.startIndex, to: piece.range.lowerBound))
                return (piece.sentence, line.start + (offset / totalCharacters) * span)
            }
        }
        // Walk the words, counting characters, to find where each sentence starts.
        var result: [(String, TimeInterval)] = []
        let totalCharacters = max(1, line.text.count)
        for piece in pieces {
            let offset = line.text.distance(from: line.text.startIndex, to: piece.range.lowerBound)
            let fraction = Double(offset) / Double(totalCharacters)
            var consumed = 0
            var start = line.start + fraction * (line.end - line.start)
            for word in line.words {
                if consumed >= offset {
                    start = word.start
                    break
                }
                consumed += word.text.count + 1
            }
            result.append((piece.sentence, start))
        }
        return result
    }
}
