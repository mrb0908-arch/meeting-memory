import Foundation
import NaturalLanguage

/// Small, dependency-free text helpers shared by search and the intelligence layer.
public enum TextTools {
    /// Lowercased word tokens (letters, digits and inner apostrophes).
    public static func words(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for character in text.lowercased() {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if (character == "'" || character == "’"), !current.isEmpty {
                current.append("'")
            } else if !current.isEmpty {
                tokens.append(current.trimmingCharacters(in: CharacterSet(charactersIn: "'")))
                current = ""
            }
        }
        if !current.isEmpty { tokens.append(current.trimmingCharacters(in: CharacterSet(charactersIn: "'"))) }
        return tokens.filter { !$0.isEmpty }
    }

    /// Content tokens: lowercased, stemmed, stop words removed.
    public static func terms(_ text: String) -> [String] {
        words(text).filter { !stopWords.contains($0) && $0.count > 1 }.map(stem)
    }

    /// Porter step 1 (plurals, -ed, -ing, -y), plus a few common "-ches/-shes" plurals.
    /// Light on purpose: it only has to be consistent with itself.
    public static func stem(_ word: String) -> String {
        var w = Array(word.lowercased().replacingOccurrences(of: "'s", with: "").replacingOccurrences(of: "'", with: ""))
        guard w.count > 2 else { return String(w) }

        func isVowel(_ index: Int) -> Bool {
            let c = w[index]
            if "aeiou".contains(c) { return true }
            if c == "y" { return index > 0 && !isVowelChar(w[index - 1]) }
            return false
        }
        func isVowelChar(_ c: Character) -> Bool { "aeiou".contains(c) }
        func hasVowel(_ length: Int) -> Bool { (0..<length).contains { isVowel($0) } }
        func ends(_ suffix: String) -> Bool { String(w).hasSuffix(suffix) }
        func endsWithCVC() -> Bool {
            guard w.count >= 3 else { return false }
            let n = w.count
            return !isVowel(n - 3) && isVowel(n - 2) && !isVowel(n - 1) && !"wxy".contains(w[n - 1])
        }

        // Step 1a: plurals.
        if ends("sses") || ends("ches") || ends("shes") || ends("xes") || ends("zes") {
            w.removeLast(2)
        } else if ends("ies") {
            w.removeLast(2)
        } else if ends("ss") || ends("us") || ends("is") {
            // keep
        } else if ends("s"), w.count > 3 {
            w.removeLast()
        }

        // Step 1b: -ed / -ing.
        var removed = false
        if ends("eed") {
            if w.count > 4 { w.removeLast() }
        } else if ends("ed"), hasVowel(w.count - 2), w.count > 4 {
            w.removeLast(2)
            removed = true
        } else if ends("ing"), hasVowel(w.count - 3), w.count > 5 {
            w.removeLast(3)
            removed = true
        }
        if removed {
            if ends("at") || ends("bl") || ends("iz") {
                w.append("e")
            } else if w.count >= 2, w[w.count - 1] == w[w.count - 2], !"lsz".contains(w[w.count - 1]), !isVowel(w.count - 1) {
                w.removeLast()
            } else if w.count <= 4, endsWithCVC() {
                w.append("e")
            }
        }

        // Step 1c: y -> i after a vowel-bearing stem.
        if ends("y"), w.count > 2, hasVowel(w.count - 1) {
            w[w.count - 1] = "i"
        }
        return String(w)
    }

    /// Splits text into sentences using NaturalLanguage, keeping the original wording.
    public static func sentences(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = trimmed
        var result: [String] = []
        tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
            let sentence = trimmed[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { result.append(sentence) }
            return true
        }
        return result.isEmpty ? [trimmed] : result
    }

