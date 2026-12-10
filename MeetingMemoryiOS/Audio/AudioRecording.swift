import AVFoundation

/// What the recorder screen needs from a recorder. The real one uses the microphone;
/// UI tests use a simulated one so they never need microphone permission.
@MainActor
protocol AudioRecording: AnyObject {
    var currentTime: TimeInterval { get }
    func start(to url: URL) throws
    func pause()
    func resume()
    /// Stops and returns the recording's length in seconds.
    func stop() -> TimeInterval
    /// Current input level, 0...1.
    func level() -> Float
}

enum RecorderError: LocalizedError {
    case couldNotStart

    var errorDescription: String? {
        "The recording couldn't start. Close other apps using the microphone and try again."
    }
}

/// AAC, mono, 44.1 kHz — small files that transcribe well.
@MainActor
final class MicrophoneRecorder: AudioRecording {
    private var recorder: AVAudioRecorder?

    var currentTime: TimeInterval { recorder?.currentTime ?? 0 }

    func start(to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord(), recorder.record() else { throw RecorderError.couldNotStart }
        self.recorder = recorder
    }

    func pause() { recorder?.pause() }

    func resume() { recorder?.record() }

    func stop() -> TimeInterval {
        let duration = recorder?.currentTime ?? 0
        recorder?.stop()
        recorder = nil
        return duration
    }

    func level() -> Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        return Self.normalized(decibels: recorder.averagePower(forChannel: 0))
    }

    /// Maps -50…0 dBFS to 0…1.
    nonisolated static func normalized(decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        return max(0, min(1, (decibels + 50) / 50))
    }
}

/// Writes a short tone file instead of using the microphone (UI tests only).
@MainActor
final class SimulatedRecorder: AudioRecording {
    private var url: URL?
    private var startedAt: Date?
    private var pausedAt: Date?
    private var pausedTotal: TimeInterval = 0

    var currentTime: TimeInterval {
        guard let startedAt else { return 0 }
        let end = pausedAt ?? Date()
        return max(0, end.timeIntervalSince(startedAt) - pausedTotal)
    }

    func start(to url: URL) throws {
        self.url = url
        startedAt = Date()
        pausedAt = nil
        pausedTotal = 0
    }

    func pause() { if pausedAt == nil { pausedAt = Date() } }

    func resume() {
        if let pausedAt { pausedTotal += Date().timeIntervalSince(pausedAt) }
        pausedAt = nil
    }

    func stop() -> TimeInterval {
        let duration = max(1, currentTime)
        if let url { try? Self.writeTone(to: url, seconds: duration) }
        startedAt = nil
        return duration
    }

    func level() -> Float {
        pausedAt == nil && startedAt != nil ? Float.random(in: 0.25...0.8) : 0
    }

    static func writeTone(to url: URL, seconds: TimeInterval) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(44_100 * seconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            samples[index] = 0.2 * sin(2 * .pi * 440 * Float(index) / 44_100)
        }
        try file.write(from: buffer)
    }
}
