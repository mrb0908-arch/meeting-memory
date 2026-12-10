import AppKit
import MeetingMemoryKit
import SwiftUI
import XCTest
@testable import MeetingMemory

/// Renders the README and website screenshots from the real views, inside the app process
/// and off screen. Runs only when asked:
///
///     TEST_RUNNER_MM_SCREENSHOTS=/path/to/folder xcodebuild test … -only-testing:MeetingMemoryTests/ScreenshotTests
@MainActor
final class ScreenshotTests: XCTestCase {
    func testRenderScreenshots() async throws {
        guard let path = ProcessInfo.processInfo.environment["MM_SCREENSHOTS"], !path.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_MM_SCREENSHOTS to a folder to render screenshots.")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let model = AppModel.shared
        let id = try await SampleMeetingFixture.ready()
        try nameSampleSpeakers(in: id)

        let window = ScreenshotWindow(model: model)
        defer { window.close() }

        model.searchText = ""
        model.sidebarSelection = .allMeetings
        model.open(id)
        try await window.save(folder.appendingPathComponent("mac-meeting-light.png"), appearance: .aqua)
        try await window.save(folder.appendingPathComponent("mac-meeting-dark.png"), appearance: .darkAqua)

        model.searchText = "launch"
        await model.performSearch()
        try await window.save(folder.appendingPathComponent("mac-search.png"), appearance: .aqua)
        model.searchText = ""

        model.clearAnswers()
        await model.ask("What did we decide about pricing?")
        await model.ask("When is the public launch?")
        model.sidebarSelection = .ask
        try await window.save(folder.appendingPathComponent("mac-ask.png"), appearance: .darkAqua)
        try await window.save(folder.appendingPathComponent("mac-ask-light.png"), appearance: .aqua)

        model.sidebarSelection = .actionItems
        try await window.save(folder.appendingPathComponent("mac-action-items.png"), appearance: .aqua)
        model.sidebarSelection = .allMeetings
    }

    /// Gives the sample's voices the names used in its script, as a user would.
    private func nameSampleSpeakers(in id: UUID) throws {
        let model = AppModel.shared
        let segments = try model.store.segments(meetingID: id)
        let lines = ["get started": "Alex", "press kit": "Jordan", "demo video": "Priya"]
        var named = Set<String>()
        for (phrase, name) in lines {
            guard let segment = segments.first(where: { $0.text.lowercased().contains(phrase) }),
                  !named.contains(segment.speakerKey) else { continue }
            named.insert(segment.speakerKey)
            model.renameSpeaker(meetingID: id, key: segment.speakerKey, to: name)
        }
    }
}

/// A window holding the app's real content view, never shown on screen.
@MainActor
private final class ScreenshotWindow {
    private let window: NSWindow

    init(model: AppModel, size: NSSize = NSSize(width: 1320, height: 840)) {
        window = ActiveLookingWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Meeting Memory"
        window.toolbarStyle = .unified
        // The sidebar's translucent material can't be drawn off screen, so these shots use the two-column layout.
        let hosting = NSHostingView(rootView: ContentView(columns: .doubleColumn).environment(model).frame(width: size.width, height: size.height))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        window.contentView = hosting
    }

    func close() {
        window.close()
    }

    func save(_ url: URL, appearance: NSAppearance.Name) async throws {
        window.appearance = NSAppearance(named: appearance)
        // Give SwiftUI a moment to apply state changes and finish async work (search, layout).
        for _ in 0..<25 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
        let frameView = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        let rep = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
    }
}

/// Draws like the frontmost window (active controls and title bar) without ever being shown.
private final class ActiveLookingWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}
