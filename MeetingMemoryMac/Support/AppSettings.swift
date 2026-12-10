import Foundation
import Observation

/// The speech-to-text model the user picked.
enum SpeechModelChoice: String, CaseIterable, Identifiable {
    case accurate
    case compact

    var id: String { rawValue }

    /// WhisperKit variant name in argmaxinc/whisperkit-coreml.
    var variant: String {
        switch self {
        case .accurate: return "openai_whisper-large-v3-v20240930_626MB"
        case .compact: return "openai_whisper-base"
        }
    }

    var title: String {
        switch self {
        case .accurate: return "Accurate"
        case .compact: return "Compact"
        }
    }

    var detail: String {
        switch self {
        case .accurate: return "Whisper Large v3 Turbo · about 630 MB download · best accuracy"
        case .compact: return "Whisper Base · about 150 MB download · faster, less accurate"
        }
    }
}

/// User preferences, stored in UserDefaults. (The Claude API key lives in the Keychain.)
@Observable
@MainActor
final class AppSettings {
    private let defaults: UserDefaults

    var speechModel: SpeechModelChoice {
        didSet { defaults.set(speechModel.rawValue, forKey: Keys.speechModel) }
    }

    var recordSystemAudio: Bool {
        didSet { defaults.set(recordSystemAudio, forKey: Keys.recordSystemAudio) }
    }

    var importFromICloud: Bool {
        didSet { defaults.set(importFromICloud, forKey: Keys.importFromICloud) }
    }

    var hasSeenWelcome: Bool {
        didSet { defaults.set(hasSeenWelcome, forKey: Keys.hasSeenWelcome) }
    }

    var useClaudeForAsk: Bool {
        didSet { defaults.set(useClaudeForAsk, forKey: Keys.useClaudeForAsk) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        speechModel = SpeechModelChoice(rawValue: defaults.string(forKey: Keys.speechModel) ?? "") ?? .accurate
        recordSystemAudio = defaults.object(forKey: Keys.recordSystemAudio) as? Bool ?? true
        importFromICloud = defaults.object(forKey: Keys.importFromICloud) as? Bool ?? true
        hasSeenWelcome = defaults.bool(forKey: Keys.hasSeenWelcome)
        useClaudeForAsk = defaults.object(forKey: Keys.useClaudeForAsk) as? Bool ?? true
    }

    /// Where a downloaded model lives, so later launches can load it without the network.
    func modelFolder(for variant: String) -> String? {
        defaults.string(forKey: Keys.modelFolderPrefix + variant)
    }

    func setModelFolder(_ path: String?, for variant: String) {
        defaults.set(path, forKey: Keys.modelFolderPrefix + variant)
    }

    private enum Keys {
        static let speechModel = "speechModel"
        static let recordSystemAudio = "recordSystemAudio"
        static let importFromICloud = "importFromICloud"
        static let hasSeenWelcome = "hasSeenWelcome"
        static let useClaudeForAsk = "useClaudeForAsk"
        static let modelFolderPrefix = "modelFolder."
    }
}
