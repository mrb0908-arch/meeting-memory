import XCTest
@testable import MeetingMemoryKit

final class MeetingStoreTests: XCTestCase {
    func testMeetingRoundTrip() throws {
        let store = try MeetingStore.inMemory()
        var meeting = Meeting(title: "Weekly sync", date: Fixtures.wednesday, duration: 1800, source: .recorded, audioFile: "Recordings/a.m4a", originalFileName: "a.m4a")
        try store.insert(meeting)
        var loaded = try XCTUnwrap(try store.meeting(meeting.id))
        XCTAssertEqual(loaded.title, "Weekly sync")
        XCTAssertEqual(loaded.source, .recorded)
        XCTAssertEqual(loaded.status, .queued)
        XCTAssertEqual(loaded.date.timeIntervalSince1970, meeting.date.timeIntervalSince1970, accuracy: 0.001)

        try store.rename(meeting.id, title: "Weekly product sync")
        try store.updateStatus(meeting.id, status: .transcribing, progress: 0.4)
        loaded = try XCTUnwrap(try store.meeting(meeting.id))
        XCTAssertEqual(loaded.title, "Weekly product sync")
        XCTAssertEqual(loaded.status, .transcribing)
        XCTAssertEqual(loaded.progress, 0.4, accuracy: 0.0001)
        XCTAssertEqual(try store.unfinishedMeetingIDs(), [meeting.id])

        try store.updateStatus(meeting.id, status: .failed, error: "File is damaged")
        loaded = try XCTUnwrap(try store.meeting(meeting.id))
        XCTAssertEqual(loaded.errorMessage, "File is damaged")
        XCTAssertTrue(try store.unfinishedMeetingIDs().isEmpty)

        meeting = loaded
        meeting.summary = "Short summary"
        try store.update(meeting)
        XCTAssertEqual(try store.meeting(meeting.id)?.summary, "Short summary")
        XCTAssertEqual(try store.meetings().count, 1)
    }

    func testTranscriptReplaceKeepsSearchIndexInSync() throws {
        let store = try MeetingStore.inMemory()
        let meeting = try Fixtures.storeSample(in: store)
        let segments = try store.segments(meetingID: meeting.id)
        XCTAssertEqual(segments.count, Fixtures.sampleLines.count)
        XCTAssertEqual(segments.map(\.index), Array(0..<segments.count))
        XCTAssertFalse(try store.fullTextSearch("\"press\" AND \"kit\"", limit: 10).isEmpty)

        try store.replaceTranscript(meetingID: meeting.id, segments: [
            SegmentDraft(start: 0, end: 3, speakerKey: "S1", text: "Completely different words now.", words: [Word(text: "Completely", start: 0, end: 0.5)]),
        ], speakers: [Speaker(meetingID: meeting.id, key: "S1", name: "Speaker 1")])
        XCTAssertTrue(try store.fullTextSearch("\"press\"", limit: 10).isEmpty, "Old lines leave the index")
        XCTAssertEqual(try store.fullTextSearch("\"different\"", limit: 10).count, 1)
        XCTAssertEqual(try store.segments(meetingID: meeting.id).first?.words.first?.text, "Completely")
    }

    func testDeletingAMeetingRemovesEverything() throws {
        let store = try MeetingStore.inMemory()
        let meeting = try Fixtures.storeSample(in: store)
        let insights = LocalInsightsGenerator(calendar: Fixtures.calendar).generate(for: Fixtures.sampleTranscript())
        try store.saveInsights(meetingID: meeting.id, insights: insights, note: nil)
        try store.delete(meeting.id)
        XCTAssertNil(try store.meeting(meeting.id))
        XCTAssertEqual(try store.segmentCount(), 0)
        XCTAssertTrue(try store.speakers(meetingID: meeting.id).isEmpty)
        XCTAssertTrue(try store.actionItems(meetingID: meeting.id).isEmpty)
        XCTAssertTrue(try store.decisions(meetingID: meeting.id).isEmpty)
        XCTAssertTrue(try store.fullTextSearch("\"launch\"", limit: 10).isEmpty)
    }

