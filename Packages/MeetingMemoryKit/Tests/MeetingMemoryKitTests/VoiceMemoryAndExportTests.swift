import XCTest
@testable import MeetingMemoryKit

final class VoiceMemoryTests: XCTestCase {
    private let alexVoice: [Float] = [0.9, 0.1, 0.0, 0.1]
    private let priyaVoice: [Float] = [0.0, 0.2, 0.95, 0.1]

    func testAVoiceNamedInOneMeetingIsNotYetRemembered() {
        let profiles = VoiceMemory.profiles(from: [VoiceSample(name: "Alex", meetingID: UUID(), embedding: alexVoice)])
        XCTAssertEqual(profiles.count, 1)
        XCTAssertFalse(profiles[0].isActive)
        XCTAssertTrue(VoiceMemory.recognize(speakers: [("S1", alexVoice)], profiles: profiles).isEmpty)
    }

    func testAVoiceNamedTwiceIsRecognizedInTheNextMeeting() {
        let samples = [
            VoiceSample(name: "Alex", meetingID: UUID(), embedding: alexVoice),
            VoiceSample(name: "alex", meetingID: UUID(), embedding: [0.85, 0.15, 0.05, 0.1]),
            VoiceSample(name: "Priya", meetingID: UUID(), embedding: priyaVoice),
            VoiceSample(name: "Priya", meetingID: UUID(), embedding: [0.05, 0.25, 0.9, 0.1]),
        ]
        let profiles = VoiceMemory.profiles(from: samples)
        XCTAssertEqual(profiles.map(\.name), ["Alex", "Priya"])
        XCTAssertTrue(profiles.allSatisfy(\.isActive))

        let names = VoiceMemory.recognize(
            speakers: [("S1", [0.0, 0.2, 0.9, 0.12]), ("S2", [0.88, 0.12, 0.02, 0.1]), ("S3", [0, 0, 0, 1])],
            profiles: profiles
        )
        XCTAssertEqual(names, ["S1": "Priya", "S2": "Alex"], "Unknown voices stay unnamed")
    }

    func testTheSameMeetingTwiceDoesNotCount() {
        let meeting = UUID()
        let profiles = VoiceMemory.profiles(from: [
            VoiceSample(name: "Alex", meetingID: meeting, embedding: alexVoice),
            VoiceSample(name: "Alex", meetingID: meeting, embedding: alexVoice),
        ])
        XCTAssertEqual(profiles.first?.meetingCount, 1)
        XCTAssertFalse(profiles.first?.isActive ?? true)
    }

    func testEachVoiceIsUsedOnceAndAmbiguousMatchesAreSkipped() {
        let profiles = [
            VoiceProfile(name: "Alex", meetingCount: 2, centroid: VectorMath.normalized(alexVoice)),
            VoiceProfile(name: "Sam", meetingCount: 3, centroid: VectorMath.normalized([0.89, 0.11, 0.0, 0.1])),
        ]
        // Too close to call between Alex and Sam.
        XCTAssertTrue(VoiceMemory.recognize(speakers: [("S1", alexVoice)], profiles: profiles).isEmpty)

        let single = [VoiceProfile(name: "Alex", meetingCount: 2, centroid: VectorMath.normalized(alexVoice))]
        let names = VoiceMemory.recognize(speakers: [("S1", alexVoice), ("S2", [0.85, 0.15, 0.0, 0.1])], profiles: single)
        XCTAssertEqual(names.count, 1, "Two speakers can't both be Alex")
        XCTAssertEqual(names["S1"], "Alex")
    }
}

