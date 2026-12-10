import AVFoundation
import Observation
import UIKit

/// State and actions for the one-screen recorder.
@Observable
@MainActor
final class RecorderModel {
    enum State: Equatable {
        case idle
        case recording
        case paused
    }

    private(set) var state: State = .idle
    private(set) var elapsed: TimeInterval = 0
    /// Recent input levels (0...1), newest last, for the meter.
    private(set) var levels: [Float] = Array(repeating: 0, count: 48)
    private(set) var recordings: [LocalRecording] = []
    private(set) var destination: String?
    var showFolderPicker = false
    var errorMessage: String?

    @ObservationIgnored let library: RecordingLibrary
    @ObservationIgnored let uploader: CloudUploader
    @ObservationIgnored private let recorder: AudioRecording
    @ObservationIgnored private var currentURL: URL?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let usesAudioSession: Bool

    init(library: RecordingLibrary, uploader: CloudUploader, recorder: AudioRecording, usesAudioSession: Bool = true) {
        self.library = library
        self.uploader = uploader
        self.recorder = recorder
        self.usesAudioSession = usesAudioSession
        recordings = library.recordings
        destination = uploader.destinationDescription
        observeInterruptions()
    }

    /// The app's model, or a sandboxed one for UI tests (`-uiTesting`).
    static func makeDefault() -> RecorderModel {
        if ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("UITest-\(UUID().uuidString)", isDirectory: true)
            let defaults = UserDefaults(suiteName: "ui-tests-\(UUID().uuidString)") ?? .standard
            let uploader = CloudUploader(defaults: defaults)
            // Laid out like the real iCloud Drive folder, so the screen reads the same.
            uploader.setDirectFolder(root.appendingPathComponent("Mobile Documents/com~apple~CloudDocs/Meeting Memory", isDirectory: true))
            let library = RecordingLibrary(root: root)
            if ProcessInfo.processInfo.arguments.contains("-seedRecordings") {
                seedSampleRecordings(library: library, uploader: uploader)
            }
            return RecorderModel(library: library, uploader: uploader, recorder: SimulatedRecorder(), usesAudioSession: false)
        }
        return RecorderModel(library: RecordingLibrary(root: RecordingLibrary.defaultRoot), uploader: CloudUploader(), recorder: MicrophoneRecorder())
    }

    /// UI tests and screenshots: three earlier recordings, already sent.
    private static func seedSampleRecordings(library: RecordingLibrary, uploader: CloudUploader) {
        let now = Date()
        let samples: [(hoursAgo: Double, duration: TimeInterval)] = [(50, 723), (26, 1665), (0.75, 2472)]
        for sample in samples {
            let date = now.addingTimeInterval(-sample.hoursAgo * 3600)
            let url = library.newRecordingURL(date: date)
            guard (try? SimulatedRecorder.writeTone(to: url, seconds: 1)) != nil else { continue }
            let recording = library.add(fileURL: url, date: date, duration: sample.duration)
            if (try? uploader.upload(url)) != nil {
                library.setUpload(.uploaded, for: recording.fileName)
            }
        }
    }

    var isActive: Bool { state != .idle }

    // MARK: Recording

    func start() async {
        guard state == .idle else { return }
        if usesAudioSession {
            guard await AVAudioApplication.requestRecordPermission() else {
                errorMessage = "Meeting Memory needs the microphone. Turn it on in Settings › Privacy & Security › Microphone."
                return
            }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
            } catch {
                errorMessage = "The microphone isn't available right now."
                return
            }
        }
        let date = Date()
        let url = library.newRecordingURL(date: date)
        do {
            try recorder.start(to: url)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        currentURL = url
        startedAt = date
        elapsed = 0
        state = .recording
        UIApplication.shared.isIdleTimerDisabled = true
        startTimer()
    }

    func togglePause() {
        switch state {
        case .recording:
            recorder.pause()
            state = .paused
        case .paused:
            recorder.resume()
            state = .recording
        case .idle:
            break
        }
    }

    func stop() {
        guard state != .idle, let url = currentURL else { return }
        timer?.invalidate()
        timer = nil
        let duration = recorder.stop()
        state = .idle
        elapsed = 0
        levels = Array(repeating: 0, count: levels.count)
        UIApplication.shared.isIdleTimerDisabled = false
        if usesAudioSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        currentURL = nil
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = "The recording couldn't be saved."
            return
        }
        _ = library.add(fileURL: url, date: startedAt ?? Date(), duration: duration)
        recordings = library.recordings
        uploadPending()
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state != .idle else { return }
                self.elapsed = self.recorder.currentTime
                let level = self.state == .recording ? self.recorder.level() : 0
                self.levels.removeFirst()
                self.levels.append(level)
            }
        }
    }

    private func observeInterruptions() {
        guard usesAudioSession else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let typeValue, let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
                switch type {
                case .began:
                    // A phone call or Siri took the microphone: the recorder pauses itself.
                    if self.state == .recording {
                        self.recorder.pause()
                        self.state = .paused
                    }
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0)
                    if self.state == .paused, options.contains(.shouldResume) {
                        try? AVAudioSession.sharedInstance().setActive(true)
                        self.recorder.resume()
                        self.state = .recording
                    }
                @unknown default:
                    break
                }
            }
        })
    }

    // MARK: Uploading

    func setFolder(_ url: URL) {
        do {
            try uploader.setFolder(url)
            destination = uploader.destinationDescription
            uploadPending()
        } catch {
            errorMessage = "That folder can't be used. Choose iCloud Drive › Meeting Memory."
        }
    }

    /// Sends every recording that hasn't reached the folder yet.
    func uploadPending() {
        guard uploader.hasFolder else { return }
        for recording in library.pending {
            library.setUpload(.uploading, for: recording.fileName)
            recordings = library.recordings
            do {
                try uploader.upload(library.url(for: recording))
                library.setUpload(.uploaded, for: recording.fileName)
            } catch {
                library.setUpload(.failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription), for: recording.fileName)
            }
            recordings = library.recordings
        }
    }

    func delete(_ recording: LocalRecording) {
        library.delete(recording)
        recordings = library.recordings
    }

    func fileURL(for recording: LocalRecording) -> URL {
        library.url(for: recording)
    }
}
