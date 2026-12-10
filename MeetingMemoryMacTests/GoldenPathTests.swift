import MeetingMemoryKit
import XCTest
@testable import MeetingMemory

/// The golden path, run inside the app: import the bundled sample audio, transcribe it on
/// this Mac, find a phrase with search and get a cited answer from Ask. It drives the same
/// model the buttons call, so it never moves the mouse or types.
@MainActor
final class GoldenPathTests: XCTestCase {
    func testImportTranscribeSearchAndAsk() async throws {
        let model = AppModel.shared
        let id = try await SampleMeetingFixture.ready()
        let meeting = try XCTUnwrap(try model.store.meeting(id))
        XCTAssertEqual(meeting.title, "Launch Planning Sync")
        XCTAssertEqual(meeting.source, .sample)
        XCTAssertEqual(meeting.duration, 129.5, accuracy: 1.5) // Fixtures/SampleMeeting.json

        // Transcript, with word timings.
        let segments = try model.store.segments(meetingID: id)
        XCTAssertGreaterThanOrEqual(segments.count, 8)
        let transcript = segments.map(\.text).joined(separator: " ").lowercased()
        for phrase in ["launch", "press kit", "onboarding checklist", "march"] {
            XCTAssertTrue(transcript.contains(phrase), "Transcript is missing “\(phrase)”")
        }
        XCTAssertTrue(segments.contains { !$0.words.isEmpty }, "Expected word-level timestamps")
        XCTAssertEqual(segments.map(\.start), segments.map(\.start).sorted(), "Lines are in time order")

        // More than one voice told apart.
        let speakers = try model.store.speakers(meetingID: id)
        XCTAssertGreaterThanOrEqual(speakers.count, 2, "Diarization should tell the voices apart")
        XCTAssertGreaterThanOrEqual(Set(segments.map(\.speakerKey)).count, 2)

        // Summary, decisions and action items.
        XCTAssertFalse((meeting.summary ?? "").isEmpty)
        let items = try model.store.actionItems(meetingID: id)
        XCTAssertFalse(items.isEmpty)
        XCTAssertTrue(items.contains { $0.text.lowercased().contains("press kit") || $0.text.lowercased().contains("onboarding") })

        // Search finds a phrase.
        model.searchText = "onboarding checklist"
        await model.performSearch()
        let hit = try XCTUnwrap(model.searchResults.first)
        XCTAssertEqual(hit.meetingID, id)
        XCTAssertTrue(hit.text.lowercased().contains("onboarding checklist"), hit.text)
        model.searchText = ""

        // Ask answers from the meeting and cites it.
        let answer = await model.ask("When is the public launch?")
        XCTAssertFalse(answer.notFound)
        let claim = try XCTUnwrap(answer.claims.first)
        XCTAssertTrue(claim.text.lowercased().contains("march"), claim.text)
        let citation = try XCTUnwrap(claim.citations.first)
        XCTAssertEqual(citation.meetingID, id)
        XCTAssertEqual(citation.meetingTitle, "Launch Planning Sync")
        XCTAssertTrue(answer.claims.allSatisfy { !$0.citations.isEmpty }, "Every claim cites a meeting")

        // A citation opens the meeting at that moment.
        model.open(citation.meetingID, at: citation.timestamp, play: false)
        XCTAssertEqual(model.selectedMeetingID, id)
        XCTAssertEqual(model.focusRequest?.time ?? -1, citation.timestamp, accuracy: 0.01)

        // Questions the meetings don't cover get no made-up answer.
        let offTopic = await model.ask("What is the capital of France?")
        XCTAssertTrue(offTopic.notFound)

        // Markdown export carries the essentials.
        let markdown = try XCTUnwrap(model.markdown(for: id))
        XCTAssertTrue(markdown.hasPrefix("# Launch Planning Sync"), String(markdown.prefix(80)))
        XCTAssertTrue(markdown.contains("Action items"))
        XCTAssertTrue(markdown.lowercased().contains("press kit"))
    }

    func testRenamingASpeakerUpdatesTheMeeting() async throws {
        let model = AppModel.shared
        let id = try await SampleMeetingFixture.ready()
        let speaker = try XCTUnwrap(try model.store.speakers(meetingID: id).first)
        model.renameSpeaker(meetingID: id, key: speaker.key, to: "Alex Rivera")
        let renamed = try XCTUnwrap(try model.store.speakers(meetingID: id).first { $0.key == speaker.key })
        XCTAssertEqual(renamed.name, "Alex Rivera")
        XCTAssertTrue(renamed.isUserNamed)
        XCTAssertTrue(model.knownSpeakerNames.contains("Alex Rivera"))
    }
}
