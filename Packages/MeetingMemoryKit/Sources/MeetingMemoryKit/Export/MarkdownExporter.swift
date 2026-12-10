import Foundation

/// Writes a meeting as a Markdown note (summary, decisions, action items, transcript).
public enum MarkdownExporter {
    public static func note(
        meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        decisions: [Decision],
        actionItems: [ActionItem],
        includeTranscript: Bool = true,
        generatedAt: Date = Date()
    ) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .long
        dateFormatter.timeStyle = .short
        let dueFormatter = DateFormatter()
        dueFormatter.dateStyle = .medium
        dueFormatter.timeStyle = .none
        let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.key, $0.name) })
        func speakerName(_ key: String) -> String { names[key] ?? Speaker.defaultName(for: key) }

        var lines: [String] = []
        lines.append("# \(escape(meeting.title))")
        lines.append("")
        var meta = [dateFormatter.string(from: meeting.date)]
        if meeting.duration > 0 { meta.append(TimeFormat.duration(meeting.duration)) }
        if !speakers.isEmpty { meta.append(speakers.map(\.name).joined(separator: ", ")) }
        lines.append("_\(meta.joined(separator: " · "))_")
        lines.append("")

        if let summary = meeting.summary, !summary.isEmpty {
            lines.append("## Summary")
            lines.append("")
            lines.append(summary)
            lines.append("")
        }
        if !meeting.keyPoints.isEmpty {
            lines.append("## Key points")
            lines.append("")
            for point in meeting.keyPoints {
                lines.append("- \(point.text) _(\(TimeFormat.clock(point.timestamp)))_")
            }
            lines.append("")
        }
        if !meeting.topics.isEmpty {
            lines.append("**Topics:** \(meeting.topics.joined(separator: ", "))")
            lines.append("")
        }
        lines.append("## Decisions")
        lines.append("")
        if decisions.isEmpty {
            lines.append("_No decisions were recorded._")
        } else {
            for decision in decisions {
                lines.append("- \(decision.text) _(\(TimeFormat.clock(decision.timestamp)))_")
            }
        }
        lines.append("")
        lines.append("## Action items")
        lines.append("")
        if actionItems.isEmpty {
            lines.append("_No action items were recorded._")
        } else {
            for item in actionItems {
                var detail: [String] = []
                if let owner = item.owner { detail.append("**\(owner)**") }
                if let due = item.dueDate {
                    detail.append("due \(dueFormatter.string(from: due))")
                } else if let phrase = item.duePhrase {
                    detail.append("due \(phrase)")
                }
                detail.append("_(\(TimeFormat.clock(item.timestamp)))_")
                lines.append("- [\(item.isDone ? "x" : " ")] \(item.text) — \(detail.joined(separator: ", "))")
            }
        }
        lines.append("")
        if includeTranscript, !segments.isEmpty {
            lines.append("## Transcript")
            lines.append("")
            for segment in segments {
                lines.append("**\(speakerName(segment.speakerKey))** [\(TimeFormat.clock(segment.start))]: \(segment.text)")
                lines.append("")
            }
        }
        lines.append("---")
        lines.append("_Exported from Meeting Memory on \(dateFormatter.string(from: generatedAt)). Transcribed on this Mac._")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// A safe file name for the note.
    public static func fileName(for meeting: Meeting) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let title = meeting.title.components(separatedBy: invalid).joined(separator: "-")
        return "\(formatter.string(from: meeting.date)) \(title).md"
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
    }
}
