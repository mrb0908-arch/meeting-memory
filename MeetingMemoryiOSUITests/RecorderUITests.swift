import XCTest

/// Golden path on the iPhone: record, pause, resume, stop, and see the recording sent.
/// Runs with `-uiTesting`, which swaps the microphone for a simulated recorder and uses a temporary folder.
final class RecorderUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testRecordPauseStopAndSend() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        let record = app.buttons["recordButton"]
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["destinationLabel"].exists || app.descendants(matching: .any)["destinationLabel"].exists)
        record.tap()

        let pause = app.buttons["pauseButton"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        let timer = app.staticTexts["timerLabel"]
        let started = NSPredicate(format: "label != %@", "0:00")
        expectation(for: started, evaluatedWith: timer)
        waitForExpectations(timeout: 5)

        pause.tap()
        XCTAssertTrue(app.staticTexts["Paused"].waitForExistence(timeout: 3))
        pause.tap()
        XCTAssertTrue(app.staticTexts["Recording"].waitForExistence(timeout: 3))

        app.buttons["stopButton"].tap()
        XCTAssertTrue(record.waitForExistence(timeout: 5))

        let row = app.descendants(matching: .any)["recordingRow"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Sent to your Mac"), row.label)
    }
}
