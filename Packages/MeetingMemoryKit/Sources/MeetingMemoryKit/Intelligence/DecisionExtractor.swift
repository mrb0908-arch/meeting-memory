import Foundation

/// Finds statements that settle something ("We decided to move the launch to March third").
public struct DecisionExtractor: Sendable {
    public init() {}

    private static let cues: [Rx] = [
        Rx(#"\b(?:we|we've|we’ve|we have|so we've|i think we've|everyone|the team)\s+(?:all\s+)?(?:decided|agreed|settled on|chose|have chosen|picked|landed on|signed off|approved)\b"#),
        Rx(#"\b(?:the\s+)?(?:final\s+)?decision\s+(?:is|was)\b"#),
        Rx(#"\bdecided to\b"#),
        Rx(#"\b(?:we're|we are)\s+(?:all\s+)?agreed\b"#),
        Rx(#"\blet['’]?s\s+(?:go with|lock in|lock|stick with|move forward with|plan on|commit to|keep|ship|launch|move|push|cut|drop|set|use|go ahead with|make it|do)\b"#),
        Rx(#"\b(?:we're|we are|we'll|we will)\s+going\s+(?:with|ahead with|forward with)\b"#),
        Rx(#"\b(?:we'll|we will)\s+go\s+(?:with|ahead with)\b"#),
        Rx(#"\b(?:final|official)\s+(?:answer|call|decision)\b"#),
        Rx(#"\b(?:it's|it is|that's|that is)\s+(?:approved|decided|settled|final|locked in)\b"#),
        Rx(#"\bgoing forward,?\s+we\b"#),
    ]

    private static let exclusions: [Rx] = [
        Rx(#"^\s*if\b"#),
        Rx(#"\b(?:should we|do we|did we|have we|can we|could we|shall we|are we)\b"#),
        Rx(#"\b(?:not|haven't|haven’t|hasn't|didn't|didn’t|never)\s+(?:yet\s+)?(?:decided|agreed|approved)\b"#),
        Rx(#"\blet['’]?s\s+(?:see|talk|discuss|start|get started|begin|wrap|take a look|look|continue|move on|keep going|do a quick|do introductions|circle back)\b"#),
    ]

    private static let vagueReference = Rx(#"^(?:let['’]?s|we|ok(?:ay)?,?\s+let['’]?s)\s+\w+(?:\s+\w+)?\s+(?:that|it|this)(?:\s+in)?[.!]?$"#)

    public func extract(from transcript: MeetingTranscript) -> [DecisionDraft] {
        var decisions: [DecisionDraft] = []
        for line in transcript.lines {
            for (sentence, start) in TranscriptParser.timedSentences(of: line) where isDecision(sentence) {
                let text = TextTools.capitalizeFirst(sentence.trimmingCharacters(in: .whitespaces))
                if !decisions.contains(where: { Self.similar($0.text, text) }) {
                    decisions.append(DecisionDraft(text: text, timestamp: start))
                }
            }
        }
        return decisions
    }

    public func isDecision(_ sentence: String) -> Bool {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasSuffix("?"), TextTools.words(trimmed).count >= 5 else { return false }
        if Self.vagueReference.contains(trimmed) { return false }
        guard Self.cues.contains(where: { $0.contains(trimmed) }) else { return false }
        return !Self.exclusions.contains(where: { $0.contains(trimmed) })
    }

    static func similar(_ a: String, _ b: String) -> Bool {
        let left = Set(TextTools.terms(a))
        let right = Set(TextTools.terms(b))
        let union = left.union(right)
        guard !union.isEmpty else { return a == b }
        return Double(left.intersection(right).count) / Double(union.count) >= 0.7
    }
}
