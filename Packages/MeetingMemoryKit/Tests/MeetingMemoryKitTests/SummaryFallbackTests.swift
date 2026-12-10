import XCTest
@testable import MeetingMemoryKit

private struct FailingRemote: RemoteInsightsGenerating {
    let error: Error
    func generateInsights(for transcript: MeetingTranscript) async throws -> MeetingInsights { throw error }
}

private struct FixedRemote: RemoteInsightsGenerating {
    let insights: MeetingInsights
    func generateInsights(for transcript: MeetingTranscript) async throws -> MeetingInsights { insights }
}

final class SummaryFallbackTests: XCTestCase {
    private let local = LocalInsightsGenerator(calendar: Fixtures.calendar)

    func testWithoutAKeyTheSummaryIsWrittenOnDevice() async {
        let service = InsightsService(local: local, remote: nil)
        let result = await service.generate(for: Fixtures.sampleTranscript())
        XCTAssertEqual(result.insights.origin, .onDevice)
        XCTAssertNil(result.note)
        XCTAssertFalse(result.insights.summary.isEmpty)
        XCTAssertFalse(result.insights.actionItems.isEmpty)
        XCTAssertFalse(result.insights.decisions.isEmpty)
    }

    func testRemoteFailureFallsBackToOnDeviceWithAnExplanation() async {
        let service = InsightsService(local: local, remote: FailingRemote(error: LLMError.invalidKey))
        let result = await service.generate(for: Fixtures.sampleTranscript())
        XCTAssertEqual(result.insights.origin, .onDevice)
        XCTAssertFalse(result.insights.summary.isEmpty)
        XCTAssertEqual(result.insights.actionItems.count, local.generate(for: Fixtures.sampleTranscript()).actionItems.count)
        let note = try? XCTUnwrap(result.note)
        XCTAssertTrue(note?.contains("the API key was not accepted") ?? false, note ?? "nil")
        XCTAssertTrue(note?.contains("on-device") ?? false)
    }

    func testNetworkFailureFallsBack() async {
        let service = InsightsService(local: local, remote: FailingRemote(error: URLError(.notConnectedToInternet)))
        let result = await service.generate(for: Fixtures.sampleTranscript())
        XCTAssertEqual(result.insights.origin, .onDevice)
        XCTAssertNotNil(result.note)
    }

    func testEmptyRemoteSummaryFallsBack() async {
        let empty = MeetingInsights(summary: "  ", keyPoints: [], topics: [], decisions: [], actionItems: [], origin: .claude)
        let service = InsightsService(local: local, remote: FixedRemote(insights: empty))
        let result = await service.generate(for: Fixtures.sampleTranscript())
        XCTAssertEqual(result.insights.origin, .onDevice)
        XCTAssertNotNil(result.note)
    }

    func testRemoteSuccessIsUsedAsIs() async {
        let remote = MeetingInsights(
            summary: "The team moved launch to March 3.", keyPoints: [KeyPoint(text: "Launch moves", timestamp: 42)],
            topics: ["Launch"], decisions: [DecisionDraft(text: "Launch on March 3", timestamp: 42)],
            actionItems: [ActionItemDraft(text: "Update the press kit", owner: "Jordan", timestamp: 47)], origin: .claude
        )
        let service = InsightsService(local: local, remote: FixedRemote(insights: remote))
        let result = await service.generate(for: Fixtures.sampleTranscript())
        XCTAssertEqual(result.insights.origin, .claude)
        XCTAssertEqual(result.insights.summary, "The team moved launch to March 3.")
        XCTAssertNil(result.note)
    }

    func testEmptyTranscriptNeverCallsTheRemoteModel() async {
        let transcript = MeetingTranscript(title: "Silence", date: Fixtures.wednesday, duration: 30, lines: [])
        let service = InsightsService(local: local, remote: FailingRemote(error: LLMError.network("should not be called")))
        let result = await service.generate(for: transcript)
        XCTAssertNil(result.note)
        XCTAssertEqual(result.insights.summary, "No speech was detected in this recording.")
        XCTAssertTrue(result.insights.actionItems.isEmpty)
        XCTAssertTrue(result.insights.keyPoints.isEmpty)
    }

