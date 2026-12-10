import Foundation
import NaturalLanguage

/// Finds commitments and requests in a transcript ("I'll send the deck by Friday",
/// "Priya, can you write the checklist?") and turns them into action items with an
/// owner and a due date when one was spoken.
public struct ActionItemExtractor: Sendable {
    public var dueDates: DueDateParser

    public init(calendar: Calendar = .current) {
        dueDates = DueDateParser(calendar: calendar)
    }

    // Patterns are matched against one sentence at a time.
    private static let explicitMarker = Rx(#"^(?:action items?|to-?dos?|to do|next steps?|follow[- ]ups?)\s*[:\-–,]\s*(?<task>.+)$"#)
    private static let namedRequest = Rx(#"^(?:(?:okay|ok|so|and|also|great|alright|right|then|now)[,]?\s+)?(?<name>[A-Z][a-zA-Z'’]+(?:\s[A-Z][a-zA-Z'’]+)?)[,:]\s+(?:can|could|would|will)\s+you\s+(?:please\s+)?(?:also\s+)?(?<task>.+?)[?.!]*$"#, caseInsensitive: false)
    private static let anonymousRequest = Rx(#"^(?:(?:okay|ok|so|and|also|great|alright|then|now)[,]?\s+)?(?:can|could|would)\s+you\s+(?:please\s+)?(?:also\s+)?(?<task>.+?)(?:,\s*(?<name>[A-Z][a-zA-Z'’]+))?[?.!]*$"#)
    private static let pleaseRequest = Rx(#"^(?:(?<name>[A-Z][a-zA-Z'’]+),\s+)?please\s+(?<task>.+?)[.!]*$"#)
    private static let namedCommitment = Rx(#"\b(?<name>[A-Z][a-zA-Z]+)(?:\s+(?:will|is going to|is gonna|needs to|has to|should|to)|['’]ll)\s+(?<task>[a-z].+?)[.!]*$"#, caseInsensitive: false)
    private static let firstPerson = Rx(#"(?:^|[,;]\s*|\band\s+|\bso\s+|\bthen\s+|\byes\s+|\byeah\s+|\bsure\s+|\bokay\s+)(?:i'll|i’ll|i will|i'm going to|i’m going to|i am going to|i'm gonna|i’m gonna|i can|let me)\s+(?:also\s+|go ahead and\s+|quickly\s+|then\s+|definitely\s+|just\s+)*(?<task>.+?)[.!]*$"#)
    private static let teamObligation = Rx(#"\b(?:we need to|we have to|we must|we've got to|we’ve got to|we gotta|someone needs to|somebody needs to|someone has to|someone should|somebody should|make sure (?:to|that we|we)|don't forget to|don’t forget to|remember to)\s+(?<task>.+?)[.!]*$"#)
    private static let affirmative = Rx(#"^(?:yes|yeah|yep|sure|absolutely|of course|will do|on it|i can|i will|i'll|no problem|sounds good|definitely|happy to)\b"#)

    /// Words that look like names at the start of a sentence but are not.
    private static let notNames: Set<String> = [
        "okay", "ok", "so", "and", "also", "great", "alright", "right", "then", "now", "well", "yes", "yeah", "sure", "but",
        "hey", "hi", "please", "thanks", "anyway", "actually", "honestly", "look", "listen", "guys", "everyone", "team",
        "folks", "sorry", "fine", "good", "perfect", "cool", "maybe", "it", "this", "that", "he", "she", "they", "we",
        "i", "you", "who", "what", "which", "there", "here", "nobody", "someone", "somebody", "everybody", "today",
        "tomorrow", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "pro", "next", "last",
    ]

    /// First words of a "task" that mean it is not an action.
    private static let nonActionStarts: Set<String> = [
        "be", "say", "tell you", "think", "guess", "admit", "bet", "imagine", "see", "hear", "understand", "agree", "relate",
        "assure", "promise you", "do that", "do it", "do this", "take that", "take it", "handle that", "handle it", "help",
        "try", "only", "probably", "not", "never", "also", "just", "totally", "definitely", "really", "feel", "live",
        "have", "go", "get started", "start", "talk", "wait", "check that", "keep that", "move on", "jump in", "share my screen",
    ]

    private static let pronounOnlyTasks = Rx(#"^(?:do|take|handle|cover|own|grab|get|check|look at|look into|sort|finish|send|own)\s+(?:that|it|this|those|them)(?:\s+(?:one|too|as well|for you|then))?$"#)

    public func extract(from transcript: MeetingTranscript) -> [ActionItemDraft] {
        let speakerNames = Set(transcript.lines.map(\.speakerName))
        let mentionedNames = Self.personNames(in: transcript)
        let knownNames = speakerNames.union(mentionedNames)
        let keyByName = Dictionary(transcript.lines.map { ($0.speakerName.lowercased(), $0.speakerKey) }, uniquingKeysWith: { first, _ in first })

        var items: [ActionItemDraft] = []
        for (lineIndex, line) in transcript.lines.enumerated() {
            let nextLine = transcript.lines.indices.contains(lineIndex + 1) ? transcript.lines[lineIndex + 1] : nil
            for (sentence, start) in TranscriptParser.timedSentences(of: line) {
                guard var item = candidate(sentence: sentence, line: line, nextLine: nextLine, knownNames: knownNames, reference: transcript.date) else { continue }
                item.timestamp = start
                if item.ownerSpeakerKey == nil, let owner = item.owner {
                    item.ownerSpeakerKey = keyByName[owner.lowercased()]
                }
                items.append(item)
            }
        }
        return Self.deduplicate(items)
    }

    /// Extracts at most one action item from a single sentence.
    public func candidate(sentence rawSentence: String, line: TranscriptLine, nextLine: TranscriptLine?, knownNames: Set<String>, reference: Date) -> ActionItemDraft? {
        let sentence = rawSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sentence.count >= 8 else { return nil }
        let lowered = sentence.lowercased()
        let isQuestion = sentence.hasSuffix("?")

        var task: String?
        var owner: String?
        var ownerKey: String?

        if let match = Self.explicitMarker.firstMatch(in: sentence) {
            task = match.group("task")
            if let named = task.flatMap({ Self.namedCommitment.firstMatch(in: $0) }), let name = named.group("name"), knownNames.contains(name) {
                owner = name
                task = named.group("task")
            }
        } else if let match = Self.namedRequest.firstMatch(in: sentence), let name = match.group("name"), Self.isName(name, known: knownNames) {
            task = match.group("task")
            owner = name
        } else if let match = Self.anonymousRequest.firstMatch(in: lowered), isQuestion || lowered.hasPrefix("can you") || lowered.hasPrefix("could you") {
            task = Self.slice(sentence, like: match, group: "task")
            if let name = Self.anonymousRequest.firstMatch(in: sentence)?.group("name"), Self.isName(name, known: knownNames) {
                owner = name
            } else if let nextLine, nextLine.speakerKey != line.speakerKey, Self.affirmative.contains(nextLine.text.lowercased()) {
                owner = nextLine.speakerName
                ownerKey = nextLine.speakerKey
            }
        } else if let match = Self.pleaseRequest.firstMatch(in: sentence), !isQuestion {
            task = match.group("task")
            if let name = match.group("name"), Self.isName(name, known: knownNames) { owner = name }
        } else if !isQuestion, let match = Self.firstPerson.firstMatch(in: lowered) {
            task = Self.slice(sentence, like: match, group: "task")
            owner = line.speakerName
            ownerKey = line.speakerKey
        } else if !isQuestion, let match = Self.namedCommitment.firstMatch(in: sentence), let name = match.group("name"),
                  knownNames.contains(name), !Self.notNames.contains(name.lowercased()) {
            task = match.group("task")
            owner = name
        } else if !isQuestion, let match = Self.teamObligation.firstMatch(in: lowered) {
            task = Self.slice(sentence, like: match, group: "task")
        }

        guard var text = task else { return nil }
        let due = dueDates.parse(text, reference: reference)
        if let due {
            text.removeSubrange(due.range)
        }
        text = Self.cleanTask(text)
        guard Self.isActionable(text) else { return nil }
        return ActionItemDraft(text: text, owner: owner, ownerSpeakerKey: ownerKey, dueDate: due?.date, duePhrase: due?.phrase, timestamp: line.start)
    }

    /// Returns the same capture from the original (non-lowercased) sentence.
    private static func slice(_ original: String, like match: RxMatch, group: String) -> String? {
        guard let range = match.groupRange(group) else { return nil }
        let lower = match.text.distance(from: match.text.startIndex, to: range.lowerBound)
        let upper = match.text.distance(from: match.text.startIndex, to: range.upperBound)
        guard upper <= original.count else { return match.group(group) }
        let start = original.index(original.startIndex, offsetBy: lower)
        let end = original.index(original.startIndex, offsetBy: upper)
        return String(original[start..<end])
    }

    private static func isName(_ candidate: String, known: Set<String>) -> Bool {
        let first = candidate.split(separator: " ").first.map(String.init) ?? candidate
        if notNames.contains(first.lowercased()) { return false }
        if known.contains(candidate) || known.contains(first) { return true }
        // Unknown capitalised word at the start of a request: trust NaturalLanguage.
        let tagger = NLTagger(tagSchemes: [.nameType])
        let probe = "\(candidate) said hello."
        tagger.string = probe
        let tag = tagger.tag(at: probe.startIndex, unit: .word, scheme: .nameType).0
        return tag == .personalName
    }

    private static let trailingNoise = Rx(#"(?:,?\s+(?:please|too|as well|for me|for us|okay|ok|right|then|alright|if that works|if possible|if you can|for the team))+\s*$"#)
    private static let leadingNoise = Rx(#"^(?:also|then|and|just|go ahead and|quickly|definitely|probably|maybe|actually|basically)\s+"#)

    static func cleanTask(_ raw: String) -> String {
        var text = TextTools.collapseWhitespace(raw)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–.?!\"“”"))
        var changed = true
        while changed {
            changed = false
            if let match = leadingNoise.firstMatch(in: text) {
                text.removeSubrange(match.range)
                changed = true
            }
            if let match = trailingNoise.firstMatch(in: text) {
                text.removeSubrange(match.range)
                changed = true
            }
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–.?!"))
            if trimmed != text { text = trimmed; changed = true }
        }
        // Dangling connectors left after removing a date ("... and the landing page by").
        let dangling = Rx(#"\s+(?:by|before|on|until|till|due|and|or|for|at|the|no later than)$"#)
        while let match = dangling.firstMatch(in: text) { text.removeSubrange(match.range) }
        if text.count > 160 {
            let cut = text.prefix(157)
            text = (cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? String(cut)) + "…"
        }
        return TextTools.capitalizeFirst(text)
    }

    private static func isActionable(_ task: String) -> Bool {
        let words = TextTools.words(task)
        guard words.count >= 2 else { return false }
        let lowered = task.lowercased()
        if pronounOnlyTasks.contains(lowered) { return false }
        for start in nonActionStarts where lowered == start || lowered.hasPrefix(start + " ") {
            return false
        }
        // The task should open with a verb ("send", "write", "set up").
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        let probe = "I will " + lowered
        tagger.string = probe
        let firstWordIndex = probe.index(probe.startIndex, offsetBy: 7)
        let tag = tagger.tag(at: firstWordIndex, unit: .word, scheme: .lexicalClass).0
        return tag == .verb || commonActionVerbs.contains(words[0])
    }

    private static let commonActionVerbs: Set<String> = [
        "send", "write", "draft", "update", "review", "set", "schedule", "book", "call", "email", "share", "prepare", "create",
        "fix", "finish", "follow", "check", "confirm", "record", "cover", "organize", "plan", "ping", "post", "publish",
        "test", "ship", "build", "design", "order", "file", "submit", "reach", "contact", "invite", "loop", "sync", "update",
        "circulate", "compile", "collect", "gather", "make", "put", "add", "remove", "move", "look", "find", "research",
        "investigate", "talk", "ask", "pay", "approve", "sign", "upload", "download", "install", "deploy", "run", "own",
    ]

    /// Personal names that appear in the transcript text.
    static func personNames(in transcript: MeetingTranscript) -> Set<String> {
        let text = transcript.lines.map(\.text).joined(separator: "\n")
        guard !text.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var names = Set<String>()
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .personalName {
                let name = String(text[range])
                if !notNames.contains(name.lowercased()) { names.insert(name) }
                if let first = name.split(separator: " ").first { names.insert(String(first)) }
            }
            return true
        }
        return names
    }

    /// Drops near-duplicates, keeping the more specific item.
    static func deduplicate(_ items: [ActionItemDraft]) -> [ActionItemDraft] {
        var kept: [ActionItemDraft] = []
        for item in items {
            let terms = Set(TextTools.terms(item.text))
            if let index = kept.firstIndex(where: { existing in
                let other = Set(TextTools.terms(existing.text))
                let union = terms.union(other)
                guard !union.isEmpty else { return false }
                return Double(terms.intersection(other).count) / Double(union.count) >= 0.6
            }) {
                let existing = kept[index]
                let existingScore = (existing.owner == nil ? 0 : 1) + (existing.dueDate == nil ? 0 : 1)
                let newScore = (item.owner == nil ? 0 : 1) + (item.dueDate == nil ? 0 : 1)
                if newScore > existingScore { kept[index] = item }
            } else {
                kept.append(item)
            }
        }
        return kept
    }
}
