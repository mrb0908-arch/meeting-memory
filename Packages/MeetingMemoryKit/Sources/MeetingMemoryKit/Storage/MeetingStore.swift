import Foundation

/// Everything Meeting Memory keeps: meetings, transcripts, speakers, insights and
/// search vectors, in one local SQLite file.
public final class MeetingStore: @unchecked Sendable {
    public enum Change: Sendable, Equatable {
        case library
        case meeting(UUID)
    }

    public let database: SQLiteDatabase
    private let observersLock = NSLock()
    private var observers: [UUID: @Sendable (Change) -> Void] = [:]

    public convenience init(path: String) throws {
        try self.init(database: SQLiteDatabase(path: path))
    }

    public init(database: SQLiteDatabase) throws {
        self.database = database
        try migrate()
    }

    public static func inMemory() throws -> MeetingStore {
        try MeetingStore(database: .inMemory())
    }

    // MARK: Observation

    @discardableResult
    public func observe(_ handler: @escaping @Sendable (Change) -> Void) -> UUID {
        let token = UUID()
        observersLock.lock()
        observers[token] = handler
        observersLock.unlock()
        return token
    }

    public func removeObserver(_ token: UUID) {
        observersLock.lock()
        observers[token] = nil
        observersLock.unlock()
    }

    private func notify(_ change: Change) {
        observersLock.lock()
        let handlers = Array(observers.values)
        observersLock.unlock()
        handlers.forEach { $0(change) }
    }

    // MARK: Schema

    private func migrate() throws {
        let version = try database.scalarInt("PRAGMA user_version") ?? 0
        if version < 1 {
            try database.executeScript(Self.schemaV1)
            try database.execute("PRAGMA user_version = 1")
        }
    }

    static let schemaV1 = """
    CREATE TABLE IF NOT EXISTS meetings (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        date REAL NOT NULL,
        duration REAL NOT NULL DEFAULT 0,
        source TEXT NOT NULL,
        audio_file TEXT NOT NULL,
        original_name TEXT,
        status TEXT NOT NULL,
        progress REAL NOT NULL DEFAULT 0,
        error TEXT,
        summary TEXT,
        key_points TEXT,
        topics TEXT,
        insights_origin TEXT,
        insights_note TEXT,
        language TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS meetings_date ON meetings(date DESC);

    CREATE TABLE IF NOT EXISTS segments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
        idx INTEGER NOT NULL,
        start REAL NOT NULL,
        end REAL NOT NULL,
        speaker_key TEXT NOT NULL,
        text TEXT NOT NULL,
        words TEXT,
        embedding BLOB
    );
    CREATE INDEX IF NOT EXISTS segments_meeting ON segments(meeting_id, idx);

    CREATE VIRTUAL TABLE IF NOT EXISTS segments_fts USING fts5(
        text, content='segments', content_rowid='id', tokenize='porter unicode61'
    );
    CREATE TRIGGER IF NOT EXISTS segments_ai AFTER INSERT ON segments BEGIN
        INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
    END;
    CREATE TRIGGER IF NOT EXISTS segments_ad AFTER DELETE ON segments BEGIN
        INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
    END;
    CREATE TRIGGER IF NOT EXISTS segments_au AFTER UPDATE OF text ON segments BEGIN
        INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
        INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
    END;

    CREATE TABLE IF NOT EXISTS speakers (
        meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
        key TEXT NOT NULL,
        name TEXT NOT NULL,
        user_named INTEGER NOT NULL DEFAULT 0,
        recognized INTEGER NOT NULL DEFAULT 0,
        color INTEGER NOT NULL DEFAULT 0,
        embedding BLOB,
        PRIMARY KEY (meeting_id, key)
    );

    CREATE TABLE IF NOT EXISTS action_items (
        id TEXT PRIMARY KEY,
        meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
        position INTEGER NOT NULL DEFAULT 0,
        text TEXT NOT NULL,
        owner TEXT,
        owner_speaker TEXT,
        due_date REAL,
        due_phrase TEXT,
        timestamp REAL NOT NULL DEFAULT 0,
        done INTEGER NOT NULL DEFAULT 0,
        reminder_id TEXT,
        origin TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS action_items_meeting ON action_items(meeting_id, position);

    CREATE TABLE IF NOT EXISTS decisions (
        id TEXT PRIMARY KEY,
        meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
        position INTEGER NOT NULL DEFAULT 0,
        text TEXT NOT NULL,
        timestamp REAL NOT NULL DEFAULT 0,
        origin TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS decisions_meeting ON decisions(meeting_id, position);

    CREATE TABLE IF NOT EXISTS metadata (
        key TEXT PRIMARY KEY,
        value TEXT
    );
    """

