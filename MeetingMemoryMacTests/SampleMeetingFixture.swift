import Foundation
import MeetingMemoryKit
import XCTest
@testable import MeetingMemory

/// Imports the bundled 2-minute sample meeting once per test run and waits until the
/// on-device pipeline (speech model download on first run, transcription, speakers,
/// search index, summary) has finished with it.
@MainActor
enum SampleMeetingFixture {
    private static var readyID: UUID?

    static func ready(timeout: TimeInterval = 3600) async throws -> UUID {
        let model = AppModel.shared
        model.start()
        if let readyID, (try? model.store.meeting(readyID))?.status == .ready {
            return readyID
        }
        let imported = await model.importSample()
        let id = try XCTUnwrap(imported, "The bundled sample meeting could not be imported")

        let deadline = Date().addingTimeInterval(timeout)
        var lastLine = ""
        while Date() < deadline {
            let meeting = try XCTUnwrap(try model.store.meeting(id))
            if !meeting.status.isActive {
                guard meeting.status == .ready else {
                    throw Failure("Processing failed: \(meeting.errorMessage ?? meeting.status.rawValue)")
                }
                readyID = id
                return id
            }
            let line = "\(meeting.status.label) \(Int(meeting.progress * 100))%"
            if line != lastLine {
                print("[sample meeting] \(line)")
                lastLine = line
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw Failure("Timed out after \(Int(timeout)) s waiting for the sample meeting")
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
