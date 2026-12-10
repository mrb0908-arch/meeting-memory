import Foundation
import MeetingMemoryKit

enum UploadError: LocalizedError {
    case noFolder
    case folderUnavailable

    var errorDescription: String? {
        switch self {
        case .noFolder: return "choose a folder first"
        case .folderUnavailable: return "the folder isn't available"
        }
    }
}

/// Copies finished recordings into the iCloud Drive folder the Mac app watches
/// (iCloud Drive › Meeting Memory). The folder is picked once and remembered with a bookmark.
@MainActor
final class CloudUploader {
    private let defaults: UserDefaults
    private static let bookmarkKey = "uploadFolderBookmark"
    private static let directPathKey = "uploadFolderDirectPath"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var hasFolder: Bool {
        defaults.data(forKey: Self.bookmarkKey) != nil || defaults.string(forKey: Self.directPathKey) != nil
    }

    /// "iCloud Drive › Meeting Memory" style description of where files go.
    var destinationDescription: String? {
        guard hasFolder, let folder = try? withDestination({ $0 }) else { return nil }
        let path = folder.path
        if path.contains("com~apple~CloudDocs") || path.contains("Mobile Documents") {
            return "iCloud Drive › \(folder.lastPathComponent)"
        }
        return folder.lastPathComponent
    }

    /// Remembers a folder chosen in the Files picker. Uses a "Meeting Memory" folder inside it unless it is one.
    func setFolder(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(bookmark, forKey: Self.bookmarkKey)
        defaults.removeObject(forKey: Self.directPathKey)
    }

    /// Uses a plain folder (tests and UI tests).
    func setDirectFolder(_ url: URL) {
        defaults.set(url.path, forKey: Self.directPathKey)
        defaults.removeObject(forKey: Self.bookmarkKey)
    }

    func forgetFolder() {
        defaults.removeObject(forKey: Self.bookmarkKey)
        defaults.removeObject(forKey: Self.directPathKey)
    }

    /// Copies `file` into the destination folder (replacing a partial copy if one exists).
    func upload(_ file: URL) throws {
        try withDestination { folder in
            let destination = folder.appendingPathComponent(file.lastPathComponent)
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinationError) { target in
                do {
                    if FileManager.default.fileExists(atPath: target.path) {
                        try FileManager.default.removeItem(at: target)
                    }
                    try FileManager.default.copyItem(at: file, to: target)
                } catch {
                    copyError = error
                }
            }
            if let error = coordinationError ?? copyError { throw error }
        }
    }

    /// Runs `body` with the destination folder accessible.
    private func withDestination<T>(_ body: (URL) throws -> T) throws -> T {
        if let path = defaults.string(forKey: Self.directPathKey) {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try body(folder)
        }
        guard let bookmark = defaults.data(forKey: Self.bookmarkKey) else { throw UploadError.noFolder }
        var stale = false
        let picked = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        let accessing = picked.startAccessingSecurityScopedResource()
        defer { if accessing { picked.stopAccessingSecurityScopedResource() } }
        if stale, let refreshed = try? picked.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(refreshed, forKey: Self.bookmarkKey)
        }
        var folder = picked
        if picked.lastPathComponent != RecordingNaming.iCloudFolderName {
            folder = picked.appendingPathComponent(RecordingNaming.iCloudFolderName, isDirectory: true)
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordinationError) { target in
                try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            }
        }
        guard FileManager.default.fileExists(atPath: folder.path) else { throw UploadError.folderUnavailable }
        return try body(folder)
    }
}
