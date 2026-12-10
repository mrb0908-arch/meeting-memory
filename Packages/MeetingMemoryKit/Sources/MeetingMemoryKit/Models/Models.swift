import Foundation

/// Where a meeting's audio came from.
public enum MeetingSource: String, Codable, Sendable, CaseIterable, Identifiable {
    case recorded
    case imported
    case iphone
    case sample

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .recorded: return "Recorded on Mac"
        case .imported: return "Imported"
        case .iphone: return "From iPhone"
        case .sample: return "Sample"
        }
    }

    public var symbolName: String {
        switch self {
        case .recorded: return "record.circle"
        case .imported: return "square.and.arrow.down"
        case .iphone: return "iphone"
        case .sample: return "sparkles"
        }
    }
}

/// The processing pipeline stage a meeting is in.
public enum ProcessingStatus: String, Codable, Sendable {
    case queued
    case waitingForModels
    case transcribing
    case identifyingSpeakers
    case indexing
    case summarizing
    case ready
    case failed

    public var isActive: Bool { self != .ready && self != .failed }

    public var label: String {
        switch self {
        case .queued: return "Waiting to start"
        case .waitingForModels: return "Waiting for speech models"
        case .transcribing: return "Transcribing"
        case .identifyingSpeakers: return "Identifying speakers"
        case .indexing: return "Indexing for search"
        case .summarizing: return "Writing summary"
        case .ready: return "Ready"
        case .failed: return "Needs attention"
        }
    }
}

/// Who produced a summary, decision list or answer.
public enum InsightsOrigin: String, Codable, Sendable {
    case onDevice
    case claude

    public var label: String {
        switch self {
        case .onDevice: return "On-device"
        case .claude: return "Claude"
        }
    }
}

public struct KeyPoint: Codable, Hashable, Sendable {
    public var text: String
    public var timestamp: TimeInterval

    public init(text: String, timestamp: TimeInterval) {
        self.text = text
        self.timestamp = timestamp
    }
}

public struct Meeting: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var title: String
    public var date: Date
    public var duration: TimeInterval
    public var source: MeetingSource
    /// Path of the audio file, relative to the library folder.
    public var audioFile: String
    public var originalFileName: String?
    public var status: ProcessingStatus
    public var progress: Double
    public var errorMessage: String?
    public var summary: String?
    public var keyPoints: [KeyPoint]
    public var topics: [String]
    public var insightsOrigin: InsightsOrigin?
    public var insightsNote: String?
    public var language: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        date: Date,
        duration: TimeInterval = 0,
        source: MeetingSource,
        audioFile: String,
        originalFileName: String? = nil,
        status: ProcessingStatus = .queued,
        progress: Double = 0,
        errorMessage: String? = nil,
        summary: String? = nil,
        keyPoints: [KeyPoint] = [],
        topics: [String] = [],
        insightsOrigin: InsightsOrigin? = nil,
        insightsNote: String? = nil,
        language: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.duration = duration
        self.source = source
        self.audioFile = audioFile
        self.originalFileName = originalFileName
        self.status = status
        self.progress = progress
        self.errorMessage = errorMessage
        self.summary = summary
        self.keyPoints = keyPoints
        self.topics = topics
        self.insightsOrigin = insightsOrigin
        self.insightsNote = insightsNote
        self.language = language
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct Word: Codable, Hashable, Sendable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct TranscriptSegment: Identifiable, Hashable, Codable, Sendable {
    public var id: Int64
    public var meetingID: UUID
    public var index: Int
    public var start: TimeInterval
    public var end: TimeInterval
    public var speakerKey: String
    public var text: String
    public var words: [Word]

    public init(id: Int64, meetingID: UUID, index: Int, start: TimeInterval, end: TimeInterval, speakerKey: String, text: String, words: [Word] = []) {
        self.id = id
        self.meetingID = meetingID
        self.index = index
        self.start = start
        self.end = end
        self.speakerKey = speakerKey
        self.text = text
        self.words = words
    }
}

public struct Speaker: Identifiable, Hashable, Codable, Sendable {
    public var meetingID: UUID
    public var key: String
    public var name: String
    /// True once the user typed a name for this speaker.
    public var isUserNamed: Bool
    /// True when the name came from voice memory (a voice named in earlier meetings).
    public var isRecognized: Bool
    public var colorIndex: Int
    public var embedding: [Float]?

    public var id: String { key }

