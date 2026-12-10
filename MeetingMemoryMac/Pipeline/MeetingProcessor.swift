import Foundation
import MeetingMemoryKit

/// Turns an audio file into a searchable meeting: transcribe → identify speakers → recognize
/// remembered voices → index for search → summary, decisions and action items.
/// Meetings are processed one at a time, in the order they arrive.
@MainActor
final class MeetingProcessor {
    private let store: MeetingStore
    private let search: SearchEngine
    private let speech: SpeechModels
    private let insightsProvider: () -> InsightsService
    private var queue: [UUID] = []
    private var current: Task<Void, Never>?
    private(set) var activeMeetingID: UUID?

    init(store: MeetingStore, search: SearchEngine, speech: SpeechModels, insights: @escaping () -> InsightsService) {
        self.store = store
        self.search = search
        self.speech = speech
        self.insightsProvider = insights
    }

    var isBusy: Bool { current != nil }

    func enqueue(_ id: UUID) {
        guard !queue.contains(id), activeMeetingID != id else { return }
        queue.append(id)
        try? store.updateStatus(id, status: .queued)
        runNext()
    }

    /// Re-runs only the summary step (for example after adding a Claude key).
    func regenerateInsights(for id: UUID) async {
        guard let meeting = try? store.meeting(id), meeting.status == .ready else { return }
        try? store.updateStatus(id, status: .summarizing, progress: 0)
        await writeInsights(for: id)
        try? store.updateStatus(id, status: .ready, progress: 1)
    }

    private func runNext() {
        guard current == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        activeMeetingID = id
        current = Task { [weak self] in
            await self?.process(id)
            guard let self else { return }
            self.activeMeetingID = nil
            self.current = nil
            self.runNext()
        }
    }

    private func setStatus(_ id: UUID, _ status: ProcessingStatus, _ progress: Double = 0) {
        try? store.updateStatus(id, status: status, progress: progress)
    }

    private func process(_ id: UUID) async {
        guard let meeting = try? store.meeting(id) else { return }
        let audioURL = AppPaths.audioURL(for: meeting.audioFile)
        do {
            guard FileManager.default.fileExists(atPath: audioURL.path) else {
                throw ProcessingError.missingAudio
            }

            if !speech.isReady {
                setStatus(id, .waitingForModels)
                try await speech.ensureReady()
            }

            setStatus(id, .transcribing, 0)
            let samples = try await Task.detached(priority: .userInitiated) {
                try SpeechEngine.loadSamples(from: audioURL)
            }.value
            let duration = Double(samples.count) / 16_000
            guard duration >= 0.5 else { throw ProcessingError.tooShort }

            let progressReporter = ThrottledProgress { [weak self] value in
                self?.setStatus(id, .transcribing, value)
            }
            let transcription = try await speech.engine.transcribe(samples: samples) { value in
                progressReporter.report(value)
            }

            setStatus(id, .identifyingSpeakers, 0)
            let diarization: SpeechEngine.Diarization
            do {
                let speakerProgress = ThrottledProgress { [weak self] value in
                    self?.setStatus(id, .identifyingSpeakers, value)
                }
                diarization = try await speech.engine.diarize(samples: samples) { value in
                    speakerProgress.report(value)
                }
            } catch {
                // Speaker separation is a bonus: keep the transcript with a single speaker.
                diarization = SpeechEngine.Diarization(turns: [], voices: [:])
            }

            let built = TranscriptParser.build(segments: transcription.segments, turns: diarization.turns)
            let speakers = try makeSpeakers(meetingID: id, keys: built.lines.map(\.speakerKey), speakerIDs: built.speakerIDs, voices: diarization.voices)
            try store.replaceTranscript(meetingID: id, segments: built.lines, speakers: speakers)
            try store.updateDuration(id, duration: max(meeting.duration, duration), language: transcription.language)

            setStatus(id, .indexing, 0)
            let search = search
            try await Task.detached(priority: .utility) {
                try search.index(meetingID: id)
            }.value

            setStatus(id, .summarizing, 0)
            await writeInsights(for: id)
            setStatus(id, .ready, 1)
        } catch is CancellationError {
            setStatus(id, .queued)
        } catch {
            try? store.updateStatus(id, status: .failed, progress: 0, error: Self.describe(error))
        }
    }

    /// Speaker rows for a new transcript, named from voice memory when a voice is known.
    private func makeSpeakers(meetingID: UUID, keys: [String], speakerIDs: [String: Int], voices: [Int: [Float]]) throws -> [Speaker] {
        var orderedKeys: [String] = []
        for key in keys where !orderedKeys.contains(key) { orderedKeys.append(key) }
        let embeddings: [(key: String, embedding: [Float])] = orderedKeys.compactMap { key in
            guard let id = speakerIDs[key], let voice = voices[id] else { return nil }
            return (key, voice)
        }
        let profiles = VoiceMemory.profiles(from: try store.namedVoiceSamples())
        let recognized = VoiceMemory.recognize(speakers: embeddings, profiles: profiles)
        return orderedKeys.enumerated().map { index, key in
            let embedding = speakerIDs[key].flatMap { voices[$0] }
            if let name = recognized[key] {
                return Speaker(meetingID: meetingID, key: key, name: name, isRecognized: true, colorIndex: index, embedding: embedding)
            }
            return Speaker(meetingID: meetingID, key: key, name: Speaker.defaultName(for: key), colorIndex: index, embedding: embedding)
        }
    }

    private func writeInsights(for id: UUID) async {
        guard let meeting = try? store.meeting(id), let transcript = try? store.transcript(for: meeting) else { return }
        let service = insightsProvider()
        let result = await service.generate(for: transcript)
        try? store.saveInsights(meetingID: id, insights: result.insights, note: result.note)
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        return error.localizedDescription
    }
}

enum ProcessingError: LocalizedError {
    case missingAudio
    case tooShort

    var errorDescription: String? {
        switch self {
        case .missingAudio: return "The audio file for this meeting is missing."
        case .tooShort: return "This recording is too short to transcribe."
        }
    }
}

/// Forwards progress to the main actor at most a few times per second.
final class ThrottledProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var lastSent = Date.distantPast
    private var lastValue = -1.0
    private let handler: @MainActor (Double) -> Void

    init(_ handler: @escaping @MainActor (Double) -> Void) {
        self.handler = handler
    }

    func report(_ value: Double) {
        lock.lock()
        let now = Date()
        let shouldSend = value >= 1 || (now.timeIntervalSince(lastSent) > 0.25 && abs(value - lastValue) > 0.004)
        if shouldSend {
            lastSent = now
            lastValue = value
        }
        lock.unlock()
        guard shouldSend else { return }
        Task { @MainActor in handler(value) }
    }
}
