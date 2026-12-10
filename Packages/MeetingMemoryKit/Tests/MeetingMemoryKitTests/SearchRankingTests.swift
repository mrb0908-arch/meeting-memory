import XCTest
@testable import MeetingMemoryKit

final class SearchRankingTests: XCTestCase {
    private var store: MeetingStore!
    private var sample: Meeting!
    private var other: Meeting!

    override func setUpWithError() throws {
        store = try MeetingStore.inMemory()
        sample = try Fixtures.storeSample(in: store)

        other = Meeting(title: "Hiring Review", date: Fixtures.date(2026, 11, 2, hour: 9), duration: 60, source: .iphone, audioFile: "Hiring.m4a", status: .ready)
        try store.insert(other)
        try store.replaceTranscript(meetingID: other.id, segments: [
            SegmentDraft(start: 0, end: 6, speakerKey: "S1", text: "We reviewed four candidates for the support role."),
            SegmentDraft(start: 7, end: 13, speakerKey: "S2", text: "The onboarding plan for new hires needs a checklist too."),
            SegmentDraft(start: 14, end: 20, speakerKey: "S1", text: "Our recruiting budget is fine for this quarter."),
        ], speakers: [
            Speaker(meetingID: other.id, key: "S1", name: "Morgan", isUserNamed: true),
            Speaker(meetingID: other.id, key: "S2", name: "Riley", isUserNamed: true, colorIndex: 1),
        ])
    }

    private func engine(_ embedder: any TextEmbedder = StubEmbedder()) throws -> SearchEngine {
        let engine = SearchEngine(store: store, embedder: embedder)
        try engine.reindexIfNeeded()
        return engine
    }

    func testExactPhraseRanksFirst() throws {
        let hits = try engine().search("onboarding checklist")
        let top = try XCTUnwrap(hits.first)
        XCTAssertTrue(top.text.localizedCaseInsensitiveContains("onboarding checklist"), top.text)
        XCTAssertTrue(top.isPhraseMatch)
        XCTAssertTrue(top.isKeywordMatch)
        // The other meeting mentions both words, but not as a phrase: it must rank below every phrase match.
        let scattered = try XCTUnwrap(hits.firstIndex { $0.meetingID == other.id && $0.text.contains("checklist") })
        let phraseHits = hits.indices.filter { hits[$0].isPhraseMatch }
        XCTAssertFalse(phraseHits.isEmpty)
        XCTAssertTrue(phraseHits.allSatisfy { $0 < scattered })
    }

    func testPhraseBeatsSameWordsApart() throws {
        let hits = try engine().search("ad budget")
        let top = try XCTUnwrap(hits.first)
        XCTAssertEqual(top.text, "We need to review the ad budget before the end of the month. I'll set up a meeting with the marketing team.")
        XCTAssertEqual(top.speakerName, "Alex")
        XCTAssertEqual(top.meetingTitle, "Launch Planning Sync")
        XCTAssertEqual(top.start, 90.1, accuracy: 0.001)
    }

    func testStemmedAndPrefixMatches() throws {
        let search = try engine()
        let stemmed = try search.search("decide")
        XCTAssertTrue(stemmed.contains { $0.text.contains("We decided to move the public launch") && $0.isKeywordMatch })
        let prefix = try search.search("onboa")
        XCTAssertTrue(prefix.contains { $0.text.contains("onboarding") && $0.isKeywordMatch })
    }

    func testSemanticMatchFindsLinesWithoutTheWord() throws {
        let hits = try engine().search("money")
        XCTAssertFalse(hits.isEmpty)
        XCTAssertTrue(hits.allSatisfy { !$0.isKeywordMatch })
        XCTAssertTrue(hits.contains { $0.text.contains("dollars") || $0.text.contains("budget") })
        XCTAssertFalse(hits.contains { $0.text.contains("Thanks for joining") }, "Unrelated lines stay out")
    }