    /// Sentences with their character ranges, so callers can map them back to word timings.
    public static func sentenceRanges(_ text: String) -> [(sentence: String, range: Range<String.Index>)] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var result: [(String, Range<String.Index>)] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { result.append((sentence, range)) }
            return true
        }
        return result
    }

    public static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static func capitalizeFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// True for sentences that carry no information ("Okay.", "Yeah, thanks.").
    public static func isFiller(_ sentence: String) -> Bool {
        let tokens = words(sentence)
        if tokens.isEmpty { return true }
        let meaningful = tokens.filter { !fillerWords.contains($0) && !stopWords.contains($0) }
        return meaningful.count < 2
    }

    public static let fillerWords: Set<String> = [
        "um", "uh", "uhm", "erm", "hmm", "mm", "mhm", "yeah", "yep", "yes", "no", "nope", "okay", "ok", "right",
        "sure", "great", "cool", "thanks", "thank", "you", "alright", "so", "well", "like", "anyway", "perfect", "good",
        "sounds", "awesome", "exactly", "totally", "absolutely", "agreed", "hi", "hello", "hey", "bye", "everyone",
    ]

    public static let stopWords: Set<String> = [
        "a", "about", "above", "after", "again", "against", "all", "also", "am", "an", "and", "any", "are", "aren't", "as", "at",
        "be", "because", "been", "before", "being", "below", "between", "both", "but", "by", "can", "can't", "cannot", "could",
        "couldn't", "did", "didn't", "do", "does", "doesn't", "doing", "don't", "down", "during", "each", "few", "for", "from",
        "further", "get", "got", "had", "hadn't", "has", "hasn't", "have", "haven't", "having", "he", "he'd", "he'll", "he's",
        "her", "here", "here's", "hers", "herself", "him", "himself", "his", "how", "how's", "i", "i'd", "i'll", "i'm", "i've",
        "if", "in", "into", "is", "isn't", "it", "it's", "its", "itself", "just", "let's", "me", "more", "most", "mustn't", "my",
        "myself", "no", "nor", "not", "now", "of", "off", "on", "once", "only", "or", "other", "ought", "our", "ours",
        "ourselves", "out", "over", "own", "really", "same", "shan't", "she", "she'd", "she'll", "she's", "should",
        "shouldn't", "so", "some", "such", "than", "that", "that's", "the", "their", "theirs", "them", "themselves", "then",
        "there", "there's", "these", "they", "they'd", "they'll", "they're", "they've", "this", "those", "through", "to", "too",
        "under", "until", "up", "very", "was", "wasn't", "we", "we'd", "we'll", "we're", "we've", "were", "weren't", "what",
        "what's", "when", "when's", "where", "where's", "which", "while", "who", "who's", "whom", "why", "why's", "will", "with",
        "won't", "would", "wouldn't", "you", "you'd", "you'll", "you're", "you've", "your", "yours", "yourself", "yourselves",
        "um", "uh", "yeah", "okay", "ok", "gonna", "wanna", "kind", "sort", "thing", "things", "lot", "actually", "basically",
        "maybe", "think", "know", "mean", "going", "want", "need", "said", "say", "says", "one", "much", "many", "us", "did",
        "does", "done", "make", "made", "way", "well", "still", "even", "back", "go", "goes", "went", "see", "look", "let",
        "something", "anything", "everything", "someone", "anyone", "everyone", "today", "tomorrow", "yesterday",
    ]
}

/// Thin wrapper over NSRegularExpression with convenient capture access.
public struct Rx: @unchecked Sendable {
    public let expression: NSRegularExpression

    public init(_ pattern: String, caseInsensitive: Bool = true) {
        var options: NSRegularExpression.Options = []
        if caseInsensitive { options.insert(.caseInsensitive) }
        // Patterns are compile-time constants; a bad one is a programming error.
        expression = try! NSRegularExpression(pattern: pattern, options: options)
    }

    public func firstMatch(in text: String) -> RxMatch? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.firstMatch(in: text, options: [], range: range).map { RxMatch(result: $0, text: text) }
    }

    public func matches(in text: String) -> [RxMatch] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.matches(in: text, options: [], range: range).map { RxMatch(result: $0, text: text) }
    }

    public func contains(_ text: String) -> Bool {
        firstMatch(in: text) != nil
    }
}

public struct RxMatch {
    public let result: NSTextCheckingResult
    public let text: String

    public var range: Range<String.Index> {
        Range(result.range, in: text)!
    }

    public var value: String { String(text[range]) }

    public func group(_ index: Int) -> String? {
        guard index < result.numberOfRanges else { return nil }
        let nsRange = result.range(at: index)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else { return nil }
        return String(text[range])
    }

    public func group(_ name: String) -> String? {
        let nsRange = result.range(withName: name)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else { return nil }
        return String(text[range])
    }

    public func groupRange(_ name: String) -> Range<String.Index>? {
        let nsRange = result.range(withName: name)
        guard nsRange.location != NSNotFound else { return nil }
        return Range(nsRange, in: text)
    }
}

public enum TimeFormat {
    /// 0:05, 12:34, 1:02:03
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// "45 sec", "12 min", "1 hr 5 min"
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total) sec" }
        let minutes = (total + 30) / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    /// "2-minute", "1-hour" style adjective used in summaries.
    public static func durationAdjective(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 90 { return "\(minutes)-minute" }
        let hours = Double(minutes) / 60
        return hours == hours.rounded() ? "\(Int(hours))-hour" : String(format: "%.1f-hour", hours)
    }

    /// Parses "1:02:03", "12:34" or "75.5" into seconds.
    public static func parseClock(_ text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map(String.init)
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var total: TimeInterval = 0
        for part in parts {
            guard let value = Double(part), value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }
}
