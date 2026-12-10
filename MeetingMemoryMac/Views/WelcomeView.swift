import MeetingMemoryKit
import SwiftUI

/// First-run sheet: what the app does, the one-time model download, and the sample meeting.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 92, height: 92)
            VStack(spacing: 6) {
                Text("Welcome to Meeting Memory")
                    .font(.largeTitle.weight(.semibold))
                Text("Record, transcribe, search and ask your meetings — all on this Mac.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                feature("record.circle", "Record or import", "Capture your mic and call audio, or drop in m4a, mp3, wav, mp4 or mov files.")
                feature("person.2.wave.2", "Know who said what", "Speakers are separated automatically. Name a voice twice and it's remembered.")
                feature("checklist", "Decisions and action items", "Owners and due dates when they're spoken, one click to Reminders.")
                feature("sparkle.magnifyingglass", "Ask your meetings", "Answers come only from your meetings, with a citation you can play.")
            }
            .frame(maxWidth: 440)

            modelStatus
                .frame(maxWidth: 440)

            HStack(spacing: 12) {
                if model.hasSample {
                    Button("Try the Sample Meeting") {
                        finish()
                        Task { await model.importSample() }
                    }
                    .accessibilityIdentifier("welcomeSampleButton")
                }
                Button("Get Started") { finish() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(36)
        .frame(width: 560)
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Theme.accent)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var modelStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch model.speech.state {
            case .working(let progress, let label):
                HStack {
                    Text(label).font(.callout.weight(.medium))
                    Spacer()
                    Text("\(Int(progress * 100))%").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                ProgressView(value: progress)
                Text("One-time download (\(model.settings.speechModel.detail.components(separatedBy: " · ").dropFirst().first ?? "")). You can start using the app now.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .ready:
                Label("Speech models are ready.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Try Again") { model.speech.warmUp() }
            case .notDownloaded:
                Button("Download Speech Models") { model.speech.warmUp() }
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func finish() {
        model.settings.hasSeenWelcome = true
        dismiss()
    }
}