    // MARK: Metadata

    public func metadata(_ key: String) throws -> String? {
        try database.query("SELECT value FROM metadata WHERE key = ?", [key]) { $0.optionalString(0) }.first ?? nil
    }

    public func setMetadata(_ key: String, _ value: String?) throws {
        try database.execute("INSERT INTO metadata(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
    }

    // MARK: Meetings

    private static let meetingColumns = "id, title, date, duration, source, audio_file, original_name, status, progress, error, summary, key_points, topics, insights_origin, insights_note, language, created_at, updated_at"

    private static func decodeMeeting(_ row: SQLRow) -> Meeting {
        let decoder = JSONDecoder()
        let keyPoints = row.optionalString(11).flatMap { try? decoder.decode([KeyPoint].self, from: Data($0.utf8)) } ?? []
        let topics = row.optionalString(12).flatMap { try? decoder.decode([String].self, from: Data($0.utf8)) } ?? []
        return Meeting(
            id: row.uuid(0),
            title: row.string(1),
            date: row.date(2),
            duration: row.double(3),
            source: MeetingSource(rawValue: row.string(4)) ?? .imported,
            audioFile: row.string(5),
            originalFileName: row.optionalString(6),
            status: ProcessingStatus(rawValue: row.string(7)) ?? .queued,
            progress: row.double(8),
            errorMessage: row.optionalString(9),
            summary: row.optionalString(10),
            keyPoints: keyPoints,
            topics: topics,
            insightsOrigin: row.optionalString(13).flatMap(InsightsOrigin.init(rawValue:)),
            insightsNote: row.optionalString(14),
            language: row.optionalString(15),
            createdAt: row.date(16),
            updatedAt: row.date(17)
        )
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    public func insert(_ meeting: Meeting) throws {
        try database.execute("""
            INSERT INTO meetings (\(Self.meetingColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                meeting.id, meeting.title, meeting.date, meeting.duration, meeting.source.rawValue,
                meeting.audioFile, meeting.originalFileName, meeting.status.rawValue, meeting.progress,
                meeting.errorMessage, meeting.summary, Self.json(meeting.keyPoints), Self.json(meeting.topics),
                meeting.insightsOrigin?.rawValue, meeting.insightsNote, meeting.language, meeting.createdAt, meeting.updatedAt,
            ])
        notify(.library)
    }

    public func update(_ meeting: Meeting) throws {
        try database.execute("""
            UPDATE meetings SET title = ?, date = ?, duration = ?, source = ?, audio_file = ?, original_name = ?,
                status = ?, progress = ?, error = ?, summary = ?, key_points = ?, topics = ?, insights_origin = ?,
                insights_note = ?, language = ?, updated_at = ?
            WHERE id = ?
            """, [
                meeting.title, meeting.date, meeting.duration, meeting.source.rawValue, meeting.audioFile,
                meeting.originalFileName, meeting.status.rawValue, meeting.progress, meeting.errorMessage,
                meeting.summary, Self.json(meeting.keyPoints), Self.json(meeting.topics), meeting.insightsOrigin?.rawValue,
                meeting.insightsNote, meeting.language, Date(), meeting.id,
            ])
        notify(.meeting(meeting.id))
    }

    public func updateStatus(_ id: UUID, status: ProcessingStatus, progress: Double = 0, error: String? = nil) throws {
        try database.execute(
            "UPDATE meetings SET status = ?, progress = ?, error = ?, updated_at = ? WHERE id = ?",
            [status.rawValue, progress, error, Date(), id]
        )
        notify(.meeting(id))
    }

    public func updateDuration(_ id: UUID, duration: TimeInterval, language: String?) throws {
        try database.execute("UPDATE meetings SET duration = ?, language = ?, updated_at = ? WHERE id = ?", [duration, language, Date(), id])
        notify(.meeting(id))
    }

    public func rename(_ id: UUID, title: String) throws {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        try database.execute("UPDATE meetings SET title = ?, updated_at = ? WHERE id = ?", [cleaned, Date(), id])
        notify(.meeting(id))
    }

    public func meeting(_ id: UUID) throws -> Meeting? {
        try database.query("SELECT \(Self.meetingColumns) FROM meetings WHERE id = ?", [id], Self.decodeMeeting).first
    }

    public func meetings() throws -> [Meeting] {
        try database.query("SELECT \(Self.meetingColumns) FROM meetings ORDER BY date DESC", [], Self.decodeMeeting)
    }

    public func meetings(ids: [UUID]) throws -> [UUID: Meeting] {
        guard !ids.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let rows = try database.query("SELECT \(Self.meetingColumns) FROM meetings WHERE id IN (\(placeholders))", ids, Self.decodeMeeting)
        return Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func delete(_ id: UUID) throws {
        try database.execute("DELETE FROM meetings WHERE id = ?", [id])
        notify(.library)
    }

    /// Meetings that were interrupted mid-processing (for example by quitting the app).
    public func unfinishedMeetingIDs() throws -> [UUID] {
        try database.query("SELECT id FROM meetings WHERE status NOT IN ('ready', 'failed') ORDER BY created_at", []) { $0.uuid(0) }
    }

    // MARK: Transcript

    private static func decodeSegment(_ row: SQLRow) -> TranscriptSegment {
        let words = row.optionalString(7).flatMap { try? JSONDecoder().decode([Word].self, from: Data($0.utf8)) } ?? []
        return TranscriptSegment(
            id: row.int64(0), meetingID: row.uuid(1), index: row.int(2), start: row.double(3), end: row.double(4),
            speakerKey: row.string(5), text: row.string(6), words: words
        )
    }

    private static let segmentColumns = "id, meeting_id, idx, start, end, speaker_key, text, words"

    /// Replaces the transcript and speakers of a meeting in one transaction.
    @discardableResult
    public func replaceTranscript(meetingID: UUID, segments: [SegmentDraft], speakers: [Speaker]) throws -> [TranscriptSegment] {
        let stored: [TranscriptSegment] = try database.transaction {
            try database.execute("DELETE FROM segments WHERE meeting_id = ?", [meetingID])
            try database.execute("DELETE FROM speakers WHERE meeting_id = ?", [meetingID])
            var result: [TranscriptSegment] = []
            for (index, segment) in segments.enumerated() {
                try database.execute(
                    "INSERT INTO segments (meeting_id, idx, start, end, speaker_key, text, words) VALUES (?, ?, ?, ?, ?, ?, ?)",
                    [meetingID, index, segment.start, segment.end, segment.speakerKey, segment.text, Self.json(segment.words)]
                )
                result.append(TranscriptSegment(
                    id: database.lastInsertRowID, meetingID: meetingID, index: index, start: segment.start, end: segment.end,
                    speakerKey: segment.speakerKey, text: segment.text, words: segment.words
                ))
            }
            for speaker in speakers {
                try database.execute(
                    "INSERT INTO speakers (meeting_id, key, name, user_named, recognized, color, embedding) VALUES (?, ?, ?, ?, ?, ?, ?)",
                    [meetingID, speaker.key, speaker.name, speaker.isUserNamed, speaker.isRecognized, speaker.colorIndex,
                     speaker.embedding.map(VectorCoding.data(from:))]
                )
            }
            return result
        }
        notify(.meeting(meetingID))
        return stored
    }

    public func segments(meetingID: UUID) throws -> [TranscriptSegment] {
        try database.query("SELECT \(Self.segmentColumns) FROM segments WHERE meeting_id = ? ORDER BY idx", [meetingID], Self.decodeSegment)
    }

    public func segments(ids: [Int64]) throws -> [Int64: TranscriptSegment] {
        guard !ids.isEmpty else { return [:] }
        var result: [Int64: TranscriptSegment] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 400) {
            let slice = Array(ids[chunk..<min(chunk + 400, ids.count)])
            let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
            let rows = try database.query("SELECT \(Self.segmentColumns) FROM segments WHERE id IN (\(placeholders))", slice, Self.decodeSegment)
            for row in rows { result[row.id] = row }
        }
        return result
    }

    /// The segments around `segment` (same meeting), including itself, in order.
    public func neighbors(of segment: TranscriptSegment, radius: Int = 1) throws -> [TranscriptSegment] {
        try database.query(
            "SELECT \(Self.segmentColumns) FROM segments WHERE meeting_id = ? AND idx BETWEEN ? AND ? ORDER BY idx",
            [segment.meetingID, segment.index - radius, segment.index + radius],
            Self.decodeSegment
        )
    }

    public func segmentCount() throws -> Int {
        Int(try database.scalarInt("SELECT COUNT(*) FROM segments") ?? 0)
    }

    public func setEmbeddings(_ vectors: [(segmentID: Int64, vector: [Float])]) throws {
        try database.transaction {
            for item in vectors {
                try database.execute("UPDATE segments SET embedding = ? WHERE id = ?", [VectorCoding.data(from: item.vector), item.segmentID])
            }
        }
    }

    public func allSegmentEmbeddings() throws -> [(segmentID: Int64, meetingID: UUID, vector: [Float])] {
        try database.query("SELECT id, meeting_id, embedding FROM segments WHERE embedding IS NOT NULL", []) { row in
            (row.int64(0), row.uuid(1), VectorCoding.vector(from: row.data(2)) ?? [])
        }
    }

    public func segmentIDsMissingEmbeddings() throws -> [UUID] {
        try database.query("SELECT DISTINCT meeting_id FROM segments WHERE embedding IS NULL", []) { $0.uuid(0) }
    }

    /// Full-text search over transcript segments. Lower rank is better (bm25).
    public func fullTextSearch(_ ftsQuery: String, limit: Int) throws -> [(segmentID: Int64, rank: Double)] {
        guard !ftsQuery.isEmpty else { return [] }
        return try database.query(
            "SELECT rowid, bm25(segments_fts) FROM segments_fts WHERE segments_fts MATCH ? ORDER BY bm25(segments_fts) LIMIT ?",
            [ftsQuery, limit]
        ) { ($0.int64(0), $0.double(1)) }
    }

    // MARK: Speakers

    private static func decodeSpeaker(_ row: SQLRow) -> Speaker {
        Speaker(
            meetingID: row.uuid(0), key: row.string(1), name: row.string(2), isUserNamed: row.bool(3),
            isRecognized: row.bool(4), colorIndex: row.int(5), embedding: VectorCoding.vector(from: row.data(6))
        )
    }

    public func speakers(meetingID: UUID) throws -> [Speaker] {
        try database.query(
            "SELECT meeting_id, key, name, user_named, recognized, color, embedding FROM speakers WHERE meeting_id = ? ORDER BY color, key",
            [meetingID], Self.decodeSpeaker
        )
    }

    public func speakerNames(meetingIDs: [UUID]) throws -> [UUID: [String: String]] {
        guard !meetingIDs.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: meetingIDs.count).joined(separator: ",")
        let rows = try database.query("SELECT meeting_id, key, name FROM speakers WHERE meeting_id IN (\(placeholders))", meetingIDs) {
            ($0.uuid(0), $0.string(1), $0.string(2))
        }
        var result: [UUID: [String: String]] = [:]
        for (meeting, key, name) in rows { result[meeting, default: [:]][key] = name }
        return result
    }

    /// Renames a speaker in one meeting. The name now counts toward voice memory.
    public func renameSpeaker(meetingID: UUID, key: String, name: String) throws {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        try database.execute(
            "UPDATE speakers SET name = ?, user_named = 1, recognized = 0 WHERE meeting_id = ? AND key = ?",
            [cleaned, meetingID, key]
        )
        try database.execute(
            "UPDATE action_items SET owner = ? WHERE meeting_id = ? AND owner_speaker = ?",
            [cleaned, meetingID, key]
        )
        notify(.meeting(meetingID))
    }

    /// Every speaker the user has named, with a voice embedding. Feeds voice memory.
    public func namedVoiceSamples() throws -> [VoiceSample] {
        try database.query(
            "SELECT name, meeting_id, embedding FROM speakers WHERE user_named = 1 AND embedding IS NOT NULL",
            []
        ) { row in
            VoiceSample(name: row.string(0), meetingID: row.uuid(1), embedding: VectorCoding.vector(from: row.data(2)) ?? [])
        }.filter { !$0.embedding.isEmpty }
    }

    /// Names speakers that voice memory recognized. Never replaces a name the user typed.
    public func applyRecognizedNames(meetingID: UUID, names: [String: String]) throws {
        guard !names.isEmpty else { return }
        try database.transaction {
            for (key, name) in names {
                try database.execute(
                    "UPDATE speakers SET name = ?, recognized = 1 WHERE meeting_id = ? AND key = ? AND user_named = 0",
                    [name, meetingID, key]
                )
                try database.execute(
                    "UPDATE action_items SET owner = ? WHERE meeting_id = ? AND owner_speaker = ? AND (owner IS NULL OR owner LIKE 'Speaker %')",
                    [name, meetingID, key]
                )
            }
        }
        notify(.meeting(meetingID))
    }

    /// Speakers that still have a default name but do have a voice embedding.
    public func unnamedVoices() throws -> [(meetingID: UUID, key: String, embedding: [Float])] {
        try database.query(
            "SELECT meeting_id, key, embedding FROM speakers WHERE user_named = 0 AND recognized = 0 AND embedding IS NOT NULL",
            []
        ) { row in
            (row.uuid(0), row.string(1), VectorCoding.vector(from: row.data(2)) ?? [])
        }.filter { !$0.embedding.isEmpty }
    }

    /// Stops recognizing a voice in future meetings. Existing names stay as they are.
    public func forgetVoice(named name: String) throws {
        try database.execute(
            "UPDATE speakers SET user_named = 0, recognized = 0 WHERE lower(name) = lower(?)",
            [name]
        )
        notify(.library)
    }

    // MARK: Insights

    public func saveInsights(meetingID: UUID, insights: MeetingInsights, note: String?) throws {
        try database.transaction {
            try database.execute("""
                UPDATE meetings SET summary = ?, key_points = ?, topics = ?, insights_origin = ?, insights_note = ?, updated_at = ?
                WHERE id = ?
                """, [insights.summary, Self.json(insights.keyPoints), Self.json(insights.topics), insights.origin.rawValue, note, Date(), meetingID])
            // Keep "done" and Reminders state for items that survive a re-run.
            let previous = try actionItems(meetingID: meetingID)
            try database.execute("DELETE FROM action_items WHERE meeting_id = ?", [meetingID])
            for (position, draft) in insights.actionItems.enumerated() {
                let match = previous.first { $0.text.caseInsensitiveCompare(draft.text) == .orderedSame }
                try database.execute("""
                    INSERT INTO action_items (id, meeting_id, position, text, owner, owner_speaker, due_date, due_phrase, timestamp, done, reminder_id, origin)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [
                        match?.id ?? UUID(), meetingID, position, draft.text, draft.owner, draft.ownerSpeakerKey, draft.dueDate,
                        draft.duePhrase, draft.timestamp, match?.isDone ?? false, match?.reminderID, insights.origin.rawValue,
                    ])
            }
            try database.execute("DELETE FROM decisions WHERE meeting_id = ?", [meetingID])
            for (position, draft) in insights.decisions.enumerated() {
                try database.execute(
                    "INSERT INTO decisions (id, meeting_id, position, text, timestamp, origin) VALUES (?, ?, ?, ?, ?, ?)",
                    [UUID(), meetingID, position, draft.text, draft.timestamp, insights.origin.rawValue]
                )
            }
        }
        notify(.meeting(meetingID))
    }