    func testExtractiveSummaryDescribesTheMeeting() {
        let insights = local.generate(for: Fixtures.sampleTranscript())
        let summary = insights.summary
        XCTAssertTrue(summary.hasPrefix("2-minute meeting with Alex, Jordan and Priya"), summary)
        XCTAssertTrue(summary.contains("2 decisions and 7 action items captured."), summary)
        XCTAssertLessThan(summary.count, 900)

        XCTAssertGreaterThanOrEqual(insights.keyPoints.count, 3)
        XCTAssertLessThanOrEqual(insights.keyPoints.count, 7)
        XCTAssertEqual(insights.keyPoints.map(\.timestamp), insights.keyPoints.map(\.timestamp).sorted(), "Key points follow the meeting's order")
        for point in insights.keyPoints {
            XCTAssertFalse(TextTools.isFiller(point.text), point.text)
            XCTAssertTrue((0...124).contains(point.timestamp))
        }
        XCTAssertFalse(insights.topics.isEmpty)
        XCTAssertTrue(insights.topics.contains { $0.localizedCaseInsensitiveContains("launch") }, "\(insights.topics)")
    }

    func testDecisionsAreFoundAndHedgesAreNot() {
        let decisions = DecisionExtractor().extract(from: Fixtures.sampleTranscript())
        XCTAssertEqual(decisions.map(\.text), [
            "We decided to move the public launch to March third.",
            "Let's go with a fourteen day free trial and twenty dollars a year for Premium.",
        ])
        XCTAssertEqual(decisions[0].timestamp, 42.0, accuracy: 2.0)

        let extractor = DecisionExtractor()
        XCTAssertFalse(extractor.isDecision("Should we go with the blue design?"))
        XCTAssertFalse(extractor.isDecision("We haven't decided on the venue yet."))
        XCTAssertFalse(extractor.isDecision("If we agreed on that, we would ship sooner."))
        XCTAssertFalse(extractor.isDecision("Let's get started with the agenda for today."))
        XCTAssertTrue(extractor.isDecision("We agreed to hire two more support people."))
        XCTAssertTrue(extractor.isDecision("The final decision is to keep the free tier."))
    }

    func testSummaryWorksForAOneSpeakerVoiceNote() {
        let transcript = MeetingTranscript(title: "Voice note", date: Fixtures.wednesday, duration: 40, lines: [
            Fixtures.line("Speaker 1", "S1", 0, "Quick note to self about the quarterly report."),
            Fixtures.line("Speaker 1", "S1", 8, "The revenue numbers look strong but churn went up in October."),
            Fixtures.line("Speaker 1", "S1", 16, "I'll email the finance team about the churn numbers on Monday."),
        ])
        let insights = local.generate(for: transcript)
        XCTAssertTrue(insights.summary.hasPrefix("1-minute meeting with Speaker 1"), insights.summary)
        XCTAssertEqual(insights.actionItems.first?.text, "Email the finance team about the churn numbers")
        XCTAssertEqual(Fixtures.day(insights.actionItems.first?.dueDate), "2026-12-14")
    }

    func testTopicsLeaveOutDates() {
        let lines = [
            ("S1", "Can you send the press kit by next Tuesday?"),
            ("S2", "Yes, the press kit goes out next Tuesday, and the onboarding checklist on Friday."),
            ("S1", "Great, the onboarding checklist on Friday works, and the press kit next Tuesday."),
        ]
        var start = 0.0
        let parsed = lines.map { line -> TranscriptLine in
            defer { start += 5 }
            return TranscriptLine(start: start, end: start + 4, speakerKey: line.0, speakerName: line.0, text: line.1)
        }
        let topics = ExtractiveSummarizer.topics(in: MeetingTranscript(title: "Example", date: Fixtures.wednesday, duration: start, lines: parsed))
        XCTAssertFalse(topics.isEmpty)
        for topic in topics {
            XCTAssertFalse(["tuesday", "friday", "next tuesday"].contains(topic.lowercased()), topic)
        }
        XCTAssertTrue(topics.contains { $0.lowercased().contains("press kit") }, "\(topics)")
    }

    func testTopicsLeaveOutPeople() {
        let topics = ExtractiveSummarizer.topics(in: Fixtures.sampleTranscript())
        let names: Set<String> = ["alex", "jordan", "priya"]
        XCTAssertTrue(topics.allSatisfy { !names.contains($0.lowercased()) }, "\(topics)")
    }
}
