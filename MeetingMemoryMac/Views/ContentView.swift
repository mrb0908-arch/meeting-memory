import MeetingMemoryKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var columns: NavigationSplitViewVisibility

    init(columns: NavigationSplitViewVisibility = .all) {
        _columns = State(initialValue: columns)
    }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
        } content: {
            middleColumn
                .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 520)
        } detail: {
            if let meeting = model.meeting(model.selectedMeetingID) {
                MeetingDetailView(meeting: meeting)
                    .id(meeting.id)
            } else {
                DetailPlaceholder()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                RecordingToolbar()
                Button {
                    model.chooseFilesToImport()
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .help("Import audio or video (⌘I)")
                .accessibilityIdentifier("importButton")
            }
        }
        .overlay {
            if model.isDropTargeted { DropOverlay() }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.handleDrop(urls)
        } isTargeted: { targeted in
            model.isDropTargeted = targeted
        }
        .alert(item: $model.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message), dismissButton: .default(Text("OK")))
        }
        .sheet(isPresented: $model.showWelcome) {
            WelcomeView()
                .environment(model)
        }
    }

    @ViewBuilder
    private var middleColumn: some View {
        switch model.sidebarSelection {
        case .ask:
            AskView()
        case .actionItems:
            ActionItemsView()
        default:
            MeetingListView()
        }
    }
}

struct DetailPlaceholder: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.meetings.isEmpty {
            EmptyLibraryView()
        } else {
            ContentUnavailableView {
                Label("No Meeting Selected", systemImage: "waveform")
            } description: {
                Text(model.sidebarSelection == .ask
                     ? "Ask a question, then click a citation to hear that moment."
                     : "Choose a meeting to read its transcript, summary and action items.")
            }
        }
    }
}

/// First-run and empty-library call to action.
struct EmptyLibraryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform.badge.mic")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(Theme.accent.gradient)
            VStack(spacing: 6) {
                Text("Your meetings, remembered")
                    .font(.title2.weight(.semibold))
                Text("Record a meeting, drop in an audio or video file, or try the sample.\nEverything is transcribed on this Mac.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    model.toggleRecording()
                } label: {
                    Label("Record", systemImage: "record.circle")
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(Theme.record)

                Button {
                    model.chooseFilesToImport()
                } label: {
                    Label("Import Audio…", systemImage: "square.and.arrow.down")
                }
                .controlSize(.large)

                if model.hasSample {
                    Button {
                        Task { await model.importSample() }
                    } label: {
                        Label("Try the Sample Meeting", systemImage: "sparkles")
                    }
                    .controlSize(.large)
                    .accessibilityIdentifier("importSampleButton")
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DropOverlay: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2.5, dash: [9, 6]))
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.system(size: 42, weight: .light))
                    .foregroundStyle(Theme.accent)
                Text("Drop audio or video to transcribe")
                    .font(.title3.weight(.semibold))
                Text("m4a · mp3 · wav · mp4 · mov")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}
