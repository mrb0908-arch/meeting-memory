import Foundation

/// Where Meeting Memory keeps its files. Everything lives under Application Support on this Mac.
enum AppPaths {
    /// `--self-test` imports the bundled sample, runs it through the whole pipeline without
    /// showing a window, writes a report and quits. Used to check release builds.
    static let isSelfTest = ProcessInfo.processInfo.arguments.contains("--self-test")

    /// True while XCTest, the UI tests or the self-test drive the app; they get a throwaway library.
    static let isTesting: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || ProcessInfo.processInfo.arguments.contains("-uiTesting")
            || isSelfTest
    }()

    /// Hosted unit tests and the self-test run in the background: no window, no focus taken.
    static let isHeadless: Bool = isSelfTest || (isTesting && !ProcessInfo.processInfo.arguments.contains("-uiTesting"))

    private static let fileManager = FileManager.default

    /// ~/Library/Application Support/Meeting Memory
    static let applicationSupport: URL = {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Meeting Memory", isDirectory: true)
    }()

    /// The library (database + audio). Tests use a fresh temporary folder.
    static let home: URL = {
        if isTesting {
            return fileManager.temporaryDirectory
                .appendingPathComponent("MeetingMemoryTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return applicationSupport
    }()

    static var databaseURL: URL { home.appendingPathComponent("Library.sqlite") }
    static var audioFolder: URL { home.appendingPathComponent("Audio", isDirectory: true) }
    static var exportsFolder: URL { home.appendingPathComponent("Exports", isDirectory: true) }
    /// Recordings being captured right now. Anything left here after a crash is recovered on launch.
    static var inProgressFolder: URL { home.appendingPathComponent("Recording In Progress", isDirectory: true) }
    /// Speech models are shared by the app and its tests so they download only once.
    static var modelsFolder: URL { applicationSupport.appendingPathComponent("Models", isDirectory: true) }

    /// iCloud Drive's "Meeting Memory" folder, which the iPhone app uploads into.
    static var iCloudDriveRoot: URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    static var iCloudInbox: URL {
        iCloudDriveRoot.appendingPathComponent("Meeting Memory", isDirectory: true)
    }

    static func prepare() throws {
        for folder in [home, audioFolder, exportsFolder, inProgressFolder, modelsFolder] {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    static func audioURL(for relativePath: String) -> URL {
        home.appendingPathComponent(relativePath)
    }
}
