import MeetingMemoryKit
import SwiftUI

struct MeetingListView: View {
    @Environment(AppModel.self) private var model
    @State private var pendingDelete: Meeting?

    var body: some View {
        @Bindable var model = model
        Group {
            if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchResultsView()
            } else if model.meetings.isEmpty {
                ContentUnavailableView {
                    Label("No Meetings Yet", systemImage: "waveform")
                } description: {
                    Text("Record, import, or drop a file here.")
                } actions: {
                    if model.hasSample {
                        Button("Try the Sample Meeting") { Task { await model.importSample() } }
                            .accessibilityIdentifier("importSampleButtonList")
                    }
                }
            } else if model.visibleMeetings.isEmpty {
                ContentUnavailableView("Nothing Matches", systemImage: "line.3.horizontal.decrease.circle", description: Text("Try a different filter."))
            } else {
                list
            }
        }
        .navigationTitle(title)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search all transcripts")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                filterMenu
            }
        }
        .confirmationDialog(
            "Delete “\(pendingDelete?.title ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { meeting in
            Button("Delete Meeting and Audio", role: .destructive) { model.delete(meeting.id) }
        } message: { _ in
            Text("The transcript, notes and audio file are removed from this Mac.")
        }
    }

    private var title: String {
        switch model.sidebarSelection {
        case .source(.recorded): return "Recorded on Mac"
        case .source(.iphone): return "From iPhone"
        case .source(.imported), .source(.sample): return "Imported"
        default: return "All Meetings"
        }
    }

    private var list: some View {
        @Bindable var model = model
        return List(selection: Binding(get: { model.selectedMeetingID }, set: { id in
            if let id { model.open(id) } else { model.selectedMeetingID = nil }
        })) {
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.meetings) { meeting in
                        MeetingRow(meeting: meeting, openActions: model.openActionCounts[meeting.id] ?? 0)
                            .tag(meeting.id)
                            .contextMenu { menu(for: meeting) }
                    }
                }
            }
        }
        .listStyle(.inset)
        .accessibilityIdentifier("meetingList")
    }

    @ViewBuilder
    private func menu(for meeting: Meeting) -> some View {
        Button("Export Meeting Note…") { model.exportMarkdown(meetingID: meeting.id) }
        Button("Add Action Items to Reminders") { model.addToReminders(meetingID: meeting.id) }
        Button("Show Audio in Finder") { model.revealInFinder(meeting.id) }
        Divider()
        Button("Transcribe Again") { model.reprocess(meeting.id) }
            .disabled(meeting.status.isActive)
        Divider()
        Button("Delete…", role: .destructive) { pendingDelete = meeting }
    }

    private var filterMenu: some View {
        @Bindable var model = model
        return Menu {
            Picker("Date", selection: $model.dateFilter) {
                ForEach(DateFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.inline)
            Toggle("Only Meetings with Open Action Items", isOn: $model.onlyWithOpenActions)
        } label: {
            Label("Filter", systemImage: model.dateFilter == .anyTime && !model.onlyWithOpenActions
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Filter meetings")
    }

    private struct DaySection {
        var title: String
        var meetings: [Meeting]
    }

    private var sections: [DaySection] {
        let calendar = Calendar.current
        var result: [DaySection] = []
        for meeting in model.visibleMeetings {
            let title: String
            if calendar.isDateInToday(meeting.date) {
                title = "Today"
            } else if calendar.isDateInYesterday(meeting.date) {
                title = "Yesterday"
            } else if let weekAgo = calendar.date(byAdding: .day, value: -7, to: Date()), meeting.date > weekAgo {
                title = "Past 7 Days"
            } else {
                title = meeting.date.formatted(.dateTime.month(.wide).year())
            }
            if let index = result.firstIndex(where: { $0.title == title }) {
                result[index].meetings.append(meeting)
            } else {
                result.append(DaySection(title: title, meetings: [meeting]))
            }
        }
        return result
    }
}

struct MeetingRow: View {
    let meeting: Meeting
    let openActions: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: meeting.source.symbolName)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .help(meeting.source.label)
                Text(meeting.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if openActions > 0 {
                    Badge(text: "\(openActions)", systemImage: "checklist", tint: Theme.accent)
                        .help("\(openActions) open action item\(openActions == 1 ? "" : "s")")
                }
            }
            HStack(spacing: 6) {
                Text(meeting.dateLine)
                if meeting.duration > 0 {
                    Text("·")
                    Text(TimeFormat.duration(meeting.duration))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if meeting.status.isActive {
                HStack(spacing: 6) {
                    if meeting.progress > 0 {
                        ProgressView(value: meeting.progress).frame(maxWidth: 120)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                    Text(meeting.status.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if meeting.status == .failed {
                Label(meeting.errorMessage ?? "Couldn't transcribe", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if let summary = meeting.summary, !summary.isEmpty {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("meetingRow")
    }
}

/// Search results across every transcript, grouped by meeting, with matched words highlighted.
struct SearchResultsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.searchResults.isEmpty {
                if model.isSearching {
                    ProgressView("Searching…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView.search(text: model.searchText)
                }
            } else {
                List {
                    ForEach(groups, id: \.meetingID) { group in
                        Section {
                            ForEach(group.hits) { hit in
                                Button {
                                    model.open(hit.meetingID, at: hit.start)
                                } label: {
                                    SearchHitRow(hit: hit)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("searchResult")
                            }
                        } header: {
                            HStack {
                                Text(group.title)
                                Spacer()
                                Text(group.date.formatted(date: .abbreviated, time: .omitted))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private struct Group_: Identifiable {
        var meetingID: UUID
        var title: String
        var date: Date
        var hits: [SearchHit]
        var id: UUID { meetingID }
    }

    private var groups: [Group_] {
        var result: [Group_] = []
        for hit in model.searchResults {
            if let index = result.firstIndex(where: { $0.meetingID == hit.meetingID }) {
                if result[index].hits.count < 6 { result[index].hits.append(hit) }
            } else {
                result.append(Group_(meetingID: hit.meetingID, title: hit.meetingTitle, date: hit.meetingDate, hits: [hit]))
            }
        }
        return result
    }
}

struct SearchHitRow: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(hit.speakerName)
                    .font(.caption.weight(.semibold))
                Text(TimeFormat.clock(hit.start))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if !hit.isKeywordMatch {
                    Badge(text: "Similar meaning", tint: .purple)
                }
            }
            Text(highlighted)
                .font(.callout)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private var highlighted: AttributedString {
        let source = hit.text
        var text = AttributedString(source)
        for word in hit.matchedWords where !word.isEmpty {
            var searchStart = source.startIndex
            while let range = source.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<source.endIndex) {
                let isWordStart = range.lowerBound == source.startIndex || !source[source.index(before: range.lowerBound)].isLetter
                if isWordStart,
                   let lower = AttributedString.Index(range.lowerBound, within: text),
                   let upper = AttributedString.Index(range.upperBound, within: text) {
                    text[lower..<upper].backgroundColor = Theme.amber.opacity(0.35)
                    text[lower..<upper].font = .callout.weight(.semibold)
                }
                searchStart = range.upperBound
            }
        }
        return text
    }
}