    func testKeywordAndMeaningTogetherOutrankMeaningAlone() throws {
        let hits = try engine().search("budget")
        let top = try XCTUnwrap(hits.first)
        XCTAssertTrue(top.isKeywordMatch)
        XCTAssertTrue(top.text.lowercased().contains("budget"))
        let firstSemanticOnly = hits.firstIndex { !$0.isKeywordMatch }
        let lastKeyword = hits.lastIndex { $0.isKeywordMatch }
        if let firstSemanticOnly, let lastKeyword {
            XCTAssertLessThan(lastKeyword, firstSemanticOnly)
        }
        XCTAssertEqual(top.matchedWords, ["budget"])
    }

    func testFiltersByMeetingDateAndSource() throws {
        let search = try engine()
        let onlyOther = try search.search("checklist", filter: SearchFilter(meetingIDs: [other.id]))
        XCTAssertFalse(onlyOther.isEmpty)
        XCTAssertTrue(onlyOther.allSatisfy { $0.meetingID == other.id })
        XCTAssertEqual(onlyOther.first?.speakerName, "Riley")

        let december = try search.search("checklist", filter: SearchFilter(from: Fixtures.date(2026, 12, 1)))
        XCTAssertTrue(december.allSatisfy { $0.meetingID == sample.id })

        let fromPhone = try search.search("budget", filter: SearchFilter(sources: [.iphone]))
        XCTAssertEqual(fromPhone.map(\.meetingID), [other.id])
    }

    func testEmptyAndStopWordQueries() throws {
        let search = try engine()
        XCTAssertTrue(try search.search("   ").isEmpty)
        // Only stop words: still searches them rather than failing.
        XCTAssertNoThrow(try search.search("the"))
        // FTS syntax characters are treated as text, not operators.
        XCTAssertNoThrow(try search.search("\"launch\" OR (budget*"))
    }

    func testRenamedSpeakersShowInResults() throws {
        let search = try engine()
        try store.renameSpeaker(meetingID: sample.id, key: "S2", name: "Jordan Lee")
        let hits = try search.search("press kit")
        XCTAssertEqual(hits.first?.speakerName, "Jordan Lee")
    }

    func testReindexesWhenTheEmbedderChanges() throws {
        _ = try engine(StubEmbedder())
        XCTAssertEqual(try store.metadata("embedder"), "stub-v1")
        let hashing = HashingEmbedder(dimension: 64)
        let search = try engine(hashing)
        XCTAssertEqual(try store.metadata("embedder"), hashing.identifier)
        let vectors = try store.allSegmentEmbeddings()
        XCTAssertEqual(vectors.count, try store.segmentCount())
        XCTAssertTrue(vectors.allSatisfy { $0.vector.count == 64 })
        XCTAssertFalse(try search.search("press kit").isEmpty)
    }

    func testNewTranscriptIsSearchableAfterIndexing() throws {
        let search = try engine()
        let meeting = Meeting(title: "Design Crit", date: Fixtures.wednesday, source: .recorded, audioFile: "Design.m4a", status: .ready)
        try store.insert(meeting)
        try store.replaceTranscript(meetingID: meeting.id, segments: [
            SegmentDraft(start: 0, end: 4, speakerKey: "S1", text: "The new illustration style feels much warmer."),
        ], speakers: [])
        XCTAssertTrue(try search.search("illustration").allSatisfy { $0.meetingID == meeting.id })
        try search.index(meetingID: meeting.id)
        let hit = try XCTUnwrap(try search.search("illustration").first)
        XCTAssertEqual(hit.speakerName, "Speaker 1")
    }

    func testHashingEmbedderIsStableAndNormalized() {
        let embedder = HashingEmbedder(dimension: 128)
        let a = embedder.embed("Review the ad budget")
        let b = embedder.embed("Review the ad budget")
        XCTAssertEqual(a, b)
        let length = sqrt(a.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(length, 1, accuracy: 0.001)
        let related = VectorMath.cosine(a, embedder.embed("the budget for ads"))
        let unrelated = VectorMath.cosine(a, embedder.embed("onboarding checklist for new hires"))
        XCTAssertGreaterThan(related, unrelated)
    }
}