    public init(meetingID: UUID, key: String, name: String, isUserNamed: Bool = false, isRecognized: Bool = false, colorIndex: Int = 0, embedding: [Float]? = nil) {
        self.meetingID = meetingID
        self.key = key
        self.name = name
        self.isUserNamed = isUserNamed
        self.isRecognized = isRecognized
        self.colorIndex = colorIndex
        self.embedding = embedding
    }

    /// "Speaker 3" style default label for a key like "S3".
    public static func defaultName(for key: String) -> String {
        let number = key.drop(while: { !$0.isNumber })
        return number.isEmpty ? "Speaker" : "Speaker \(number)"
    }
}

public struct ActionItem: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var meetingID: UUID
    public var text: String
    public var owner: String?
    public var ownerSpeakerKey: String?
    public var dueDate: Date?
    public var duePhrase: String?
    public var timestamp: TimeInterval
    public var isDone: Bool
    public var reminderID: String?
    public var origin: InsightsOrigin

    public init(id: UUID = UUID(), meetingID: UUID, text: String, owner: String? = nil, ownerSpeakerKey: String? = nil, dueDate: Date? = nil, duePhrase: String? = nil, timestamp: TimeInterval = 0, isDone: Bool = false, reminderID: String? = nil, origin: InsightsOrigin = .onDevice) {
        self.id = id
        self.meetingID = meetingID
        self.text = text
        self.owner = owner
        self.ownerSpeakerKey = ownerSpeakerKey
        self.dueDate = dueDate
        self.duePhrase = duePhrase
        self.timestamp = timestamp
        self.isDone = isDone
        self.reminderID = reminderID
        self.origin = origin
    }
}

public struct Decision: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var meetingID: UUID
    public var text: String
    public var timestamp: TimeInterval
    public var origin: InsightsOrigin

    public init(id: UUID = UUID(), meetingID: UUID, text: String, timestamp: TimeInterval, origin: InsightsOrigin) {
        self.id = id
        self.meetingID = meetingID
        self.text = text
        self.timestamp = timestamp
        self.origin = origin
    }
}

// MARK: - Drafts produced by the intelligence layer

public struct ActionItemDraft: Hashable, Sendable {
    public var text: String
    public var owner: String?
    public var ownerSpeakerKey: String?
    public var dueDate: Date?
    public var duePhrase: String?
    public var timestamp: TimeInterval

    public init(text: String, owner: String? = nil, ownerSpeakerKey: String? = nil, dueDate: Date? = nil, duePhrase: String? = nil, timestamp: TimeInterval = 0) {
        self.text = text
        self.owner = owner
        self.ownerSpeakerKey = ownerSpeakerKey
        self.dueDate = dueDate
        self.duePhrase = duePhrase
        self.timestamp = timestamp
    }
}

public struct DecisionDraft: Hashable, Sendable {
    public var text: String
    public var timestamp: TimeInterval

    public init(text: String, timestamp: TimeInterval) {
        self.text = text
        self.timestamp = timestamp
    }
}

public struct MeetingInsights: Sendable {
    public var summary: String
    public var keyPoints: [KeyPoint]
    public var topics: [String]
    public var decisions: [DecisionDraft]
    public var actionItems: [ActionItemDraft]
    public var origin: InsightsOrigin

    public init(summary: String, keyPoints: [KeyPoint], topics: [String], decisions: [DecisionDraft], actionItems: [ActionItemDraft], origin: InsightsOrigin) {
        self.summary = summary
        self.keyPoints = keyPoints
        self.topics = topics
        self.decisions = decisions
        self.actionItems = actionItems
        self.origin = origin
    }
}

/// One speaker turn as the intelligence layer sees it.
public struct TranscriptLine: Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var speakerKey: String
    public var speakerName: String
    public var text: String
    public var words: [Word]

    public init(start: TimeInterval, end: TimeInterval, speakerKey: String, speakerName: String, text: String, words: [Word] = []) {
        self.start = start
        self.end = end
        self.speakerKey = speakerKey
        self.speakerName = speakerName
        self.text = text
        self.words = words
    }
}

public struct MeetingTranscript: Sendable {
    public var title: String
    public var date: Date
    public var duration: TimeInterval
    public var lines: [TranscriptLine]

    public init(title: String, date: Date, duration: TimeInterval, lines: [TranscriptLine]) {
        self.title = title
        self.date = date
        self.duration = duration
        self.lines = lines
    }

    /// Speaker names in order of first appearance.
    public var speakerNames: [String] {
        var seen = Set<String>()
        var names: [String] = []
        for line in lines where !seen.contains(line.speakerName) {
            seen.insert(line.speakerName)
            names.append(line.speakerName)
        }
        return names
    }

    public var isEmpty: Bool {
        lines.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
