import Foundation
import MeetingMemoryKit
import Observation

/// Watches iCloud Drive › Meeting Memory for recordings uploaded by the iPhone app and imports them.
/// Imported files are moved to the “Imported on Mac” subfolder so they are never imported twice.
@Observable
@MainActor
final class ICloudInboxWatcher {
    enum Status: Equatable {
        case off
        case iCloudDriveUnavailable
        case watching
        case importing(String)
    }

    private(set) var status: Status = .off
    private(set) var lastImport: Date?
    private var timer: Timer?
    private var source: DispatchSourceFileSystemObject?
    private var inFlight = Set<String>()
    private var seenSizes: [String: Int] = [:]
    private let importer: (URL, Date?) async -> Bool

    /// `importer` imports one file (with the recording date when known) and returns true on success.
    init(importer: @escaping (URL, Date?) async -> Bool) {
        self.importer = importer
    }

    var folderURL: URL { AppPaths.iCloudInbox }

    func start() {
        guard timer == nil else { return }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: AppPaths.iCloudDriveRoot.path) else {
            status = .iCloudDriveUnavailable
            return
        }
        try? fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        status = .watching
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.scan() }
        }
        watchFolder()
        Task { await scan() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        source?.cancel()
        source = nil
        status = .off
    }

    private func watchFolder() {
        let descriptor = open(folderURL.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                await self?.scan()
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    /// Looks for new recordings, downloads iCloud placeholders, and imports finished files.
    func scan() async {
        guard status != .off, status != .iCloudDriveUnavailable else { return }
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        guard let items = try? fileManager.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: keys, options: []) else { return }

        for item in items {
            var name = item.lastPathComponent
            // Not-yet-downloaded iCloud files appear as ".Name.m4a.icloud".
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
                let real = folderURL.appendingPathComponent(name)
                if RecordingNaming.supportedExtensions.contains(real.pathExtension.lowercased()) {
                    try? fileManager.startDownloadingUbiquitousItem(at: real)
                }
                continue
            }
            guard !name.hasPrefix("."), RecordingNaming.supportedExtensions.contains(item.pathExtension.lowercased()),
                  !inFlight.contains(name) else { continue }
            let values = try? item.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            if let downloading = values?.ubiquitousItemDownloadingStatus, downloading != .current {
                try? fileManager.startDownloadingUbiquitousItem(at: item)
                continue
            }
            // Wait until the file has stopped growing.
            let size = values?.fileSize ?? 0
            if seenSizes[name] != size || size == 0 {
                seenSizes[name] = size
                continue
            }
            if let modified = values?.contentModificationDate, Date().timeIntervalSince(modified) < 3 { continue }

            inFlight.insert(name)
            status = .importing(name)
            let recordedAt = RecordingNaming.date(fromFileName: name)
            let succeeded = await importer(item, recordedAt)
            if succeeded {
                moveToImported(item)
                lastImport = Date()
            }
            seenSizes[name] = nil
            inFlight.remove(name)
            status = .watching
        }
    }

    private func moveToImported(_ item: URL) {
        let fileManager = FileManager.default
        let folder = folderURL.appendingPathComponent(RecordingNaming.importedSubfolderName, isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        var destination = folder.appendingPathComponent(item.lastPathComponent)
        if fileManager.fileExists(atPath: destination.path) {
            let base = item.deletingPathExtension().lastPathComponent
            destination = folder.appendingPathComponent("\(base) \(Int(Date().timeIntervalSince1970)).\(item.pathExtension)")
        }
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: item, options: .forMoving, writingItemAt: destination, options: .forReplacing, error: &coordinationError) { from, to in
            try? fileManager.moveItem(at: from, to: to)
        }
    }
}
