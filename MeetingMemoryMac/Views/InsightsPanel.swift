import MeetingMemoryKit
import SwiftUI

/// Summary, key points, decisions and action items for one meeting.
struct InsightsPanel: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    let data: MeetingDetailData

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryCard
                if !meeting.keyPoints.isEmpty { keyPointsCard }
                decisionsCard
                actionItemsCard
            }
            .padding(16)
        }
        .background(.background)
    }

    // MARK: Summary

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Summary", systemImage: "text.alignleft")
                    .font(.headline)
                Spacer()
                if meeting.status == .summarizing {
                    ProgressView().controlSize(.small)
                } else if let origin = meeting.insightsOrigin {
                    Badge(
                        text: origin.label,
                        systemImage: origin == .claude ? "sparkles" : "lock.fill",
                        tint: origin == .claude ? .purple : .green
                    )
                    .help(origin == .claude ? "Written by Claude from the transcript text" : "Written on this Mac")
                }
            }
            if let summary = meeting.summary, !summary.isEmpty {
                Text(summary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("summaryText")
            } else {
                Text(meeting.status == .ready ? "No summary yet." : "The summary appears when transcription finishes.")
                    .foregroundStyle(.secondary)
            }
            if let note = meeting.insightsNote {
                Label(note, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !meeting.topics.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(meeting.topics, id: \.self) { topic in
                        Text(topic)
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Theme.accent.opacity(0.1), in: Capsule())
                    }
                }
            }
        }
        .card()
    }

    private var keyPointsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Key Points", systemImage: "list.bullet")
                .font(.headline)
            ForEach(Array(meeting.keyPoints.enumerated()), id: \.offset) { _, point in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TimestampButton(time: point.timestamp) { model.open(meeting.id, at: point.timestamp, play: true) }
                    Text(point.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .card()
    }

    // MARK: Decisions

    private var decisionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Decisions", systemImage: "checkmark.seal")
                .font(.headline)
            if data.decisions.isEmpty {
                Text(meeting.status == .ready ? "No decisions were stated." : "Waiting for the transcript…")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(data.decisions) { decision in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        TimestampButton(time: decision.timestamp) { model.open(meeting.id, at: decision.timestamp, play: true) }
                        Text(decision.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .card()
        .accessibilityIdentifier("decisions")
    }

    // MARK: Action items

    private var actionItemsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Action Items", systemImage: "checklist")
                    .font(.headline)
                Spacer()
                if !data.actionItems.isEmpty {
                    Button {
                        model.addToReminders(meetingID: meeting.id)
                    } label: {
                        Label("Add to Reminders", systemImage: "plus.circle")
                    }
                    .controlSize(.small)
                    .help("Add open action items to Apple Reminders")
                    .accessibilityIdentifier("addToReminders")
                }
            }
            if data.actionItems.isEmpty {
                Text(meeting.status == .ready ? "No action items were assigned." : "Waiting for the transcript…")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(data.actionItems) { item in
                    ActionItemRow(item: item) {
                        model.open(meeting.id, at: item.timestamp, play: true)
                    }
                }
            }
            Divider()
            Button {
                model.exportMarkdown(meetingID: meeting.id)
            } label: {
                Label("Export Meeting Note (Markdown)…", systemImage: "doc.text")
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("exportMarkdown")
        }
        .card()
    }
}

struct ActionItemRow: View {
    @Environment(AppModel.self) private var model
    let item: ActionItem
    var showsMeeting: String?
    let onJump: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("", isOn: Binding(get: { item.isDone }, set: { model.setDone(item, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .strikethrough(item.isDone)
                    .foregroundStyle(item.isDone ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let owner = item.owner {
                        Label(owner, systemImage: "person.fill")
                    }
                    if let due = item.dueDate {
                        Label(due.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()), systemImage: "calendar")
                            .foregroundStyle(due < Calendar.current.startOfDay(for: Date()) && !item.isDone ? Color.red : Color.secondary)
                    } else if let phrase = item.duePhrase {
                        Label(phrase, systemImage: "calendar")
                    }
                    if item.reminderID != nil {
                        Image(systemName: "bell.fill")
                            .help("In Reminders")
                    }
                    if let showsMeeting {
                        Text(showsMeeting).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    TimestampButton(time: item.timestamp, action: onJump)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("actionItem")
    }
}

/// Wraps chips onto multiple lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
