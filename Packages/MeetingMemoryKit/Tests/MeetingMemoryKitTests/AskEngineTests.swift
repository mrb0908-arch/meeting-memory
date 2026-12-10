import XCTest
@testable import MeetingMemoryKit

private struct ScriptedRemote: RemoteAnswerGenerating {
    var claims: [RemoteClaim]
    var error: Error?
    func answer(question: String, evidence: [Evidence]) async throws -> [RemoteClaim] {
        if let error { throw error }
        return claims
    }
}

final class AskEngineTests: XCTestCase {
    private var store: MeetingStore!
    private var meeting: Meeting!
    private var search: SearchEngine!

    override func setUpWithError() throws {
        store = try MeetingStore.inMemory()
        meeting = try Fixtures.storeSample(in: store)
        search = SearchEngine(store: store, embedder: HashingEmbedder())
        try search.reindexIfNeeded()
    }

    private func assertEveryClaimIsCited(_ answer: AskAnswer, file: StaticString = #filePath, line: UInt = #line) {
        for claim in answer.claims {
            XCTAssertFalse(claim.citations.isEmpty, "Uncited claim: \(claim.text)", file: file, line: line)
            for citation in claim.citations {
                XCTAssertEqual(citation.meetingID, meeting.id, file: file, line: line)
                XCTAssertEqual(citation.meetingTitle, "Launch Planning Sync", file: file, line: line)
                XCTAssertTrue((0...124).contains(citation.timestamp), file: file, line: line)
            }
        }
    }

    func testOnDeviceAnswerQuotesTheMeetingWithCitations() async throws {
        let engine = AskEngine(store: store, search: search)
        let answer = await engine.answer("When is the public launch?")
        XCTAssertFalse(answer.notFound)
        XCTAssertEqual(answer.origin, .onDevice)
        assertEveryClaimIsCited(answer)
        let first = try XCTUnwrap(answer.claims.first)
        XCTAssertTrue(first.text.contains("March third"), first.text)
        let citation = try XCTUnwrap(first.citations.first)
        XCTAssertEqual(citation.label, "Launch Planning Sync · \(TimeFormat.clock(citation.timestamp))")
        XCTAssertNotNil(citation.segmentID)
    }

    func testWhoQuestionFindsTheOwner() async throws {
        let engine = AskEngine(store: store, search: search)
        let answer = await engine.answer("Who is going to draft the FAQ?")
        let first = try XCTUnwrap(answer.claims.first)
        XCTAssertTrue(first.text.contains("FAQ"), first.text)
        XCTAssertEqual(first.speakerName, "Jordan")
        assertEveryClaimIsCited(answer)
    }

    func testPriceQuestion() async throws {
        let engine = AskEngine(store: store, search: search)
        let answer = await engine.answer("How much will Premium cost?")
        XCTAssertTrue(answer.claims.contains { $0.text.contains("twenty dollars a year") }, "\(answer.claims.map(\.text))")
        assertEveryClaimIsCited(answer)
    }

    func testDecisionQuestionReadsPastTheLineThatRaisedIt() async throws {
        let engine = AskEngine(store: store, search: search)
        let answer = await engine.answer("What did we decide about pricing?")
        let texts = answer.claims.map(\.text)
        XCTAssertTrue(texts.contains { $0.contains("Let's go with a fourteen day free trial") }, "\(texts)")
        XCTAssertFalse(texts.contains("Next topic is pricing."), "A line that only opens the topic is not an answer")
        XCTAssertFalse(texts.contains { $0.contains("monthly price") }, "The discussion around a decision is not the decision: \(texts)")
        assertEveryClaimIsCited(answer)
        let decision = try XCTUnwrap(answer.claims.first { $0.text.contains("Let's go with") })
        XCTAssertEqual(decision.citations.first?.timestamp ?? 0, 78.4, accuracy: 0.01, "Cites the line that holds the answer")
        XCTAssertEqual(decision.speakerName, "Alex")
    }

