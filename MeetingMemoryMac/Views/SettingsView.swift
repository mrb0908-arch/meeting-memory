import MeetingMemoryKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            SpeechSettings()
                .tabItem { Label("Speech", systemImage: "waveform") }
            ClaudeSettings()
                .tabItem { Label("Summaries", systemImage: "sparkles") }
            VoiceSettings()
                .tabItem { Label("Voices", systemImage: "person.wave.2") }
            PrivacySettings()
                .tabItem { Label("Privacy", systemImage: "lock.shield") }
        }
        .frame(width: 560)
        .scenePadding()
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Recording") {
                Toggle("Include audio from calls and apps (system audio)", isOn: $settings.recordSystemAudio)
                Text("Records your microphone and what your Mac plays, so both sides of a video call are captured. macOS asks for Screen & System Audio Recording permission the first time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("iPhone") {
                Toggle("Import recordings from the iPhone app", isOn: Binding(
                    get: { settings.importFromICloud },
                    set: { value in
                        settings.importFromICloud = value
                        if value { model.inbox.start() } else { model.inbox.stop() }
                    }
                ))
                LabeledContent("Watched folder") {
                    Text("iCloud Drive › \(RecordingNaming.iCloudFolderName)")
                        .foregroundStyle(.secondary)
                }
                Button("Show Folder in Finder") {
                    try? FileManager.default.createDirectory(at: model.inbox.folderURL, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(model.inbox.folderURL)
                }
                .disabled(model.inbox.status == .iCloudDriveUnavailable)
            }
            Section("Library") {
                LabeledContent("Location") {
                    Text(AppPaths.home.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Button("Show Library in Finder") {
                    NSWorkspace.shared.open(AppPaths.home)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SpeechSettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section("Speech model") {
                Picker("Model", selection: Binding(get: { model.settings.speechModel }, set: { model.speech.switchModel(to: $0) })) {
                    ForEach(SpeechModelChoice.allCases) { choice in
                        VStack(alignment: .leading) {
                            Text(choice.title)
                            Text(choice.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(choice)
                    }
                }
                .pickerStyle(.radioGroup)
                status
            }
            Section {
                Text("Transcription (WhisperKit) and speaker separation (SpeakerKit) run entirely on this Mac. Models download once from Hugging Face; your audio is never uploaded.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Delete Downloaded Models…", role: .destructive) { confirmDelete = true }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete the downloaded speech models?", isPresented: $confirmDelete) {
            Button("Delete Models", role: .destructive) { Task { await model.speech.deleteDownloadedModels() } }
        } message: {
            Text("They download again the next time you transcribe a meeting.")
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.speech.state {
        case .ready:
            Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .working(let progress, let label):
            VStack(alignment: .leading) {
                Text(label)
                ProgressView(value: progress)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Button("Try Again") { model.speech.warmUp() }
            }
        case .notDownloaded:
            Button("Download Now") { model.speech.warmUp() }
        }
    }
}

private struct ClaudeSettings: View {
    @Environment(AppModel.self) private var model
    @State private var keyDraft = ""
    @State private var hasKey = KeychainStore.hasAPIKey
    @State private var checking = false
    @State private var message: String?
    @State private var messageIsError = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Text("Meeting Memory writes summaries, decisions and action items on this Mac. Add a Claude API key for richer summaries and answers. Only transcript text is sent to Anthropic, and only when a key is set — never audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Claude API key") {
                if hasKey {
                    LabeledContent("Key") {
                        Label("Saved in your Keychain", systemImage: "key.fill")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Test Key") { Task { await test() } }
                            .disabled(checking)
                        Button("Remove Key", role: .destructive) {
                            KeychainStore.setAPIKey(nil)
                            hasKey = false
                            show("Key removed. Summaries are written on this Mac.", error: false)
                        }
                        if checking { ProgressView().controlSize(.small) }
                    }
                } else {
                    SecureField("sk-ant-…", text: $keyDraft)
                        .textContentType(.password)
                        .onSubmit { Task { await save() } }
                    HStack {
                        Button("Save Key") { Task { await save() } }
                            .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty || checking)
                        if checking { ProgressView().controlSize(.small) }
                        Spacer()
                        Link("Get a key", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                    }
                }
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(messageIsError ? .red : .secondary)
                }
            }
            Section("Use Claude for") {
                LabeledContent("Summaries") { Text(hasKey ? "On" : "Off — on-device").foregroundStyle(.secondary) }
                Toggle("Ask answers", isOn: $settings.useClaudeForAsk)
                    .disabled(!hasKey)
            }
        }
        .formStyle(.grouped)
    }

    private func save() async {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AnthropicClient.isPlausibleKey(key) else {
            show("That doesn't look like a Claude API key (they start with “sk-ant-”).", error: true)
            return
        }
        checking = true
        defer { checking = false }
        do {
            try await AnthropicClient(configuration: AnthropicConfiguration(apiKey: key)).validateKey()
        } catch let error as LLMError where error == .invalidKey {
            show("Anthropic didn't accept that key.", error: true)
            return
        } catch {
            // Offline or a temporary error: keep the key; summaries fall back to on-device if calls fail.
            show("Saved. Couldn't reach Anthropic to check it right now (\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)).", error: false)
            KeychainStore.setAPIKey(key)
            keyDraft = ""
            hasKey = true
            return
        }
        KeychainStore.setAPIKey(key)
        keyDraft = ""
        hasKey = true
        show("Key saved. New meetings get Claude summaries; use “Rewrite Summary with Claude” for older ones.", error: false)
    }

    private func test() async {
        guard let client = model.anthropicClient() else { return }
        checking = true
        defer { checking = false }
        do {
            try await client.validateKey()
            show("The key works.", error: false)
        } catch {
            show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, error: true)
        }
    }

    private func show(_ text: String, error: Bool) {
        message = text
        messageIsError = error
    }
}

private struct VoiceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Text("When you name a speaker in two different meetings, Meeting Memory remembers their voice and names them automatically in future meetings. Voice fingerprints stay in your library on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Remembered voices") {
                let profiles = model.voiceProfiles
                if profiles.isEmpty {
                    Text("No named voices yet. Click a speaker's name in a meeting to rename them.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(profiles) { profile in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(profile.name)
                                Text(profile.isActive
                                     ? "Recognized automatically · named in \(profile.meetingCount) meetings"
                                     : "Name them in one more meeting to recognize automatically")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Forget") { model.forgetVoice(profile.name) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct PrivacySettings: View {
    var body: some View {
        Form {
            Section("What stays on this Mac") {
                Label("Audio recordings and imported files", systemImage: "waveform")
                Label("Transcripts, speakers and voice fingerprints", systemImage: "text.quote")
                Label("Search index and embeddings", systemImage: "magnifyingglass")
                Label("On-device summaries, decisions and action items", systemImage: "checklist")
            }
            Section("What can leave it — only if you choose") {
                Label("Transcript text, sent to Anthropic when you add a Claude API key", systemImage: "sparkles")
                Label("Recordings from the iPhone app, carried by your own iCloud Drive", systemImage: "icloud")
                Label("Action items you add to Apple Reminders", systemImage: "checklist")
            }
            Section {
                Text("Meeting Memory has no account, no analytics and no servers of its own.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
