import Foundation
@testable import MeetingMemoryKit

enum Fixtures {
    /// Calendar pinned to New York so date expectations don't depend on the machine.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    /// Wednesday, December 9, 2026, 10:00 New York time.
    static let wednesday = date(2026, 12, 9, hour: 10)
    /// Monday, December 7, 2026.
    static let monday = date(2026, 12, 7, hour: 10)

    static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    static func day(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func line(_ speaker: String, _ key: String, _ start: TimeInterval, _ text: String) -> TranscriptLine {
        TranscriptLine(start: start, end: start + 5, speakerKey: key, speakerName: speaker, text: text)
    }

    /// The same conversation as Fixtures/SampleMeeting.m4a, as a transcript.
    static let sampleLines: [(String, String, TimeInterval, String)] = [
        ("Alex", "S1", 0.5, "Okay, let's get started. Jordan, Priya, thanks for joining."),
        ("Jordan", "S2", 7.4, "Happy to be here. I have an update on the beta. Most of the feedback from testers was about onboarding."),
        ("Priya", "S3", 16.2, "Same on my side. Testers like the meal planner, but the first run asks too many questions."),
        ("Alex", "S1", 24.0, "Good. So the big question today is the launch date. We had talked about February tenth."),
        ("Jordan", "S2", 30.1, "I don't think February tenth is realistic. App Store review takes at least a week."),
        ("Priya", "S3", 36.5, "Agreed. If we move it to March third, we also get time to fix the onboarding."),
        ("Alex", "S1", 42.0, "Okay. We decided to move the public launch to March third. Let's lock that in."),
        ("Jordan", "S2", 47.3, "Sounds good. I'll update the press kit and the landing page by Friday."),
        ("Alex", "S1", 52.0, "Priya, can you write the onboarding checklist by next Tuesday?"),
        ("Priya", "S3", 55.8, "Yes, I can do that. I'll also record a short demo video for the website."),
        ("Alex", "S1", 61.0, "Great. Next topic is pricing. We're thinking twenty dollars a year for the Premium plan."),
        ("Jordan", "S2", 68.2, "I like that. A monthly price feels like too much for a recipe app."),
        ("Priya", "S3", 73.9, "We should still offer a free trial. Fourteen days feels right."),
        ("Alex", "S1", 78.4, "Let's go with a fourteen day free trial and twenty dollars a year for Premium."),
        ("Jordan", "S2", 83.0, "One risk. The budget for ads is only two thousand dollars, so we need to be careful where we spend it."),
        ("Alex", "S1", 90.1, "We need to review the ad budget before the end of the month. I'll set up a meeting with the marketing team."),
        ("Priya", "S3", 97.6, "Last thing. Who is answering customer questions during launch week?"),
        ("Jordan", "S2", 101.9, "I can cover support during launch week. I'll draft the FAQ tomorrow."),
        ("Alex", "S1", 106.5, "Perfect. To recap: the launch moves to March third, Premium is twenty dollars a year with a fourteen day trial, Jordan updates the press kit by Friday, and Priya writes the onboarding checklist by next Tuesday. Thanks, everyone."),
    ]

    static func sampleTranscript(date: Date = wednesday) -> MeetingTranscript {
        let lines = sampleLines.enumerated().map { index, item -> TranscriptLine in
            let end = index + 1 < sampleLines.count ? sampleLines[index + 1].2 - 0.6 : item.2 + 15
            return TranscriptLine(start: item.2, end: end, speakerKey: item.1, speakerName: item.0, text: item.3)
        }
        return MeetingTranscript(title: "Launch Planning Sync", date: date, duration: 124, lines: lines)
    }

    /// Stores the sample meeting (transcript, speakers, insights) in `store` and returns it.
    @discardableResult
    static func storeSample(in store: MeetingStore, title: String = "Launch Planning Sync", date: Date = wednesday, source: MeetingSource = .sample) throws -> Meeting {
        let meeting = Meeting(title: title, date: date, duration: 124, source: source, audioFile: "Sample.m4a", status: .ready)
        try store.insert(meeting)
        let transcript = sampleTranscript(date: date)
        let drafts = transcript.lines.map { SegmentDraft(start: $0.start, end: $0.end, speakerKey: $0.speakerKey, text: $0.text) }
        let speakers = [("S1", "Alex"), ("S2", "Jordan"), ("S3", "Priya")].enumerated().map { index, pair in
            Speaker(meetingID: meeting.id, key: pair.0, name: pair.1, isUserNamed: true, colorIndex: index)
        }
        try store.replaceTranscript(meetingID: meeting.id, segments: drafts, speakers: speakers)
        return meeting
    }
}

/// Maps a few words to fixed directions so semantic matching is predictable in tests.
struct StubEmbedder: TextEmbedder {
    let identifier = "stub-v1"

    func embed(_ text: String) -> [Float] {
        let lowered = text.lowercased()
        var vector: [Float] = [0, 0, 0, 0.05]
        if ["budget", "money", "dollars", "cost", "spend"].contains(where: lowered.contains) { vector[0] = 1 }
        if ["launch", "release", "ship"].contains(where: lowered.contains) { vector[1] = 1 }
        if ["checklist", "onboarding", "tutorial"].contains(where: lowered.contains) { vector[2] = 1 }
        return VectorMath.normalized(vector)
    }
}
