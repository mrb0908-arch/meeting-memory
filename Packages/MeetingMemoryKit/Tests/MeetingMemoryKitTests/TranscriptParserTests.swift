import XCTest
@testable import MeetingMemoryKit

final class TranscriptParserTests: XCTestCase {
    func testCleanTextRemovesWhisperControlTokens() {
        let raw = "<|startoftranscript|><|en|><|transcribe|><|0.00|> Hello there, team.<|2.40|><|endoftext|>"
        XCTAssertEqual(TranscriptParser.cleanText(raw), "Hello there, team.")
    }

    func testCleanTextRemovesNonSpeechAnnotationsAndFixesSpacing() {
        let raw = "[BLANK_AUDIO]  We should ship (music) on Friday ."
        XCTAssertEqual(TranscriptParser.cleanText(raw), "We should ship on Friday.")
    }

    func testNonSpeechDetection() {
        XCTAssertTrue(TranscriptParser.isNonSpeech("[MUSIC]"))
        XCTAssertTrue(TranscriptParser.isNonSpeech(" Thanks for watching!"))
        XCTAssertTrue(TranscriptParser.isNonSpeech("<|endoftext|>"))
        XCTAssertFalse(TranscriptParser.isNonSpeech("Thanks for the update."))
    }

    func testWordsJoinBackWithoutExtraSpaces() {
        let segment = RawSegment(text: "It's fine.", start: 0, end: 1.2, words: [
            RawWord(text: " It", start: 0.0, end: 0.2),
            RawWord(text: "'s", start: 0.2, end: 0.3),
            RawWord(text: " fine.", start: 0.3, end: 1.2),
        ])
        let result = TranscriptParser.build(segments: [segment], turns: [])
        XCTAssertEqual(result.lines.map(\.text), ["It's fine."])
        XCTAssertEqual(result.lines.first?.words.map(\.text), ["It", "'s", "fine."])
    }

    func testSpeakersComeFromDiarizationTurnsInOrderOfAppearance() {
        let first = RawSegment(text: "Hello everyone, welcome.", start: 0, end: 2.5, words: [
            RawWord(text: " Hello", start: 0.0, end: 0.5),
            RawWord(text: " everyone,", start: 0.5, end: 1.2),
            RawWord(text: " welcome.", start: 1.3, end: 2.4),
        ])
        let second = RawSegment(text: "Thanks for having me.", start: 3.0, end: 5.0, words: [
            RawWord(text: " Thanks", start: 3.0, end: 3.4),
            RawWord(text: " for", start: 3.4, end: 3.6),
            RawWord(text: " having", start: 3.6, end: 4.0),
            RawWord(text: " me.", start: 4.0, end: 4.6),
        ])
        let turns = [SpeakerTurn(speaker: 5, start: 0, end: 2.8), SpeakerTurn(speaker: 2, start: 2.9, end: 5.0)]
        let result = TranscriptParser.build(segments: [first, second], turns: turns)

        XCTAssertEqual(result.lines.count, 2)
        XCTAssertEqual(result.lines[0].speakerKey, "S1")
        XCTAssertEqual(result.lines[0].text, "Hello everyone, welcome.")
        XCTAssertEqual(result.lines[1].speakerKey, "S2")
        XCTAssertEqual(result.lines[1].text, "Thanks for having me.")
        XCTAssertEqual(result.speakerIDs, ["S1": 5, "S2": 2])
        XCTAssertEqual(result.lines[1].start, 3.0, accuracy: 0.001)
    }

    func testSpeakerChangeInsideOneRecognizerSegmentSplitsTheLine() {
        let segment = RawSegment(text: "Can you do it? Yes I can.", start: 0, end: 4, words: [
            RawWord(text: " Can", start: 0.0, end: 0.3),
            RawWord(text: " you", start: 0.3, end: 0.5),
            RawWord(text: " do", start: 0.5, end: 0.7),
            RawWord(text: " it?", start: 0.7, end: 1.0),
            RawWord(text: " Yes", start: 1.6, end: 1.9),
            RawWord(text: " I", start: 1.9, end: 2.0),
            RawWord(text: " can.", start: 2.0, end: 2.4),
        ])
        let turns = [SpeakerTurn(speaker: 0, start: 0, end: 1.2), SpeakerTurn(speaker: 1, start: 1.4, end: 2.6)]
        let result = TranscriptParser.build(segments: [segment], turns: turns)
        XCTAssertEqual(result.lines.map(\.text), ["Can you do it?", "Yes I can."])
        XCTAssertEqual(result.lines.map(\.speakerKey), ["S1", "S2"])
    }

