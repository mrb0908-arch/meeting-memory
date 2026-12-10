import MeetingMemoryKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            Section("Library") {
                row("All Meetings", "rectangle.stack", .allMeetings, count: model.meetings.count)
                row("Recorded on Mac", MeetingSource.recorded.symbolName, .source(.recorded), count: count(.recorded))
                row("From iPhone", MeetingSource.iphone.symbolName, .source(.iphone), count: count(.iphone))
                row("Imported", MeetingSource.imported.symbolName, .source(.imported), count: count(.imported) + count(.sample))
            }
            Section("Tools") {
                Label("Ask", systemImage: "bubble.left.and.text.bubble.right")
                    .tag(SidebarItem.ask)
                    .accessibilityIdentifier("sidebarAsk")
                row("Action Items", "checklist", .actionItems, count: model.openActionCounts.values.reduce(0, +))
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            SidebarStatus()
        }
    }

    private func count(_ source: MeetingSource) -> Int {
        model.meetings.filter { $0.source == source }.count
    }

    private func row(_ title: String, _ symbol: String, _ item: SidebarItem, count: Int) -> some View {
        Label(title, systemImage: symbol)
            .badge(count)
            .tag(item)
    }
}

/// Model download, processing and iPhone sync status, pinned to the bottom of the sidebar.
struct SidebarStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.speech.state {
            case .working(let progress, let label):
                VStack(alignment: .leading, spacing: 4) {
                    Text(label)
                        .font(.caption.weight(.medium))
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                    Text("\(Int(progress * 100))% · stays on this Mac")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("modelDownloadStatus")
            case .failed(let message):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Speech model unavailable", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    Button("Try Again") { model.speech.warmUp() }
                        .controlSize(.small)
                }
            case .notDownloaded, .ready:
                EmptyView()
            }

            if let active = model.meetings.first(where: { $0.status.isActive && $0.status != .queued }) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("\(active.status.label)…")
                        .font(.caption)
                        .lineLimit(1)
                }
            }

            iCloudLine
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var iCloudLine: some View {
        switch model.inbox.status {
        case .watching:
            Label("Watching iPhone uploads", systemImage: "icloud")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(model.inbox.folderURL.path)
        case .importing(let name):
            Label("Importing \(name)", systemImage: "icloud.and.arrow.down")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .iCloudDriveUnavailable:
            Label("iCloud Drive is off", systemImage: "icloud.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Turn on iCloud Drive to receive recordings from the iPhone app.")
        case .off:
            EmptyView()
        }
    }
}
