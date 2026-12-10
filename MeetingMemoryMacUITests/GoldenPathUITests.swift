import XCTest

/// Clicks through the golden path like a person would: import the bundled sample, wait for
/// the transcript, search for a phrase and ask a question that comes back with a citation.
///
/// This test takes over the mouse and keyboard while it runs, so it lives in its own scheme
/// (MeetingMemoryUITests) and is meant for a dedicated test Mac or CI runner, not a Mac
/// someone is using. The same path runs in the background in MeetingMemoryTests/GoldenPathTests
/// and in the app's `--self-test` mode.
final class GoldenPathUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testImportTranscribeSearchAndAsk() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        // Empty library: import the sample meeting.
        let importSample = app.buttons["importSampleButton"]
        XCTAssertTrue(importSample.waitForExistence(timeout: 15))
        importSample.click()

        // The transcript appears once the meeting is processed (first run downloads the speech model).
        let line = app.descendants(matching: .any).matching(identifier: "transcriptLine").firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 3600))
        XCTAssertTrue(app.descendants(matching: .any)["summaryText"].waitForExistence(timeout: 300))

        // Search finds a phrase.
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.click()
        search.typeText("onboarding checklist")
        let result = app.descendants(matching: .any).matching(identifier: "searchResult").firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        search.typeKey("a", modifierFlags: .command)
        search.typeKey(.delete, modifierFlags: [])

        // Ask returns an answer that cites the meeting.
        app.descendants(matching: .any)["sidebarAsk"].firstMatch.click()
        let field = app.textFields["askField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("When is the public launch?\n")
        let citation = app.buttons.matching(identifier: "citationButton").firstMatch
        XCTAssertTrue(citation.waitForExistence(timeout: 120))
        XCTAssertTrue(citation.label.contains("Launch Planning Sync"), citation.label)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "answerClaim").firstMatch.exists)

        // Tapping the citation opens the meeting at that moment.
        citation.click()
        XCTAssertTrue(app.descendants(matching: .any)["meetingTitle"].waitForExistence(timeout: 10))
    }
}
