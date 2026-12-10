import AVFoundation
import MeetingMemoryKit
import SwiftUI
import UniformTypeIdentifiers

private let accent = Color("AccentColor")
private let recordRed = Color(red: 0.93, green: 0.24, blue: 0.26)

/// The whole app: recorder controls on top, recordings below.
struct RecorderView: View {
    @Environment(RecorderModel.self) private var model
    @State private var player = RecordingPlayer()

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            VStack(spacing: 0) {
                RecorderPanel()
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                RecordingsList(player: player)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Meeting Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.showFolderPicker = true
                    } label: {
                        Image(systemName: model.destination == nil ? "icloud.slash" : "icloud")
                    }
                    .accessibilityLabel("Choose iCloud folder")
                    .accessibilityIdentifier("folderButton")
                }
            }
            .fileImporter(isPresented: $model.showFolderPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { model.setFolder(url) }
            }
            .alert("Meeting Memory", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }
}

struct RecorderPanel: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        VStack(spacing: 18) {
            DestinationBanner()

            VStack(spacing: 6) {
                Text(TimeFormat.clock(model.elapsed))
                    .font(.system(size: 60, weight: .light, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("timerLabel")
                Text(statusText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(model.state == .recording ? recordRed : .secondary)
                    .accessibilityIdentifier("statusLabel")
            }

            LevelMeterView(levels: model.levels, active: model.state == .recording)
                .frame(height: 56)

            controls
        }
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var statusText: String {
        switch model.state {
        case .idle: return "Ready to record"
        case .recording: return "Recording"
        case .paused: return "Paused"
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 34) {
            if model.isActive {
                Button {
                    model.togglePause()
                } label: {
                    Image(systemName: model.state == .paused ? "play.fill" : "pause.fill")
                        .font(.title2)
                        .frame(width: 64, height: 64)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .accessibilityLabel(model.state == .paused ? "Resume" : "Pause")
                .accessibilityIdentifier("pauseButton")

                Button {
                    model.stop()
                } label: {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(recordRed)
                        .frame(width: 30, height: 30)
                        .frame(width: 84, height: 84)
                        .background(Circle().stroke(recordRed.opacity(0.35), lineWidth: 5))
                }
                .accessibilityLabel("Stop and save")
                .accessibilityIdentifier("stopButton")
            } else {
                Button {
                    Task { await model.start() }
                } label: {
                    Circle()
                        .fill(recordRed)
                        .frame(width: 66, height: 66)
                        .frame(width: 84, height: 84)
                        .background(Circle().stroke(recordRed.opacity(0.35), lineWidth: 5))
                }
                .accessibilityLabel("Record")
                .accessibilityIdentifier("recordButton")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .sensoryFeedback(.impact, trigger: model.state)
    }
}

/// Where recordings go, or a prompt to choose the folder.
struct DestinationBanner: View {
    @Environment(RecorderModel.self) private var model

    var body: some View {
        if let destination = model.destination {
            Label {
                Text("Sends to \(destination)")
            } icon: {
                Image(systemName: "checkmark.icloud.fill")
                    .foregroundStyle(accent)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("destinationLabel")
        } else {
            Button {
                model.showFolderPicker = true
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Choose where recordings go", systemImage: "icloud.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                    Text("Pick iCloud Drive › Meeting Memory (or iCloud Drive — the folder is created). Your Mac imports anything saved there.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chooseFolderButton")
        }
    }
}

struct LevelMeterView: View {
    let levels: [Float]
    let active: Bool

    var body: some View {
        GeometryReader { proxy in
            let count = levels.count
            let spacing: CGFloat = 3
            let width = max(2, (proxy.size.width - spacing * CGFloat(count - 1)) / CGFloat(count))
            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(active ? recordRed.opacity(0.35 + Double(level) * 0.65) : Color(.tertiaryLabel))
                        .frame(width: width, height: max(4, proxy.size.height * CGFloat(level)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.linear(duration: 0.1), value: levels)
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue("\(Int((levels.last ?? 0) * 100)) percent")
    }
}

struct RecordingsList: View {
    @Environment(RecorderModel.self) private var model
    let player: RecordingPlayer

    var body: some View {
        List {
            Section {
                if model.recordings.isEmpty {
                    Text("Your recordings appear here. Each one is sent to your Mac when you stop.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.recordings) { recording in
                        RecordingRow(recording: recording, isPlaying: player.playingID == recording.id) {
                            player.toggle(recording.id, url: model.fileURL(for: recording))
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            let recording = model.recordings[index]
                            if player.playingID == recording.id { player.stop() }
                            model.delete(recording)
                        }
                    }
                }
            } header: {
                Text("Recordings")
            } footer: {
                if !model.recordings.isEmpty {
                    Text("Recordings stay on this iPhone until you delete them. Transcription happens on your Mac.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { model.uploadPending() }
    }
}

struct RecordingRow: View {
    @Environment(RecorderModel.self) private var model
    let recording: LocalRecording
    let isPlaying: Bool
    let onPlay: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onPlay) {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title)
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? "Stop playback" : "Play")
            VStack(alignment: .leading, spacing: 3) {
                Text(recording.title)
                    .font(.body.weight(.medium))
                HStack(spacing: 6) {
                    Text(TimeFormat.clock(recording.duration))
                        .monospacedDigit()
                    Text("·")
                        .accessibilityHidden(true)
                    uploadLabel
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if case .failed = recording.upload {
                Button("Retry") { model.uploadPending() }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recordingRow")
    }

    private var uploadLabel: some View {
        // A plain icon-and-text pair: list rows give a Label's icon its own wide column.
        HStack(spacing: 4) {
            Image(systemName: uploadIcon)
                .accessibilityHidden(true)
            Text(uploadText)
        }
        .foregroundStyle(isFailed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
    }

    private var uploadIcon: String {
        switch recording.upload {
        case .uploaded: return "checkmark.icloud"
        case .uploading: return "arrow.up.circle"
        case .pending: return "clock"
        case .failed: return "exclamationmark.icloud"
        }
    }

    private var uploadText: String {
        if case .pending = recording.upload, model.destination == nil { return "Choose a folder to send" }
        return recording.upload.label
    }

    private var isFailed: Bool {
        if case .failed = recording.upload { return true }
        return false
    }
}

/// Plays one local recording at a time.
@Observable
@MainActor
final class RecordingPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playingID: String?
    @ObservationIgnored private var player: AVAudioPlayer?

    func toggle(_ id: String, url: URL) {
        if playingID == id {
            stop()
            return
        }
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.play()
            self.player = player
            playingID = id
        } catch {
            playingID = nil
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}
