import Foundation
import MeetingMemoryKit
import SpeakerKit
import WhisperKit

enum SpeechEngineError: LocalizedError {
    case notPrepared
    case emptyAudio
    case noResult

    var errorDescription: String? {
        switch self {
        case .notPrepared: return "The speech models are not ready yet."
        case .emptyAudio: return "This recording has no audio."
        case .noResult: return "The speech model returned no transcript."
        }
    }
}

/// Owns the on-device speech models (WhisperKit for words, SpeakerKit for who spoke when).
/// Everything here runs locally; audio never leaves the Mac.
actor SpeechEngine {
    struct Transcription: Sendable {
        var segments: [RawSegment]
        var language: String?
    }

    struct Diarization: Sendable {
        var turns: [SpeakerTurn]
        /// Voice fingerprint (centroid embedding) per diarization speaker id.
        var voices: [Int: [Float]]
    }

    private var whisper: WhisperKit?
    private var whisperVariant: String?
    private var speakerKit: SpeakerKit?

    var isPrepared: Bool { whisper != nil && speakerKit != nil }

    /// Downloads (first run only) and loads both models. `progress` gets 0...1 and a short label.
    /// Returns the folder the speech model was stored in.
    @discardableResult
    func prepare(
        variant: String,
        knownModelFolder: String?,
        modelsFolder: URL,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> String {
        if let whisper, whisperVariant == variant, speakerKit != nil, let folder = whisper.modelFolder {
            return folder.path
        }

        // 1. Speech-to-text model (≈ 90% of the download). Skipped when it is already on this Mac.
        var folder = knownModelFolder.flatMap { Self.isCompleteModel(at: $0) ? $0 : nil }
        if folder == nil {
            progress(0, "Downloading speech model")
            let url = try await WhisperKit.download(
                variant: variant,
                downloadBase: modelsFolder,
                progressCallback: { value in
                    progress(value.fractionCompleted * 0.88, "Downloading speech model")
                }
            )
            folder = url.path
        }

        // 2. Speaker model (small).
        progress(0.88, "Downloading speaker model")
        // Uses the copy on disk when it validates offline; downloads only what is missing.
        let speakerConfig = PyannoteConfig(
            downloadBase: modelsFolder.path,
            download: true,
            load: false,
            verbose: false
        )
        let diarizer = SpeakerKitDiarizer.pyannote(config: speakerConfig)
        // ModelManager's overload (SpeakerKitDiarizer's own forwards to it); named to avoid ambiguity.
        let manager: ModelManager = diarizer
        try await manager.downloadModels(progressCallback: { value in
            progress(0.88 + value.fractionCompleted * 0.04, "Downloading speaker model")
        })

        // 3. Load into memory (the first load compiles the models for this Mac and can take a minute).
        progress(0.92, "Preparing models for this Mac")
        let config = WhisperKitConfig(
            model: variant,
            downloadBase: modelsFolder,
            modelFolder: folder,
            verbose: false,
            logLevel: .none,
            prewarm: false,
            load: true,
            download: false
        )
        let whisper: WhisperKit
        do {
            whisper = try await WhisperKit(config)
        } catch where knownModelFolder != nil {
            // The copy on disk is damaged: download it again (only missing or changed files) and retry once.
            progress(0, "Downloading speech model")
            let url = try await WhisperKit.download(
                variant: variant,
                downloadBase: modelsFolder,
                progressCallback: { value in
                    progress(value.fractionCompleted * 0.88, "Downloading speech model")
                }
            )
            folder = url.path
            config.modelFolder = url.path
            progress(0.92, "Preparing models for this Mac")
            whisper = try await WhisperKit(config)
        }
        progress(0.97, "Preparing models for this Mac")
        let kit = try await SpeakerKit(PyannoteConfig(
            downloadBase: modelsFolder.path,
            download: false,
            load: false,
            verbose: false,
            diarizer: diarizer
        ))
        try await kit.ensureModelsLoaded()

        self.whisper = whisper
        self.whisperVariant = variant
        self.speakerKit = kit
        progress(1, "Ready")
        return folder ?? ""
    }

    /// Where WhisperKit keeps `variant` under `modelsFolder`, if a complete copy is there.
    static func cachedModelFolder(variant: String, modelsFolder: URL) -> String? {
        let folder = modelsFolder.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(variant)", isDirectory: true)
        return isCompleteModel(at: folder.path) ? folder.path : nil
    }

    /// True when the folder holds the three compiled models WhisperKit loads.
    static func isCompleteModel(at path: String) -> Bool {
        let fileManager = FileManager.default
        let required = ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]
        return required.allSatisfy { name in
            let model = URL(fileURLWithPath: path).appendingPathComponent(name)
            return fileManager.fileExists(atPath: model.appendingPathComponent("coremldata.bin").path)
        }
    }

    func unload() async {
        await whisper?.unloadModels()
        await speakerKit?.unloadModels()
        whisper = nil
        whisperVariant = nil
        speakerKit = nil
    }

    /// 16 kHz mono samples, as both models expect.
    nonisolated static func loadSamples(from url: URL) throws -> [Float] {
        try AudioProcessor.loadAudioAsFloatArray(fromPath: url.path)
    }

    func transcribe(samples: [Float], progress: @escaping @Sendable (Double) -> Void) async throws -> Transcription {
        guard let whisper else { throw SpeechEngineError.notPrepared }
        guard !samples.isEmpty else { throw SpeechEngineError.emptyAudio }
        let duration = Double(samples.count) / Double(WhisperKit.sampleRate)
        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: nil,
            temperatureFallbackCount: 3,
            usePrefillPrompt: true,
            detectLanguage: true,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: true,
            chunkingStrategy: .vad
        )
        let tracker = ProgressTracker()
        let results = try await whisper.transcribe(
            audioArray: samples,
            decodeOptions: options,
            callback: nil,
            segmentCallback: { segments in
                guard let end = segments.map(\.end).max(), duration > 0 else { return }
                progress(min(0.99, tracker.advance(to: Double(end) / duration)))
            }
        )
        guard !results.isEmpty else { throw SpeechEngineError.noResult }

        var raw: [RawSegment] = []
        for result in results {
            for segment in result.segments {
                let words = (segment.words ?? []).map {
                    RawWord(text: $0.word, start: TimeInterval($0.start), end: TimeInterval($0.end), probability: $0.probability)
                }
                raw.append(RawSegment(text: segment.text, start: TimeInterval(segment.start), end: TimeInterval(segment.end), words: words))
            }
        }
        raw.sort { $0.start < $1.start }
        progress(1)
        return Transcription(segments: raw, language: results.first?.language)
    }

    func diarize(samples: [Float], progress: @escaping @Sendable (Double) -> Void) async throws -> Diarization {
        guard let speakerKit else { throw SpeechEngineError.notPrepared }
        let result = try await speakerKit.diarize(
            audioArray: samples,
            options: PyannoteDiarizationOptions(),
            progressCallback: { value in progress(value.fractionCompleted) }
        )
        var turns: [SpeakerTurn] = []
        for segment in result.segments {
            guard let id = segment.speaker.speakerId ?? segment.speaker.speakerIds.first else { continue }
            turns.append(SpeakerTurn(speaker: id, start: TimeInterval(segment.startTime), end: TimeInterval(segment.endTime)))
        }
        turns.sort { $0.start < $1.start }
        return Diarization(turns: turns, voices: result.speakerCentroidEmbeddings)
    }
}

/// Keeps reported progress moving forward only (segments arrive out of order with VAD chunking).
final class ProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0

    func advance(to candidate: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        value = max(value, candidate)
        return value
    }
}
