import AVFoundation
import CoreMedia
import QuartzCore
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noMicrophone
    case microphoneDenied
    case nothingRecorded
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "No microphone is available."
        case .microphoneDenied: return "Meeting Memory isn't allowed to use the microphone. Turn it on in System Settings › Privacy & Security › Microphone."
        case .nothingRecorded: return "Nothing was recorded."
        case .exportFailed(let reason): return "The recording couldn't be saved: \(reason)"
        }
    }
}

/// Captures the microphone (AVAudioEngine) and, when allowed, the audio the Mac plays
/// (ScreenCaptureKit) into two time-aligned mono files. Paused time is left out of both.
/// Files are 16-bit PCM CAF so a recording survives a crash; `mix` turns them into one .m4a.
final class AudioCaptureSession: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Files {
        var folder: URL
        var mic: URL
        var system: URL?
    }

    let folder: URL
    private let engine = AVAudioEngine()
    private var stream: SCStream?
    private let systemQueue = DispatchQueue(label: "com.brownsunited.meetingmemory.system-audio", qos: .userInitiated)
    private let screenQueue = DispatchQueue(label: "com.brownsunited.meetingmemory.screen-frames", qos: .background)
    private let lock = NSLock()

    private var micWriter: TimelineWriter?
    private var systemWriter: TimelineWriter?
    private var startedAt: CFTimeInterval = 0
    private var pausedTotal: CFTimeInterval = 0
    private var pauseStartedAt: CFTimeInterval?

    /// Called on a background thread with mic and system levels (0...1).
    var onLevels: (@Sendable (Float, Float) -> Void)?
    /// Called if system-audio capture stops on its own (for example, permission revoked).
    var onSystemAudioStopped: (@Sendable (Error) -> Void)?

    private(set) var isCapturingSystemAudio = false

    init(folder: URL) {
        self.folder = folder
        super.init()
    }

    // MARK: Start / pause / stop

    func start(includeSystemAudio: Bool) async throws -> Error? {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw CaptureError.noMicrophone }

        let micWriter = try TimelineWriter(url: folder.appendingPathComponent("microphone.caf"), sourceFormat: inputFormat)
        lock.withLock {
            self.micWriter = micWriter
            startedAt = CACurrentMediaTime()
            pausedTotal = 0
            pauseStartedAt = nil
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, time in
            let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : CACurrentMediaTime()
            self?.receive(buffer, hostSeconds: host, isSystem: false)
        }
        engine.prepare()
        try engine.start()

        var systemError: Error?
        if includeSystemAudio {
            do {
                try await startSystemAudio()
            } catch {
                systemError = error
            }
        }
        return systemError
    }

    private func startSystemAudio() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { return }
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownProcess }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        // Video is required by ScreenCaptureKit but unused: keep it tiny and slow.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.showsCursor = false
        configuration.queueDepth = 3

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: systemQueue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: screenQueue)
        try await stream.startCapture()
        lock.withLock {
            self.stream = stream
            isCapturingSystemAudio = true
        }
    }

    func pause() {
        lock.lock()
        if pauseStartedAt == nil { pauseStartedAt = CACurrentMediaTime() }
        lock.unlock()
    }

    func resume() {
        lock.lock()
        if let pauseStartedAt {
            pausedTotal += CACurrentMediaTime() - pauseStartedAt
            self.pauseStartedAt = nil
        }
        lock.unlock()
    }

    /// Seconds recorded so far, not counting pauses.
    var elapsed: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        guard startedAt > 0 else { return 0 }
        let now = pauseStartedAt ?? CACurrentMediaTime()
        return max(0, now - startedAt - pausedTotal)
    }

    func stop() async -> Files {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let stream = lock.withLock { () -> SCStream? in
            let stream = self.stream
            self.stream = nil
            return stream
        }
        if let stream {
            try? await stream.stopCapture()
        }
        systemQueue.sync {}

        let (micURL, systemURL) = lock.withLock { () -> (URL, URL?) in
            let micURL = micWriter?.url ?? folder.appendingPathComponent("microphone.caf")
            let systemURL = (systemWriter?.framesWritten ?? 0) > 0 ? systemWriter?.url : nil
            micWriter?.finish()
            systemWriter?.finish()
            micWriter = nil
            systemWriter = nil
            isCapturingSystemAudio = false
            return (micURL, systemURL)
        }
        return Files(folder: folder, mic: micURL, system: systemURL)
    }

    // MARK: Buffers

    private func receive(_ buffer: AVAudioPCMBuffer, hostSeconds: Double, isSystem: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard pauseStartedAt == nil else { return }
        let timelineNow = CACurrentMediaTime() - startedAt - pausedTotal
        do {
            if isSystem {
                if systemWriter == nil {
                    systemWriter = try TimelineWriter(url: folder.appendingPathComponent("system.caf"), sourceFormat: buffer.format)
                }
                let level = try systemWriter?.write(buffer, hostSeconds: hostSeconds, timelineNow: timelineNow, pausedTotal: pausedTotal) ?? 0
                lastSystemLevel = level
            } else {
                let level = try micWriter?.write(buffer, hostSeconds: hostSeconds, timelineNow: timelineNow, pausedTotal: pausedTotal) ?? 0
                onLevels?(level, isCapturingSystemAudio ? lastSystemLevel : 0)
            }
        } catch {
            // A dropped buffer is better than a stopped recording.
        }
    }

    private var lastSystemLevel: Float = 0

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let buffer = Self.pcmBuffer(from: sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let host = pts.isValid ? pts.seconds : CACurrentMediaTime()
        receive(buffer, hostSeconds: host, isSystem: true)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        isCapturingSystemAudio = false
        self.stream = nil
        lock.unlock()
        onSystemAudioStopped?(error)
    }

    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description)
        else { return nil }
        var asbd = streamDescription.pointee
        guard let format = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }

    // MARK: Mixing

    /// Mixes the captured files into one AAC .m4a and returns its duration in seconds.
    static func mix(_ files: Files, to output: URL) async throws -> TimeInterval {
        let composition = AVMutableComposition()
        var longest = CMTime.zero
        for url in [files.mic, files.system].compactMap({ $0 }) where FileManager.default.fileExists(atPath: url.path) {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { continue }
            let duration = (try? await asset.load(.duration)) ?? .zero
            guard duration.seconds > 0.05,
                  let compositionTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            try compositionTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
            longest = CMTimeMaximum(longest, duration)
        }
        guard !composition.tracks.isEmpty, longest.seconds > 0.2 else { throw CaptureError.nothingRecorded }
        try? FileManager.default.removeItem(at: output)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw CaptureError.exportFailed("no exporter")
        }
        if #available(macOS 15, *) {
            try await export.export(to: output, as: .m4a)
        } else {
            export.outputURL = output
            export.outputFileType = .m4a
            await export.export()
            if export.status != .completed {
                throw CaptureError.exportFailed(export.error?.localizedDescription ?? "unknown error")
            }
        }
        return longest.seconds
    }
}

