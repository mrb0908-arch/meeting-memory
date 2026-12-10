import AppKit
import MeetingMemoryKit
import SwiftUI

@main
struct MeetingMemoryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Meeting Memory", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 600)
        }
        .defaultSize(width: 1320, height: 840)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra(isInserted: Binding(
            get: { model.recorder.showsMenuBarItem },
            set: { model.recorder.showsMenuBarItem = $0 }
        )) {
            RecordingMenu()
                .environment(model)
        } label: {
            RecordingMenuLabel(recorder: model.recorder)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Tests and the self-test work in the background and never take focus.
        if AppPaths.isHeadless { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            AppModel.shared.start()
            if AppPaths.isHeadless {
                for window in NSApp.windows { window.orderOut(nil) }
            }
            if AppPaths.isSelfTest {
                let passed = await SelfTest.run()
                exit(passed ? 0 : 1)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            AppModel.shared.start()
            _ = AppModel.shared.handleDrop(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Headless runs hide the window on purpose and keep going.
        if AppPaths.isHeadless { return false }
        return MainActor.assumeIsolated { !AppModel.shared.recorder.isActive }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let recorder = AppModel.shared.recorder
            guard recorder.isRecording else { return .terminateNow }
            // Save the recording before quitting.
            Task { @MainActor in
                await recorder.stop()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Meeting Memory") { AboutPanel.show() }
        }
        CommandGroup(replacing: .newItem) {
            Button(model.recorder.isRecording ? "Stop Recording" : "New Recording") {
                model.toggleRecording()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Button("Import Audio or Video…") {
                model.chooseFilesToImport()
            }
            .keyboardShortcut("i", modifiers: [.command])

            if model.hasSample {
                Button("Add Sample Meeting") {
                    Task { await model.importSample() }
                }
            }
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Export Meeting Note…") {
                if let id = model.selectedMeetingID { model.exportMarkdown(meetingID: id) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(model.selectedMeetingID == nil)
        }
        CommandMenu("Meeting") {
            Button(model.player.isPlaying ? "Pause" : "Play") { model.player.togglePlay() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(model.player.meetingID == nil)
            Button("Back 15 Seconds") { model.player.skip(by: -15) }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                .disabled(model.player.meetingID == nil)
            Button("Forward 15 Seconds") { model.player.skip(by: 15) }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled(model.player.meetingID == nil)
            Divider()
            Button(model.recorder.state == .paused ? "Resume Recording" : "Pause Recording") {
                model.recorder.togglePause()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(!model.recorder.isRecording)
            Divider()
            Button("Ask Your Meetings") { model.sidebarSelection = .ask }
                .keyboardShortcut("k", modifiers: [.command])
            Button("Add to Reminders") {
                if let id = model.selectedMeetingID { model.addToReminders(meetingID: id) }
            }
            .disabled(model.selectedMeetingID == nil)
        }
    }
}

/// The standard About window, with the open-source licences (Acknowledgements.txt) as its credits.
enum AboutPanel {
    @MainActor
    static func show() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            // labelColor keeps the text readable in both light and dark mode.
            options[.credits] = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.labelColor,
            ])
        }
        NSApp.orderFrontStandardAboutPanel(options: options)
        NSApp.activate()
    }
}
