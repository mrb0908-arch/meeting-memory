import AVFoundation
import AppKit
import CoreGraphics
import Observation

/// Drives a recording from the UI: permissions, start, pause/resume, stop and save.
@Observable
@MainActor
final class RecordingController {
    enum State: Equatable {
        case idle
        case starting
        case recording
        case paused
        case saving
    }

    private(set) var state: State = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var micLevel: Float = 0
    private(set) var systemLevel: Float = 0
    private(set) var capturesSystemAudio = false
    private(set) var startedAt: Date?
    /// Shown under the recording controls (for example when system audio isn't allowed).
    var notice: String?
    /// Keeps the menu-bar recording indicator visible while a recording is active.
    var showsMenuBarItem = false

    private var session: AudioCaptureSession?
    private var timer: Timer?

    /// Called with the finished audio file, its duration and when recording began.
    var onFinished: ((URL, TimeInterval, Date) async -> Void)?
    var onError: ((String) -> Void)?

    var isActive: Bool { state != .idle }
    var isRecording: Bool { state == .recording || state == .paused }

    func toggle(includeSystemAudio: Bool) async {
        if isRecording {
            await stop()
        } else if state == .idle {
            await start(includeSystemAudio: includeSystemAudio)
        }
    }

    func start(includeSystemAudio: Bool) async {
        guard state == .idle else { return }
        state = .starting
        notice = nil
        guard await Self.requestMicrophoneAccess() else {
            state = .idle
            onError?(CaptureError.microphoneDenied.localizedDescription)
            return
        }

        let folder = AppPaths.inProgressFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let session = AudioCaptureSession(folder: folder)
        session.onLevels = { [weak self] mic, system in
            Task { @MainActor [weak self] in
                self?.micLevel = mic
                self?.systemLevel = system
            }
        }
        session.onSystemAudioStopped = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.capturesSystemAudio = false
                self?.notice = "System audio stopped. Your microphone is still recording."
            }
        }

        var wantsSystemAudio = includeSystemAudio
        if wantsSystemAudio && !CGPreflightScreenCaptureAccess() {
            // Asks once; macOS remembers the answer.
            wantsSystemAudio = CGRequestScreenCaptureAccess()
            if !wantsSystemAudio {
                notice = "Recording your microphone only. To include other people on calls, allow Meeting Memory under System Settings › Privacy & Security › Screen & System Audio Recording."
            }
        }

        do {
            let systemError = try await session.start(includeSystemAudio: wantsSystemAudio)
            if wantsSystemAudio, systemError != nil {
                notice = "Recording your microphone only. System audio needs permission under System Settings › Privacy & Security › Screen & System Audio Recording."
            }
            self.session = session
            capturesSystemAudio = session.isCapturingSystemAudio
            startedAt = Date()
            elapsed = 0
            state = .recording
            showsMenuBarItem = true
            startTimer()
        } catch {
            _ = await session.stop()
            try? FileManager.default.removeItem(at: folder)
            state = .idle
            onError?("Couldn't start recording: \(error.localizedDescription)")
        }
    }

    func pause() {
        guard state == .recording, let session else { return }
        session.pause()
        state = .paused
        micLevel = 0
        systemLevel = 0
    }

    func resume() {
        guard state == .paused, let session else { return }
        session.resume()
        state = .recording
    }

    func togglePause() {
        if state == .paused { resume() } else { pause() }
    }

    func stop() async {
        guard isRecording, let session else { return }
        state = .saving
        timer?.invalidate()
        timer = nil
        let files = await session.stop()
        self.session = nil
        let started = startedAt ?? Date()
        let output = AppPaths.audioFolder.appendingPathComponent("\(UUID().uuidString).m4a")
        do {
            let duration = try await AudioCaptureSession.mix(files, to: output)
            try? FileManager.default.removeItem(at: files.folder)
            await onFinished?(output, duration, started)
        } catch {
            onError?((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        micLevel = 0
        systemLevel = 0
        elapsed = 0
        startedAt = nil
        capturesSystemAudio = false
        showsMenuBarItem = false
        state = .idle
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let session = self.session else { return }
                self.elapsed = session.elapsed
            }
        }
    }

    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// Recordings interrupted by a crash or power loss, ready to be saved.
    static func leftoverRecordings() -> [AudioCaptureSession.Files] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: AppPaths.inProgressFolder, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            let mic = folder.appendingPathComponent("microphone.caf")
            guard FileManager.default.fileExists(atPath: mic.path) else {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
            let system = folder.appendingPathComponent("system.caf")
            return AudioCaptureSession.Files(folder: folder, mic: mic, system: FileManager.default.fileExists(atPath: system.path) ? system : nil)
        }
    }

    static func openPrivacySettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
