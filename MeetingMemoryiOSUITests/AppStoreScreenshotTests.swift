import XCTest

/// App Store screenshots of the real app, captured in the Simulator. Opt-in:
///
///     Scripts/appstore-screenshots.sh
///
/// which runs this test on a 6.9-inch iPhone simulator with `TEST_RUNNER_MM_APPSTORE_SHOTS=1`
/// and exports the screenshots kept in the result bundle to `AppStore/screenshots/`.
/// Uses `-uiTesting -seedRecordings`: three earlier recordings, already sent, and a simulated microphone.
final class AppStoreScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["MM_APPSTORE_SHOTS"] != nil else {
            throw XCTSkip("Set TEST_RUNNER_MM_APPSTORE_SHOTS=1 to capture App Store screenshots.")
        }
    }

    @MainActor
    func testCaptureAppStoreScreenshots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-seedRecordings"]
        app.launch()

        let record = app.buttons["recordButton"]
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["recordingRow"].firstMatch.waitForExistence(timeout: 5))

        record.tap()
        let pause = app.buttons["pauseButton"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        sleep(14)
        keep("1-recording")

        pause.tap()
        XCTAssertTrue(app.staticTexts["Paused"].waitForExistence(timeout: 3))
        keep("2-paused")

        app.buttons["stopButton"].tap()
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        let newest = app.descendants(matching: .any)["recordingRow"].firstMatch
        let sent = NSPredicate(format: "label CONTAINS %@", "Sent to your Mac")
        expectation(for: sent, evaluatedWith: newest)
        waitForExpectations(timeout: 10)
        keep("3-sent")
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
