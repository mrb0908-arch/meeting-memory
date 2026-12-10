import AVFoundation
import Observation

/// Plays a meeting's audio and publishes the current time so the transcript can follow along.
@Observable
@MainActor
final class PlaybackController {
    private(set) var meetingID: UUID?
    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    var rate: Float = 1 {
        didSet { if isPlaying { player?.rate = rate } }
    }

    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    /// Loads a meeting's audio (no-op if it's already loaded).
    func load(meetingID: UUID, url: URL, knownDuration: TimeInterval) {
        guard self.meetingID != meetingID else { return }
        unload()
        self.meetingID = meetingID
        duration = knownDuration
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        self.player = player
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let itemDuration = self.player?.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isPlaying = false
            }
        }
    }

    func unload() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player?.pause()
        player = nil
        meetingID = nil
        isPlaying = false
        currentTime = 0
        duration = 0
    }

    func play() {
        guard let player else { return }
        if duration > 0, currentTime >= duration - 0.25 { seek(to: 0) }
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func seek(to seconds: TimeInterval, play shouldPlay: Bool = false) {
        guard let player else { return }
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if shouldPlay { play() }
    }

    func skip(by seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }
}
