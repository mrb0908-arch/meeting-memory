import Foundation
import MeetingMemoryKit

/// The golden path, run headless with `--self-test`: import the sample meeting (`--sample <path>`, or the copy in Debug builds),
/// transcribe it on this Mac, search it and ask it a question. Used to check release builds
/// without anyone touching the screen. Writes a JSON report (`--self-test-report <path>`).
@MainActor
enum SelfTest {
    struct Report: Codable {
        var passed = false
        var steps: [Step] = []
        var transcriptLines = 0
        var speakers = 0
        var actionItems = 0
        var searchTopHit: String?
        var answer: String?
        var citation: String?
        var seconds = 0.0
    }

    struct Step: Codable {
        var name: String
        var passed: Bool
        var detail: String
    }

    static func run(timeout: TimeInterval = 3600) async -> Bool {
        let started = Date()
        var report = Report()
        let model = AppModel.shared

        func record(_ name: String, _ passed: Bool, _ detail: String) {
            report.steps.append(Step(name: name, passed: passed, detail: detail))
            log("\(passed ? "PASS" : "FAIL")  \(name): \(detail)")
        }

        defer {
            report.seconds = Date().timeIntervalSince(started)
            report.passed = !report.steps.isEmpty && report.steps.allSatisfy(\.passed)
            write(report)
            log(report.passed ? "Self-test passed in \(Int(report.seconds)) s" : "Self-test FAILED")
            try? FileManager.default.removeItem(at: AppPaths.home)
        }

        // 1. Import.
        guard let id = await model.importSample() else {
            record("Import sample", false, "No sample meeting: pass --sample <path to Fixtures/SampleMeeting.m4a>")
            return false
        }
        record("Import sample", true, "Imported \(RecordingNaming.title(fromFileName: "SampleMeeting.m4a"))")

        // 2. Transcribe, find speakers, summarize.
        var lastLabel = ""
        let deadline = Date().addingTimeInterval(timeout)
        var meeting = try? model.store.meeting(id)
        while let current = meeting, current.status.isActive, Date() < deadline {
            let label = "\(current.status.label) \(Int(current.progress * 100))% · models: \(describe(model.speech.state))"
            if label != lastLabel { log(label); lastLabel = label }
            try? await Task.sleep(for: .seconds(1))
            meeting = try? model.store.meeting(id)
        }
        guard let meeting, meeting.status == .ready else {
            record("Transcribe", false, meeting?.errorMessage ?? "Timed out or failed (\(meeting?.status.rawValue ?? "missing"))")
            return false
        }
        let segments = (try? model.store.segments(meetingID: id)) ?? []
        let transcript = segments.map(\.text).joined(separator: " ").lowercased()
        report.transcriptLines = segments.count
        record("Transcribe", segments.count >= 5 && transcript.contains("press kit"),
               "\(segments.count) lines; mentions the press kit: \(transcript.contains("press kit"))")

        report.speakers = ((try? model.store.speakers(meetingID: id)) ?? []).count
        record("Find speakers", report.speakers >= 2, "\(report.speakers) speakers")

        report.actionItems = ((try? model.store.actionItems(meetingID: id)) ?? []).count
        let summary = meeting.summary ?? ""
        record("Summarize", !summary.isEmpty && report.actionItems > 0, "\(report.actionItems) action items; summary \(summary.count) characters")

        // 3. Search.
        model.searchText = "onboarding checklist"
        await model.performSearch()
        let hit = model.searchResults.first
        report.searchTopHit = hit?.text
        record("Search", hit?.meetingID == id && (hit?.text.lowercased().contains("onboarding checklist") ?? false),
               hit.map { "Top hit at \(TimeFormat.clock($0.start)): \($0.text)" } ?? "No results")
        model.searchText = ""

        // 4. Ask, with a citation back to the meeting.
        let answer = await model.ask("When is the public launch?")
        let claim = answer.claims.first
        let citation = claim?.citations.first
        report.answer = claim?.text
        report.citation = citation.map { "\($0.meetingTitle) at \(TimeFormat.clock($0.timestamp))" }
        record("Ask", (claim?.text.lowercased().contains("march") ?? false) && citation?.meetingID == id,
               report.answer.map { "\($0) [\(report.citation ?? "no citation")]" } ?? "No answer")

        let offTopic = await model.ask("What is the capital of France?")
        record("Ask stays within meetings", offTopic.notFound, offTopic.notFound ? "Declined to answer" : "Answered an off-topic question")

        return report.steps.allSatisfy(\.passed)
    }

    private static func describe(_ state: SpeechModels.State) -> String {
        switch state {
        case .notDownloaded: return "not downloaded"
        case .working(let progress, let label): return "\(label) \(Int(progress * 100))%"
        case .ready: return "ready"
        case .failed(let message): return "failed: \(message)"
        }
    }

    private static func reportURL() -> URL {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--self-test-report"), index + 1 < arguments.count {
            return URL(fileURLWithPath: arguments[index + 1])
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("MeetingMemorySelfTest.json")
    }

    private static func write(_ report: Report) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(report) else { return }
        try? data.write(to: reportURL(), options: .atomic)
    }

    private static func log(_ line: String) {
        FileHandle.standardError.write(Data("[self-test] \(line)\n".utf8))
    }
}