/// Writes one source as mono 16-bit PCM, placing each buffer at its spot on the recording
/// timeline (silence fills any gap), so the microphone and system files stay aligned.
final class TimelineWriter {
    let url: URL
    private let file: AVAudioFile
    private let converter: AVAudioConverter?
    private let monoFormat: AVAudioFormat
    private let sampleRate: Double
    private(set) var framesWritten: AVAudioFramePosition = 0
    private var anchorPosition: Double?
    private var anchorHost: Double = 0
    private var anchorPaused: Double = 0

    init(url: URL, sourceFormat: AVAudioFormat) throws {
        self.url = url
        sampleRate = sourceFormat.sampleRate
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sourceFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        monoFormat = file.processingFormat
        if sourceFormat == monoFormat {
            converter = nil
        } else {
            converter = AVAudioConverter(from: sourceFormat, to: monoFormat)
            converter?.downmix = true
        }
    }

    /// Writes `buffer` (captured at `hostSeconds`) and returns its level (0...1).
    @discardableResult
    func write(_ buffer: AVAudioPCMBuffer, hostSeconds: Double, timelineNow: Double, pausedTotal: Double) throws -> Float {
        let mono = try monoBuffer(from: buffer)
        let duration = Double(mono.frameLength) / sampleRate
        if anchorPosition == nil {
            anchorPosition = max(0, timelineNow - duration)
            anchorHost = hostSeconds
            anchorPaused = pausedTotal
        }
        let position = (anchorPosition ?? 0) + (hostSeconds - anchorHost) - (pausedTotal - anchorPaused)
        let target = AVAudioFramePosition(max(0, position) * sampleRate)
        let gap = target - framesWritten
        if gap > AVAudioFramePosition(sampleRate * 0.08) {
            try writeSilence(frames: min(gap, AVAudioFramePosition(sampleRate * 600)))
        }
        try file.write(from: mono)
        framesWritten += AVAudioFramePosition(mono.frameLength)
        return Self.level(of: mono)
    }

    func finish() {
        // AVAudioFile finalizes its header when released.
    }

    private func monoBuffer(from buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard let converter else { return buffer }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * monoFormat.sampleRate / buffer.format.sampleRate) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: capacity) else { return buffer }
        var consumed = false
        var conversionError: NSError?
        converter.convert(to: output, error: &conversionError) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if let conversionError { throw conversionError }
        return output
    }

    private func writeSilence(frames: AVAudioFramePosition) throws {
        var remaining = frames
        while remaining > 0 {
            let chunk = AVAudioFrameCount(min(remaining, 48_000))
            guard let silence = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: chunk) else { return }
            silence.frameLength = chunk
            if let channel = silence.floatChannelData?[0] {
                channel.update(repeating: 0, count: Int(chunk))
            }
            try file.write(from: silence)
            framesWritten += AVAudioFramePosition(chunk)
            remaining -= AVAudioFramePosition(chunk)
        }
    }

    static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        let count = Int(buffer.frameLength)
        for index in 0..<count { sum += samples[index] * samples[index] }
        let rms = (sum / Float(count)).squareRoot()
        let decibels = 20 * log10(max(rms, 0.000_01))
        return max(0, min(1, (decibels + 50) / 50))
    }
}
