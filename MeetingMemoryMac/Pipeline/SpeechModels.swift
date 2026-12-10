import Foundation
import Observation

/// Observable state of the on-device speech models, for the welcome screen, sidebar and Settings.
@Observable
@MainActor
final class SpeechModels {
    enum State: Equatable {
        case notDownloaded
        case working(progress: Double, label: String)
        case ready
        case failed(String)
    }

    private(set) var state: State = .notDownloaded
    let engine = SpeechEngine()
    private let settings: AppSettings
    private var preparing: Task<Void, Error>?

    init(settings: AppSettings) {
        self.settings = settings
        if localModelFolder(for: settings.speechModel.variant) != nil {
            state = .working(progress: 0.92, label: "Loading speech models")
        }
    }

    var isReady: Bool { state == .ready }

    var isDownloaded: Bool {
        localModelFolder(for: settings.speechModel.variant) != nil
    }

    /// The speech model already on this Mac, if any: the remembered folder, or a complete earlier download.
    private func localModelFolder(for variant: String) -> String? {
        if let remembered = settings.modelFolder(for: variant), SpeechEngine.isCompleteModel(at: remembered) {
            return remembered
        }
        return SpeechEngine.cachedModelFolder(variant: variant, modelsFolder: AppPaths.modelsFolder)
    }

    /// Downloads and loads the models once; concurrent callers share the same work.
    func ensureReady() async throws {
        if state == .ready { return }
        if let preparing {
            try await preparing.value
            return
        }
        let variant = settings.speechModel.variant
        let known = localModelFolder(for: variant)
        let engine = engine
        state = .working(progress: 0, label: known == nil ? "Downloading speech model" : "Loading speech models")
        let task = Task { @MainActor [weak self] in
            do {
                let folder = try await engine.prepare(
                    variant: variant,
                    knownModelFolder: known,
                    modelsFolder: AppPaths.modelsFolder,
                    progress: { [weak self] value, label in
                        Task { @MainActor [weak self] in
                            guard let self, case .working = self.state else { return }
                            self.state = .working(progress: value, label: label)
                        }
                    }
                )
                self?.settings.setModelFolder(folder, for: variant)
                self?.state = .ready
            } catch {
                self?.state = .failed(Self.describe(error))
                throw error
            }
        }
        preparing = task
        defer { preparing = nil }
        try await task.value
    }

    /// Starts preparing in the background (first launch).
    func warmUp() {
        guard state != .ready, preparing == nil else { return }
        Task { try? await ensureReady() }
    }

    /// Switches to another model; the next transcription downloads it if needed.
    func switchModel(to choice: SpeechModelChoice) {
        guard choice != settings.speechModel else { return }
        settings.speechModel = choice
        state = .notDownloaded
        Task {
            await engine.unload()
            try? await ensureReady()
        }
    }

    /// Removes downloaded models from disk.
    func deleteDownloadedModels() async {
        await engine.unload()
        for choice in SpeechModelChoice.allCases {
            settings.setModelFolder(nil, for: choice.variant)
        }
        try? FileManager.default.removeItem(at: AppPaths.modelsFolder)
        try? FileManager.default.createDirectory(at: AppPaths.modelsFolder, withIntermediateDirectories: true)
        state = .notDownloaded
    }

    static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return "Couldn't download the speech model. Check your internet connection and try again."
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