final class MarkdownExporterTests: XCTestCase {
    func testNoteContainsEverySection() throws {
        let store = try MeetingStore.inMemory()
        let stored = try Fixtures.storeSample(in: store)
        let insights = LocalInsightsGenerator(calendar: Fixtures.calendar).generate(for: Fixtures.sampleTranscript())
        try store.saveInsights(meetingID: stored.id, insights: insights, note: nil)
        let meeting = try XCTUnwrap(try store.meeting(stored.id))
        var items = try store.actionItems(meetingID: meeting.id)
        items[0].isDone = true

        let note = MarkdownExporter.note(
            meeting: meeting,
            speakers: try store.speakers(meetingID: meeting.id),
            segments: try store.segments(meetingID: meeting.id),
            decisions: try store.decisions(meetingID: meeting.id),
            actionItems: items
        )
        XCTAssertTrue(note.hasPrefix("# Launch Planning Sync\n"))
        XCTAssertTrue(note.contains("Alex, Jordan, Priya"))
        XCTAssertTrue(note.contains("## Summary\n\n\(insights.summary)"))
        XCTAssertTrue(note.contains("## Decisions\n\n- We decided to move the public launch to March third."))
        XCTAssertTrue(note.contains("- [x] \(items[0].text)"))
        XCTAssertTrue(note.contains("- [ ] Write the onboarding checklist — **Priya**, due Dec 15, 2026"), note)
        XCTAssertTrue(note.contains("**Jordan** [0:07]: Happy to be here."))
        XCTAssertTrue(note.contains("Transcribed on this Mac."))
    }

    func testNoteWithoutTranscriptOrInsights() {
        let meeting = Meeting(title: "Line one\nLine two", date: Fixtures.wednesday, source: .imported, audioFile: "a.m4a")
        let note = MarkdownExporter.note(meeting: meeting, speakers: [], segments: [], decisions: [], actionItems: [], includeTranscript: false)
        XCTAssertTrue(note.hasPrefix("# Line one Line two\n"))
        XCTAssertTrue(note.contains("_No decisions were recorded._"))
        XCTAssertTrue(note.contains("_No action items were recorded._"))
        XCTAssertFalse(note.contains("## Transcript"))
        XCTAssertFalse(note.contains("## Summary"))
    }

    func testFileNameIsSafe() {
        let meeting = Meeting(title: "Q3: Budget/Plan?", date: Fixtures.wednesday, source: .imported, audioFile: "a.m4a")
        let name = MarkdownExporter.fileName(for: meeting)
        XCTAssertTrue(name.hasSuffix("Q3- Budget-Plan-.md"), name)
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(":"))
    }
}

final class RecordingNamingTests: XCTestCase {
    func testIPhoneFileNamesRoundTrip() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let date = Fixtures.date(2026, 12, 9, hour: 14)
        let name = RecordingNaming.iPhoneFileName(for: date, timeZone: zone)
        XCTAssertEqual(name, "iPhone Recording 2026-12-09 at 14.00.00.m4a")
        XCTAssertTrue(RecordingNaming.isIPhoneRecording(name))
        XCTAssertEqual(RecordingNaming.date(fromFileName: name, timeZone: zone), date)
        XCTAssertNil(RecordingNaming.date(fromFileName: "notes.m4a"))
    }

    func testTitlesFromFileNamesAndSupportedTypes() {
        XCTAssertEqual(RecordingNaming.title(fromFileName: "q3_budget-review.m4a"), "Q3 budget review")
        XCTAssertEqual(RecordingNaming.title(fromFileName: ".m4a"), "Imported meeting")
        for ext in ["m4a", "mp3", "wav", "mp4", "mov"] {
            XCTAssertTrue(RecordingNaming.supportedExtensions.contains(ext), ext)
        }
        XCTAssertFalse(RecordingNaming.supportedExtensions.contains("txt"))
    }

    func testSpeakerDefaultNames() {
        XCTAssertEqual(Speaker.defaultName(for: "S3"), "Speaker 3")
        XCTAssertEqual(Speaker.defaultName(for: "S12"), "Speaker 12")
        XCTAssertEqual(Speaker.defaultName(for: "X"), "Speaker")
    }
}