    func testInsightsRoundTripAndKeepDoneStateOnRerun() throws {
        let store = try MeetingStore.inMemory()
        let meeting = try Fixtures.storeSample(in: store)
        let insights = LocalInsightsGenerator(calendar: Fixtures.calendar).generate(for: Fixtures.sampleTranscript())
        try store.saveInsights(meetingID: meeting.id, insights: insights, note: "note")

        let loaded = try XCTUnwrap(try store.meeting(meeting.id))
        XCTAssertEqual(loaded.summary, insights.summary)
        XCTAssertEqual(loaded.keyPoints, insights.keyPoints)
        XCTAssertEqual(loaded.topics, insights.topics)
        XCTAssertEqual(loaded.insightsOrigin, .onDevice)
        XCTAssertEqual(loaded.insightsNote, "note")

        var items = try store.actionItems(meetingID: meeting.id)
        XCTAssertEqual(items.map(\.text), insights.actionItems.map(\.text))
        XCTAssertEqual(try store.decisions(meetingID: meeting.id).count, insights.decisions.count)
        XCTAssertEqual(try store.openActionItemCounts()[meeting.id], items.count)

        try store.setActionItemDone(items[0].id, meetingID: meeting.id, done: true)
        try store.setReminderIDs([items[1].id: "reminder-1"], meetingID: meeting.id)
        try store.saveInsights(meetingID: meeting.id, insights: insights, note: nil)
        items = try store.actionItems(meetingID: meeting.id)
        XCTAssertTrue(items[0].isDone, "Done state survives re-running insights")
        XCTAssertEqual(items[1].reminderID, "reminder-1")
        XCTAssertEqual(try store.openActionItemCounts()[meeting.id], items.count - 1)
        XCTAssertEqual(Fixtures.day(items.first { $0.text.contains("FAQ") }?.dueDate), "2026-12-10")
    }

    func testRenamingASpeakerUpdatesTheirActionItems() throws {
        let store = try MeetingStore.inMemory()
        let meeting = try Fixtures.storeSample(in: store)
        let insights = LocalInsightsGenerator(calendar: Fixtures.calendar).generate(for: Fixtures.sampleTranscript())
        try store.saveInsights(meetingID: meeting.id, insights: insights, note: nil)

        try store.renameSpeaker(meetingID: meeting.id, key: "S2", name: "  Jordan Lee ")
        let speaker = try XCTUnwrap(try store.speakers(meetingID: meeting.id).first { $0.key == "S2" })
        XCTAssertEqual(speaker.name, "Jordan Lee")
        XCTAssertTrue(speaker.isUserNamed)
        XCTAssertFalse(speaker.isRecognized)
        let jordanItems = try store.actionItems(meetingID: meeting.id).filter { $0.ownerSpeakerKey == "S2" }
        XCTAssertFalse(jordanItems.isEmpty)
        XCTAssertTrue(jordanItems.allSatisfy { $0.owner == "Jordan Lee" })
        XCTAssertEqual(try store.transcript(for: meeting).lines[1].speakerName, "Jordan Lee")

        try store.renameSpeaker(meetingID: meeting.id, key: "S2", name: "   ")
        XCTAssertEqual(try store.speakers(meetingID: meeting.id).first { $0.key == "S2" }?.name, "Jordan Lee", "Blank names are ignored")
    }

    func testVoiceSamplesComeFromNamedSpeakersWithEmbeddings() throws {
        let store = try MeetingStore.inMemory()
        let first = Meeting(title: "One", date: Fixtures.wednesday, source: .recorded, audioFile: "1.m4a")
        try store.insert(first)
        try store.replaceTranscript(meetingID: first.id, segments: [], speakers: [
            Speaker(meetingID: first.id, key: "S1", name: "Speaker 1", embedding: [1, 0, 0]),
            Speaker(meetingID: first.id, key: "S2", name: "Speaker 2", embedding: [0, 1, 0]),
            Speaker(meetingID: first.id, key: "S3", name: "Speaker 3"),
        ])
        XCTAssertTrue(try store.namedVoiceSamples().isEmpty, "Default names don't teach voice memory")
        try store.renameSpeaker(meetingID: first.id, key: "S1", name: "Alex")
        try store.renameSpeaker(meetingID: first.id, key: "S3", name: "Priya")
        let samples = try store.namedVoiceSamples()
        XCTAssertEqual(samples.map(\.name), ["Alex"], "Speakers without a voice embedding are skipped")
        XCTAssertEqual(samples.first?.embedding, [1, 0, 0])

        try store.forgetVoice(named: "alex")
        XCTAssertTrue(try store.namedVoiceSamples().isEmpty)
        XCTAssertEqual(try store.speakers(meetingID: first.id).first?.name, "Alex", "Forgetting a voice keeps existing names")
    }

