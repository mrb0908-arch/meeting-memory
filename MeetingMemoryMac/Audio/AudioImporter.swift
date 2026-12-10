import AVFoundation
import MeetingMemoryKit
import UniformTypeIdentifiers

enum ImportError: LocalizedError {
    case unsupported(String)
    case noAudio(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let name): return "“\(name)” isn't an audio or video file Meeting Memory can read."
        case .noAudio(let name): return "“\(name)” has no audio track."
        case .unreadable(let name): return "“\(name)” couldn't be read."
        }
    }
}

/// Copies audio into the library (or pulls the soundtrack out of a video) and measures it.
enum AudioImporter {
    struct Imported {
        var relativePath: String
        var duration: TimeInterval
    }

    static func isSupported(_ url: URL) -> Bool {
        if RecordingNaming.supportedExtensions.contains(url.pathExtension.lowercased()) { return true }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie)
    }

    static func isVideo(_ url: URL) -> Bool {
        if RecordingNaming.videoExtensions.contains(url.pathExtension.lowercased()) { return true }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false
    }

    /// Brings `source` into the library under a new name and returns where it went.
    static func importFile(_ source: URL, id: UUID) async throws -> Imported {
        let name = source.lastPathComponent
        guard isSupported(source) else { throw ImportError.unsupported(name) }
        let asset = AVURLAsset(url: source)
        let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        guard !tracks.isEmpty else { throw ImportError.noAudio(name) }
        let duration = ((try? await asset.load(.duration))?.seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0

        try FileManager.default.createDirectory(at: AppPaths.audioFolder, withIntermediateDirectories: true)
        let keepsOriginal = !isVideo(source) && ["m4a", "mp3", "wav", "aif", "aiff", "caf", "aac"].contains(source.pathExtension.lowercased())
        let fileName = keepsOriginal ? "\(id.uuidString).\(source.pathExtension.lowercased())" : "\(id.uuidString).m4a"
        let destination = AppPaths.audioFolder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destination)

        if keepsOriginal {
            try FileManager.default.copyItem(at: source, to: destination)
        } else {
            try await extractAudio(from: asset, to: destination, name: name)
        }
        return Imported(relativePath: "Audio/\(fileName)", duration: duration)
    }

    private static func extractAudio(from asset: AVURLAsset, to destination: URL, name: String) async throws {
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw ImportError.unreadable(name)
        }
        if #available(macOS 15, *) {
            do {
                try await export.export(to: destination, as: .m4a)
            } catch {
                throw ImportError.unreadable(name)
            }
        } else {
            export.outputURL = destination
            export.outputFileType = .m4a
            await export.export()
            guard export.status == .completed else { throw ImportError.unreadable(name) }
        }
    }
}