    func testStrongAnswerIsNotPaddedWithWeakOnes() async throws {
        let engine = AskEngine(store: store, search: search)
        let answer = await engine.answer("When is the public launch?")
        let texts = answer.claims.map(\.text)
        XCTAssertFalse(texts.contains { $0.contains("big question today") }, "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("cover support") }, "\(texts)")
    }

    func testQuestionsOutsideTheMeetingsAreNotAnswered() async {
        let engine = AskEngine(store: store, search: search)
        for question in ["What did we decide about the office lease?", "Who is the CEO of the bank?", "What's the weather in Paris?"] {
            let answer = await engine.answer(question)
            XCTAssertTrue(answer.notFound, "\(question) → \(answer.claims.map(\.text))")
        }
    }

    func testEmptyLibraryAndEmptyQuestion() async throws {
        let emptyStore = try MeetingStore.inMemory()
        let engine = AskEngine(store: emptyStore, search: SearchEngine(store: emptyStore, embedder: HashingEmbedder()))
        let answer = await engine.answer("When is the launch?")
        XCTAssertTrue(answer.notFound)
        let blank = await AskEngine(store: store, search: search).answer("   ")
        XCTAssertTrue(blank.notFound)
    }

    func testRemoteClaimsKeepOnlyValidCitations() async throws {
        let remote = ScriptedRemote(claims: [
            RemoteClaim(text: "The launch moved to March 3.", evidenceIDs: ["E1", "[E2]", "E1"]),
            RemoteClaim(text: "The CEO approved it.", evidenceIDs: ["E99"]),
            RemoteClaim(text: "Unsupported claim.", evidenceIDs: []),
        ])
        let engine = AskEngine(store: store, search: search, remote: remote)
        let answer = await engine.answer("When is the public launch?")
        XCTAssertEqual(answer.origin, .claude)
        XCTAssertEqual(answer.claims.map(\.text), ["The launch moved to March 3."], "Claims that cite nothing real are dropped")
        XCTAssertEqual(answer.claims.first?.citations.count, 2, "Duplicate ids are cited once")
        assertEveryClaimIsCited(answer)
    }

    func testRemoteNotFoundStaysNotFound() async {
        let engine = AskEngine(store: store, search: search, remote: ScriptedRemote(claims: []))
        let answer = await engine.answer("When is the public launch?")
        XCTAssertTrue(answer.notFound)
        XCTAssertEqual(answer.origin, .claude)
    }

    func testRemoteFailureFallsBackToOnDevice() async throws {
        let engine = AskEngine(store: store, search: search, remote: ScriptedRemote(claims: [], error: LLMError.http(529, "Overloaded")))
        let answer = await engine.answer("When is the public launch?")
        XCTAssertEqual(answer.origin, .onDevice)
        XCTAssertFalse(answer.notFound)
        XCTAssertTrue(answer.note?.contains("Overloaded") ?? false, answer.note ?? "nil")
        assertEveryClaimIsCited(answer)
    }

    func testEvidenceCarriesContextAndStableIDs() throws {
        let engine = AskEngine(store: store, search: search)
        let evidence = try engine.gatherEvidence(for: "press kit", limit: 3)
        XCTAssertEqual(evidence.map(\.id), Array(["E1", "E2", "E3"].prefix(evidence.count)))
        let first = try XCTUnwrap(evidence.first)
        XCTAssertTrue(first.context.contains("Jordan: Sounds good. I'll update the press kit"), first.context)
        XCTAssertTrue(first.context.contains("(Alex:"), "Neighbouring lines are included for context")
    }

    func testFilterLimitsAnswersToChosenMeetings() async throws {
        let otherMeeting = Meeting(title: "Other", date: Fixtures.wednesday, source: .imported, audioFile: "o.m4a", status: .ready)
        try store.insert(otherMeeting)
        let engine = AskEngine(store: store, search: search)
        let answer = await engine.answer("When is the public launch?", filter: SearchFilter(meetingIDs: [otherMeeting.id]))
        XCTAssertTrue(answer.notFound)
    }
}
