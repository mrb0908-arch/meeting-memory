import Foundation
import MeetingMemoryKit

/// Upload progress of one recording to the iCloud Drive folder.
enum UploadState: Codable, Hashable {
    case pending
    case uploading
    case uploaded
    case failed(String)

    var label: String {
        switch self {
        case .pending: return "Waiting to send"
        case .uploading: return "Sending…"
        case .uploaded: return "Sent to your Mac"
        case .failed(let reason): return "Not sent: \(reason)"
        }
    }
}

struct LocalRecording: Identifiable, Codable, Hashable {
    var fileName: String
    var date: Date
    var duration: TimeInterval
    var upload: UploadState

    var id: String { fileName }

    var title: String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Recordings kept on the phone (Documents/Recordings) plus their upload state (Documents/recordings.json).
@MainActor
final class RecordingLibrary {
    let folder: URL
    private let indexURL: URL
    private(set) var recordings: [LocalRecording] = []

    init(root: URL) {
        folder = root.appendingPathComponent("Recordings", isDirectory: true)
        indexURL = root.appendingPathComponent("recordings.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
    }

    static var defaultRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func url(for recording: LocalRecording) -> URL {
        folder.appendingPathComponent(recording.fileName)
    }

    /// A fresh file URL for a recording that starts now.
    func newRecordingURL(date: Date = Date()) -> URL {
        var name = RecordingNaming.iPhoneFileName(for: date)
        var counter = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = RecordingNaming.iPhoneFileName(for: date).replacingOccurrences(of: ".m4a", with: " \(counter).m4a")
            counter += 1
        }
        return folder.appendingPathComponent(name)
    }

    func add(fileURL: URL, date: Date, duration: TimeInterval) -> LocalRecording {
        let recording = LocalRecording(fileName: fileURL.lastPathComponent, date: date, duration: duration, upload: .pending)
        recordings.insert(recording, at: 0)
        save()
        return recording
    }

    func setUpload(_ state: UploadState, for fileName: String) {
        guard let index = recordings.firstIndex(where: { $0.fileName == fileName }) else { return }
        recordings[index].upload = state
        save()
    }

    func delete(_ recording: LocalRecording) {
        try? FileManager.default.removeItem(at: url(for: recording))
        recordings.removeAll { $0.fileName == recording.fileName }
        save()
    }

    var pending: [LocalRecording] {
        recordings.filter {
            switch $0.upload {
            case .pending, .failed, .uploading: return true
            case .uploaded: return false
            }
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let stored = try? JSONDecoder().decode([LocalRecording].self, from: data) else { return }
        // Keep only entries whose audio still exists; an upload cut off mid-way is retried.
        recordings = stored.filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.fileName).path) }
            .map { recording in
                var copy = recording
                if copy.upload == .uploading { copy.upload = .pending }
                return copy
            }
            .sorted { $0.date > $1.date }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(recordings) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