    func testLongPauseStartsANewLineForTheSameSpeaker() {
        let words = [
            RawWord(text: " First", start: 0.0, end: 0.4),
            RawWord(text: " thought.", start: 0.4, end: 0.9),
            RawWord(text: " Second", start: 4.0, end: 4.4),
            RawWord(text: " thought.", start: 4.4, end: 5.0),
        ]
        let result = TranscriptParser.build(segments: [RawSegment(text: "", start: 0, end: 5, words: words)], turns: [])
        XCTAssertEqual(result.lines.map(\.text), ["First thought.", "Second thought."])
        XCTAssertEqual(Set(result.lines.map(\.speakerKey)), ["S1"])
    }

    func testSegmentsWithoutWordTimingsAreSpreadAcrossTheirSpan() {
        let segment = RawSegment(text: " We will review the budget next week.", start: 10, end: 13.5)
        let words = TranscriptParser.flattenWords([segment])
        XCTAssertEqual(words.count, 7)
        XCTAssertEqual(words.first?.start ?? -1, 10, accuracy: 0.001)
        XCTAssertLessThanOrEqual(words.last?.end ?? 0, 13.5 + 0.001)
        let result = TranscriptParser.build(segments: [segment], turns: [SpeakerTurn(speaker: 0, start: 9, end: 14)])
        XCTAssertEqual(result.lines.first?.text, "We will review the budget next week.")
    }

    func testHallucinatedLinesAreDropped() {
        let segments = [
            RawSegment(text: " Let's begin with the roadmap.", start: 0, end: 2),
            RawSegment(text: " Thanks for watching!", start: 30, end: 32),
        ]
        let result = TranscriptParser.build(segments: segments, turns: [])
        XCTAssertEqual(result.lines.map(\.text), ["Let's begin with the roadmap."])
    }

    func testWordsBetweenTurnsTakeTheNearestSpeaker() {
        let words = [RawWord(text: " Okay", start: 5.0, end: 5.3)]
        let turns = [SpeakerTurn(speaker: 3, start: 0, end: 4.5), SpeakerTurn(speaker: 7, start: 5.6, end: 9)]
        XCTAssertEqual(TranscriptParser.assignSpeakers(words: words, turns: turns), [7])
    }

    func testTimedSentencesUseWordTimings() {
        let line = TranscriptLine(start: 10, end: 16, speakerKey: "S1", speakerName: "Alex", text: "First point here. Second point now.", words: [
            Word(text: "First", start: 10, end: 10.5),
            Word(text: "point", start: 10.5, end: 11),
            Word(text: "here.", start: 11, end: 11.5),
            Word(text: "Second", start: 13.2, end: 13.8),
            Word(text: "point", start: 13.8, end: 14.2),
            Word(text: "now.", start: 14.2, end: 15),
        ])
        let sentences = TranscriptParser.timedSentences(of: line)
        XCTAssertEqual(sentences.map(\.text), ["First point here.", "Second point now."])
        XCTAssertEqual(sentences[0].start, 10, accuracy: 0.001)
        XCTAssertEqual(sentences[1].start, 13.2, accuracy: 0.001)
    }

    func testClockFormattingAndParsing() {
        XCTAssertEqual(TimeFormat.clock(5), "0:05")
        XCTAssertEqual(TimeFormat.clock(754.9), "12:34")
        XCTAssertEqual(TimeFormat.clock(3723), "1:02:03")
        XCTAssertEqual(TimeFormat.parseClock("1:02:03"), 3723)
        XCTAssertEqual(TimeFormat.parseClock("12:34"), 754)
        XCTAssertNil(TimeFormat.parseClock("soon"))
        XCTAssertEqual(TimeFormat.duration(124), "2 min")
        XCTAssertEqual(TimeFormat.duration(3900), "1 hr 5 min")
    }

    func testStemmerIsConsistentAcrossWordForms() {
        XCTAssertEqual(TextTools.stem("updates"), TextTools.stem("update"))
        XCTAssertEqual(TextTools.stem("updated"), TextTools.stem("update"))
        XCTAssertEqual(TextTools.stem("planning"), TextTools.stem("plan"))
        XCTAssertEqual(TextTools.stem("launches"), TextTools.stem("launch"))
        XCTAssertEqual(TextTools.stem("meetings"), TextTools.stem("meeting"))
        XCTAssertEqual(TextTools.words("It's a TEST, isn't it?"), ["it's", "a", "test", "isn't", "it"])
    }
}