    private static let actionColumns = "id, meeting_id, text, owner, owner_speaker, due_date, due_phrase, timestamp, done, reminder_id, origin"

    private static func decodeAction(_ row: SQLRow) -> ActionItem {
        ActionItem(
            id: row.uuid(0), meetingID: row.uuid(1), text: row.string(2), owner: row.optionalString(3),
            ownerSpeakerKey: row.optionalString(4), dueDate: row.optionalDate(5), duePhrase: row.optionalString(6),
            timestamp: row.double(7), isDone: row.bool(8), reminderID: row.optionalString(9),
            origin: InsightsOrigin(rawValue: row.string(10)) ?? .onDevice
        )
    }

    public func actionItems(meetingID: UUID) throws -> [ActionItem] {
        try database.query("SELECT \(Self.actionColumns) FROM action_items WHERE meeting_id = ? ORDER BY position", [meetingID], Self.decodeAction)
    }

    /// Every action item in the library, most recent meeting first.
    public func allActionItems() throws -> [ActionItem] {
        try database.query(
            "SELECT \(Self.actionColumns.split(separator: ",").map { "a." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")) FROM action_items a JOIN meetings m ON m.id = a.meeting_id ORDER BY m.date DESC, a.position",
            [], Self.decodeAction
        )
    }

    public func openActionItemCounts() throws -> [UUID: Int] {
        let rows = try database.query("SELECT meeting_id, COUNT(*) FROM action_items WHERE done = 0 GROUP BY meeting_id", []) { ($0.uuid(0), $0.int(1)) }
        return Dictionary(rows, uniquingKeysWith: { first, _ in first })
    }

    public func setActionItemDone(_ id: UUID, meetingID: UUID, done: Bool) throws {
        try database.execute("UPDATE action_items SET done = ? WHERE id = ?", [done, id])
        notify(.meeting(meetingID))
    }

    public func setReminderIDs(_ ids: [UUID: String], meetingID: UUID) throws {
        try database.transaction {
            for (item, reminder) in ids {
                try database.execute("UPDATE action_items SET reminder_id = ? WHERE id = ?", [reminder, item])
            }
        }
        notify(.meeting(meetingID))
    }

    public func decisions(meetingID: UUID) throws -> [Decision] {
        try database.query("SELECT id, meeting_id, text, timestamp, origin FROM decisions WHERE meeting_id = ? ORDER BY position", [meetingID]) { row in
            Decision(id: row.uuid(0), meetingID: row.uuid(1), text: row.string(2), timestamp: row.double(3), origin: InsightsOrigin(rawValue: row.string(4)) ?? .onDevice)
        }
    }

    /// Builds the transcript view the intelligence layer works from.
    public func transcript(for meeting: Meeting) throws -> MeetingTranscript {
        let names = Dictionary(uniqueKeysWithValues: try speakers(meetingID: meeting.id).map { ($0.key, $0.name) })
        let lines = try segments(meetingID: meeting.id).map { segment in
            TranscriptLine(
                start: segment.start, end: segment.end, speakerKey: segment.speakerKey,
                speakerName: names[segment.speakerKey] ?? Speaker.defaultName(for: segment.speakerKey),
                text: segment.text, words: segment.words
            )
        }
        return MeetingTranscript(title: meeting.title, date: meeting.date, duration: meeting.duration, lines: lines)
    }
}
