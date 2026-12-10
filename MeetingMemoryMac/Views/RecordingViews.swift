import MeetingMemoryKit
import SwiftUI

/// Record button, or — while recording — a live indicator with timer, level, pause and stop.
struct RecordingToolbar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let recorder = model.recorder
        switch recorder.state {
        case .idle:
            Button {
                model.toggleRecording()
            } label: {
                Label("Record", systemImage: "record.circle")
                    .foregroundStyle(Theme.record)
            }
            .help("Record a meeting: your microphone plus audio from calls (⇧⌘R)")
            .accessibilityIdentifier("recordButton")
        case .starting:
            ProgressView()
                .controlSize(.small)
                .help("Starting…")
        case .saving:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Saving…").font(.callout)
            }
        case .recording, .paused:
            RecordingIndicator(recorder: recorder, compact: false)
        }
    }
}

struct RecordingIndicator: View {
    let recorder: RecordingController
    var compact: Bool
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(recorder.state == .paused ? Color.secondary : Theme.record)
                .frame(width: 10, height: 10)
                .opacity(recorder.state == .recording && pulse ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
            Text(recorder.state == .paused ? "Paused" : "REC")
                .font(.caption.weight(.bold))
                .foregroundStyle(recorder.state == .paused ? Color.secondary : Theme.record)
            Text(TimeFormat.clock(recorder.elapsed))
                .font(.callout.monospacedDigit().weight(.medium))
                .accessibilityIdentifier("recordingTimer")
            LevelMeter(level: max(recorder.micLevel, recorder.systemLevel))
            if !compact {
                Image(systemName: recorder.capturesSystemAudio ? "speaker.wave.2.fill" : "mic.fill")
                    .foregroundStyle(.secondary)
                    .help(recorder.capturesSystemAudio ? "Recording your microphone and the Mac's audio" : "Recording your microphone")
            }
            Button {
                recorder.togglePause()
            } label: {
                Image(systemName: recorder.state == .paused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(.borderless)
            .help(recorder.state == .paused ? "Resume" : "Pause")
            .accessibilityIdentifier("pauseButton")
            Button {
                Task { await recorder.stop() }
            } label: {
                Image(systemName: "stop.fill")
                    .foregroundStyle(Theme.record)
            }
            .buttonStyle(.borderless)
            .help("Stop and save")
            .accessibilityIdentifier("stopButton")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Theme.record.opacity(0.1), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.record.opacity(0.35)))
        .popover(isPresented: Binding(get: { recorder.notice != nil && !compact }, set: { if !$0 { recorder.notice = nil } })) {
            if let notice = recorder.notice {
                VStack(alignment: .leading, spacing: 10) {
                    Text(notice)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Privacy Settings") {
                        RecordingController.openPrivacySettings("Privacy_ScreenCapture")
                    }
                }
                .padding(14)
                .frame(width: 300)
            }
        }
    }
}

/// Menu-bar item shown while recording, so the recording stays visible and controllable from anywhere.
struct RecordingMenuLabel: View {
    let recorder: RecordingController

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: recorder.state == .paused ? "pause.circle.fill" : "record.circle.fill")
            Text(TimeFormat.clock(recorder.elapsed))
                .monospacedDigit()
        }
    }
}

struct RecordingMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let recorder = model.recorder
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Meeting Memory")
                    .font(.headline)
                Spacer()
                Text(recorder.state == .paused ? "Paused" : "Recording")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(recorder.state == .paused ? Color.secondary : Theme.record)
            }
            RecordingIndicator(recorder: recorder, compact: true)
            Text(recorder.capturesSystemAudio ? "Microphone + Mac audio · saved on this Mac" : "Microphone · saved on this Mac")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            Button("Show Meeting Memory") {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.identifier?.rawValue.contains("main") ?? false }?.makeKeyAndOrderFront(nil)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