    func testRecognizedNamesNeverReplaceTypedNames() throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Voices", date: Fixtures.wednesday, source: .recorded, audioFile: "v.m4a")
        try store.insert(meeting)
        try store.replaceTranscript(meetingID: meeting.id, segments: [], speakers: [
            Speaker(meetingID: meeting.id, key: "S1", name: "Speaker 1", embedding: [1, 0]),
            Speaker(meetingID: meeting.id, key: "S2", name: "Speaker 2", embedding: [0, 1]),
        ])
        try store.saveInsights(meetingID: meeting.id, insights: MeetingInsights(
            summary: "s", keyPoints: [], topics: [], decisions: [],
            actionItems: [ActionItemDraft(text: "Send the deck", owner: "Speaker 1", ownerSpeakerKey: "S1")],
            origin: .onDevice
        ), note: nil)
        XCTAssertEqual(try store.unnamedVoices().count, 2)

        try store.renameSpeaker(meetingID: meeting.id, key: "S2", name: "Dana")
        try store.applyRecognizedNames(meetingID: meeting.id, names: ["S1": "Alex", "S2": "Priya"])
        let speakers = try store.speakers(meetingID: meeting.id)
        XCTAssertEqual(speakers.first { $0.key == "S1" }?.name, "Alex")
        XCTAssertTrue(speakers.first { $0.key == "S1" }?.isRecognized ?? false)
        XCTAssertEqual(speakers.first { $0.key == "S2" }?.name, "Dana", "A typed name wins over a recognized one")
        XCTAssertEqual(try store.actionItems(meetingID: meeting.id).first?.owner, "Alex")
        XCTAssertTrue(try store.unnamedVoices().isEmpty)
        XCTAssertEqual(try store.allActionItems().map(\.text), ["Send the deck"])
    }

    func testObserversHearAboutChanges() throws {
        let store = try MeetingStore.inMemory()
        let changes = LockedArray<MeetingStore.Change>()
        let token = store.observe { changes.append($0) }
        let meeting = Meeting(title: "Observed", date: Fixtures.wednesday, source: .imported, audioFile: "x.m4a")
        try store.insert(meeting)
        try store.updateStatus(meeting.id, status: .ready)
        store.removeObserver(token)
        try store.delete(meeting.id)
        XCTAssertTrue(changes.values.contains(.library))
        XCTAssertTrue(changes.values.contains(.meeting(meeting.id)))
        XCTAssertEqual(changes.values.filter { $0 == .library }.count, 1, "No events after removing the observer")
    }

    func testMetadataAndOnDiskDatabase() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("library.sqlite").path
        do {
            let store = try MeetingStore(path: path)
            try store.setMetadata("embedder", "x")
            try Fixtures.storeSample(in: store)
        }
        let reopened = try MeetingStore(path: path)
        XCTAssertEqual(try reopened.metadata("embedder"), "x")
        XCTAssertEqual(try reopened.meetings().count, 1)
        try reopened.setMetadata("embedder", nil)
        XCTAssertNil(try reopened.metadata("embedder"))
    }

    func testVectorCodingRoundTrip() {
        let vector: [Float] = [0.25, -1, 3.5, 0]
        XCTAssertEqual(VectorCoding.vector(from: VectorCoding.data(from: vector)), vector)
        XCTAssertNil(VectorCoding.vector(from: nil))
    }
}

/// Thread-safe collector for observer callbacks.
final class LockedArray<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []
    func append(_ element: Element) { lock.lock(); storage.append(element); lock.unlock() }
    var values: [Element] { lock.lock(); defer { lock.unlock() }; return storage }
}
