import MeetingMemoryKit
import SwiftUI

/// Open action items from every meeting in one list.
struct ActionItemsView: View {
    @Environment(AppModel.self) private var model
    @State private var items: [ActionItem] = []
    @State private var showDone = false

    var body: some View {
        Group {
            if visible.isEmpty {
                ContentUnavailableView {
                    Label(showDone ? "No Action Items" : "All Caught Up", systemImage: "checklist.checked")
                } description: {
                    Text("Action items from your meetings appear here, with owners and due dates when they were said.")
                }
            } else {
                List {
                    ForEach(groups, id: \.meeting.id) { group in
                        Section {
                            ForEach(group.items) { item in
                                ActionItemRow(item: item) {
                                    model.open(item.meetingID, at: item.timestamp, play: true)
                                }
                                .padding(.vertical, 3)
                            }
                        } header: {
                            HStack {
                                Button(group.meeting.title) { model.open(group.meeting.id) }
                                    .buttonStyle(.plain)
                                    .font(.headline)
                                Spacer()
                                Button("Add to Reminders") { model.addToReminders(meetingID: group.meeting.id) }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Action Items")
        .toolbar {
            ToolbarItem {
                Toggle(isOn: $showDone) {
                    Label("Show Done", systemImage: "checkmark.circle")
                }
                .help("Show completed items")
            }
        }
        .task(id: model.libraryRevision) {
            items = (try? model.store.allActionItems()) ?? []
        }
    }

    private var visible: [ActionItem] {
        showDone ? items : items.filter { !$0.isDone }
    }

    private var groups: [(meeting: Meeting, items: [ActionItem])] {
        var result: [(meeting: Meeting, items: [ActionItem])] = []
        for item in visible {
            guard let meeting = model.meeting(item.meetingID) else { continue }
            if let index = result.firstIndex(where: { $0.meeting.id == meeting.id }) {
                result[index].items.append(item)
            } else {
                result.append((meeting, [item]))
            }
        }
        return result
    }
}
