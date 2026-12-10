import Foundation

/// A speaker the user named in one meeting, with that speaker's voice embedding.
public struct VoiceSample: Hashable, Sendable {
    public var name: String
    public var meetingID: UUID
    public var embedding: [Float]

    public init(name: String, meetingID: UUID, embedding: [Float]) {
        self.name = name
        self.meetingID = meetingID
        self.embedding = embedding
    }
}

/// A remembered voice: every speaker the user gave the same name, averaged.
public struct VoiceProfile: Hashable, Sendable, Identifiable {
    public var name: String
    public var meetingCount: Int
    public var centroid: [Float]

    public var id: String { name.lowercased() }

    /// A voice is recognized automatically once it was named in enough meetings.
    public var isActive: Bool { meetingCount >= VoiceMemory.requiredMeetings }
}

/// Remembers who is who across meetings. After the user gives the same name to a speaker in
/// two different meetings, that voice is labeled automatically in new meetings.
public enum VoiceMemory {
    public static let requiredMeetings = 2
    /// Cosine similarity needed to call two speaker embeddings the same person.
    public static let matchThreshold: Float = 0.6
    /// How far ahead of the runner-up the best match must be.
    public static let margin: Float = 0.05

    public static func profiles(from samples: [VoiceSample]) -> [VoiceProfile] {
        var grouped: [String: (name: String, meetings: Set<UUID>, vectors: [[Float]])] = [:]
        for sample in samples where !sample.embedding.isEmpty {
            let key = sample.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            var entry = grouped[key] ?? (sample.name, [], [])
            entry.meetings.insert(sample.meetingID)
            entry.vectors.append(VectorMath.normalized(sample.embedding))
            grouped[key] = entry
        }
        return grouped.values.map { entry in
            VoiceProfile(name: entry.name, meetingCount: entry.meetings.count, centroid: VectorMath.normalized(VectorMath.mean(entry.vectors)))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Names for the speakers of a new meeting, keyed by speaker key. Each remembered voice is
    /// used at most once, and only clear matches are returned.
    public static func recognize(speakers: [(key: String, embedding: [Float])], profiles: [VoiceProfile]) -> [String: String] {
        let active = profiles.filter(\.isActive)
        guard !active.isEmpty else { return [:] }
        var pairs: [(key: String, profile: Int, similarity: Float)] = []
        for speaker in speakers where !speaker.embedding.isEmpty {
            let similarities = active.map { VectorMath.cosine(speaker.embedding, $0.centroid) }
            let sorted = similarities.sorted(by: >)
            guard let best = sorted.first, best >= matchThreshold else { continue }
            if sorted.count > 1, best - sorted[1] < margin { continue }
            if let index = similarities.firstIndex(of: best) {
                pairs.append((speaker.key, index, best))
            }
        }
        var result: [String: String] = [:]
        var usedProfiles = Set<Int>()
        for pair in pairs.sorted(by: { $0.similarity > $1.similarity }) where result[pair.key] == nil && !usedProfiles.contains(pair.profile) {
            result[pair.key] = active[pair.profile].name
            usedProfiles.insert(pair.profile)
        }
        return result
    }
}
