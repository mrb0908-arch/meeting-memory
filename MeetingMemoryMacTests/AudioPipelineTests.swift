import AVFoundation
import XCTest
@testable import MeetingMemory

/// Recording files (alignment, pauses, mixing) and importing audio and video.
final class AudioPipelineTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AudioPipelineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private func tone(seconds: Double, frequency: Double = 440, sampleRate: Double = 48_000, channels: AVAudioChannelCount = 2) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<Int(channels) {
            let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
            for frame in 0..<Int(frames) {
                samples[frame] = Float(0.5 * sin(2 * .pi * frequency * Double(frame) / sampleRate))
            }
        }
        return buffer
    }

    /// RMS of each `window`-second slice of a mono file.
    private func loudness(of url: URL, window: Double = 0.25) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        let step = Int(window * file.processingFormat.sampleRate)
        return stride(from: 0, to: Int(buffer.frameLength) - step + 1, by: step).map { start in
            var sum: Float = 0
            for index in start..<(start + step) { sum += samples[index] * samples[index] }
            return (sum / Float(step)).squareRoot()
        }
    }

    private func writeTone(_ url: URL, seconds: Double, frequency: Double) throws {
        let buffer = try tone(seconds: seconds, frequency: frequency, channels: 1)
        let writer = try TimelineWriter(url: url, sourceFormat: buffer.format)
        try writer.write(buffer, hostSeconds: 0, timelineNow: seconds, pausedTotal: 0)
    }

    private func fixture(_ name: String) throws -> URL {
        let bundle = Bundle(for: AudioPipelineTests.self)
        let parts = name.split(separator: ".")
        return try XCTUnwrap(bundle.url(forResource: String(parts[0]), withExtension: String(parts[1])), "Missing fixture \(name)")
    }

    // MARK: TimelineWriter

    func testWriterPlacesAudioOnTheTimelineAndSkipsPausedTime() throws {
        let url = folder.appendingPathComponent("system.caf")
        let half = try tone(seconds: 0.5)
        do {
            let writer = try TimelineWriter(url: url, sourceFormat: half.format)
            // The first buffer arrives 1.5 s into the recording, so it covers 1.0–1.5 s.
            try writer.write(half, hostSeconds: 100, timelineNow: 1.5, pausedTotal: 0)
            // One second later on the clock: 2.0–2.5 s, with silence filling 1.5–2.0 s.
            try writer.write(half, hostSeconds: 101, timelineNow: 2.5, pausedTotal: 0)
            // Three seconds later, but one second of that was paused: 3.0–3.5 s.
            try writer.write(half, hostSeconds: 103, timelineNow: 3.5, pausedTotal: 1)
            XCTAssertEqual(Double(writer.framesWritten), 168_000, accuracy: 64)
        }

        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.channelCount, 1, "Each source is written as mono")
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 3.5, accuracy: 0.01)

        let levels = try loudness(of: url)
        // Quarter-second windows: 0–1 s silent, 1–1.5 s tone, 1.5–2 s silent, 2–2.5 s tone, 2.5–3 s silent, 3–3.5 s tone.
        let expectedLoud: [Bool] = [false, false, false, false, true, true, false, false, true, true, false, false, true, true]
        XCTAssertEqual(levels.count, expectedLoud.count)
        for (index, (level, loud)) in zip(levels, expectedLoud).enumerated() {
            if loud {
                XCTAssertGreaterThan(level, 0.2, "window \(index) should hold the tone")
            } else {
                XCTAssertLessThan(level, 0.01, "window \(index) should be silent")
            }
        }
    }

    func testWriterDownmixesStereoToMono() throws {
        let url = folder.appendingPathComponent("mic.caf")
        let stereo = try tone(seconds: 1, sampleRate: 44_100, channels: 2)
        do {
            let writer = try TimelineWriter(url: url, sourceFormat: stereo.format)
            let level = try writer.write(stereo, hostSeconds: 0, timelineNow: 1, pausedTotal: 0)
            XCTAssertGreaterThan(level, 0.5)
        }
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 1, accuracy: 0.01)
    }

    func testLevelOfSilenceAndLoudAudio() throws {
        let loud = try tone(seconds: 0.1, channels: 1)
        XCTAssertGreaterThan(TimelineWriter.level(of: loud), 0.7)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        silence.frameLength = 4800
        silence.floatChannelData?[0].update(repeating: 0, count: 4800)
        XCTAssertEqual(TimelineWriter.level(of: silence), 0)
    }

    // MARK: Mixing

    func testMixCombinesMicAndSystemAudioIntoOneFile() async throws {
        let mic = folder.appendingPathComponent("mic.caf")
        let system = folder.appendingPathComponent("system.caf")
        try writeTone(mic, seconds: 2, frequency: 440)
        try writeTone(system, seconds: 3, frequency: 660)
        let output = folder.appendingPathComponent("meeting.m4a")

        let duration = try await AudioCaptureSession.mix(.init(folder: folder, mic: mic, system: system), to: output)
        XCTAssertEqual(duration, 3, accuracy: 0.05)
        let asset = AVURLAsset(url: output)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1, "Both sources end up in one track")
        let seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, 3, accuracy: 0.1)
    }

    func testMixWithMicrophoneOnly() async throws {
        let mic = folder.appendingPathComponent("mic.caf")
        try writeTone(mic, seconds: 1.5, frequency: 440)
        let output = folder.appendingPathComponent("meeting.m4a")
        let duration = try await AudioCaptureSession.mix(.init(folder: folder, mic: mic, system: nil), to: output)
        XCTAssertEqual(duration, 1.5, accuracy: 0.05)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
    }

    func testMixRefusesAnEmptyRecording() async throws {
        let output = folder.appendingPathComponent("meeting.m4a")
        let missing = folder.appendingPathComponent("never-written.caf")
        do {
            _ = try await AudioCaptureSession.mix(.init(folder: folder, mic: missing, system: nil), to: output)
            XCTFail("Expected an error for a recording with no audio")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    // MARK: Import

    func testImportKeepsAudioFilesAsTheyAre() async throws {
        for name in ["tone.wav", "tone.mp3"] {
            let source = try fixture(name)
            let id = UUID()
            let imported = try await AudioImporter.importFile(source, id: id)
            XCTAssertEqual(imported.relativePath, "Audio/\(id.uuidString).\(source.pathExtension)")
            XCTAssertEqual(imported.duration, 2, accuracy: 0.1, name)
            let copy = AppPaths.audioURL(for: imported.relativePath)
            XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: source), name)
        }
    }

    func testImportPullsTheSoundtrackOutOfVideo() async throws {
        for name in ["clip.mov", "clip.mp4"] {
            let id = UUID()
            let imported = try await AudioImporter.importFile(try fixture(name), id: id)
            XCTAssertEqual(imported.relativePath, "Audio/\(id.uuidString).m4a", name)
            XCTAssertEqual(imported.duration, 2, accuracy: 0.1, name)
            let asset = AVURLAsset(url: AppPaths.audioURL(for: imported.relativePath))
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let video = try await asset.loadTracks(withMediaType: .video)
            XCTAssertEqual(audio.count, 1, name)
            XCTAssertTrue(video.isEmpty, "\(name): only the audio is kept")
        }
    }

    func testImportRejectsFilesWithoutAudio() async throws {
        do {
            _ = try await AudioImporter.importFile(try fixture("video-only.mov"), id: UUID())
            XCTFail("A silent video has nothing to transcribe")
        } catch ImportError.noAudio {
        }

        let notes = folder.appendingPathComponent("notes.txt")
        try "hello".write(to: notes, atomically: true, encoding: .utf8)
        XCTAssertFalse(AudioImporter.isSupported(notes))
        do {
            _ = try await AudioImporter.importFile(notes, id: UUID())
            XCTFail("Text files are not imported")
        } catch ImportError.unsupported {
        }
    }

    func testSupportedFileTypes() {
        for name in ["a.m4a", "a.mp3", "a.wav", "a.mp4", "a.mov", "a.MOV", "a.aiff", "a.caf"] {
            XCTAssertTrue(AudioImporter.isSupported(URL(fileURLWithPath: "/tmp/\(name)")), name)
        }
        XCTAssertTrue(AudioImporter.isVideo(URL(fileURLWithPath: "/tmp/a.mov")))
        XCTAssertTrue(AudioImporter.isVideo(URL(fileURLWithPath: "/tmp/a.mp4")))
        XCTAssertFalse(AudioImporter.isVideo(URL(fileURLWithPath: "/tmp/a.m4a")))
        XCTAssertFalse(AudioImporter.isSupported(URL(fileURLWithPath: "/tmp/a.pdf")))
    }
}
