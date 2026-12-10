import MeetingMemoryKit
import SwiftUI

/// Everything the detail pane shows for one meeting, loaded from the store.
struct MeetingDetailData {
    var segments: [TranscriptSegment] = []
    var speakers: [Speaker] = []
    var decisions: [Decision] = []
    var actionItems: [ActionItem] = []

    func speaker(_ key: String) -> Speaker? { speakers.first { $0.key == key } }
}

struct MeetingDetailView: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    @State private var data = MeetingDetailData()
    @State private var editingTitle = false
    @State private var titleDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            if meeting.status != .failed {
                Divider()
                PlayerBar(meeting: meeting)
            }
        }
        .task(id: "\(meeting.id)-\(model.revision(for: meeting.id))") {
            load()
        }
        .onAppear {
            if model.player.meetingID != meeting.id {
                model.player.load(meetingID: meeting.id, url: AppPaths.audioURL(for: meeting.audioFile), knownDuration: meeting.duration)
            }
        }
        .navigationTitle(meeting.title)
        .navigationSubtitle(meeting.dateLine)
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Menu {
                    Button("Export Meeting Note…") { model.exportMarkdown(meetingID: meeting.id) }
                    Button("Add Action Items to Reminders") { model.addToReminders(meetingID: meeting.id) }
                    Divider()
                    Button("Show Audio in Finder") { model.revealInFinder(meeting.id) }
                    Button("Transcribe Again") { model.reprocess(meeting.id) }
                        .disabled(meeting.status.isActive)
                    if meeting.status == .ready {
                        Button(KeychainStore.hasAPIKey ? "Rewrite Summary with Claude" : "Rewrite Summary") { model.regenerateSummary(meeting.id) }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .help("Export and other actions")
            }
        }
    }

    private func load() {
        let store = model.store
        data = MeetingDetailData(
            segments: (try? store.segments(meetingID: meeting.id)) ?? [],
            speakers: (try? store.speakers(meetingID: meeting.id)) ?? [],
            decisions: (try? store.decisions(meetingID: meeting.id)) ?? [],
            actionItems: (try? store.actionItems(meetingID: meeting.id)) ?? []
        )
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if editingTitle {
                    TextField("Title", text: $titleDraft)
                        .textFieldStyle(.plain)
                        .font(.title2.weight(.semibold))
                        .onSubmit {
                            model.rename(meeting.id, to: titleDraft)
                            editingTitle = false
                        }
                        .onExitCommand { editingTitle = false }
                } else {
                    Text(meeting.title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                        .onTapGesture(count: 2) {
                            titleDraft = meeting.title
                            editingTitle = true
                        }
                        .help("Double-click to rename")
                        .accessibilityIdentifier("meetingTitle")
                }
                Spacer()
                Badge(text: meeting.source.label, systemImage: meeting.source.symbolName)
            }
            HStack(spacing: 6) {
                Image(systemName: "calendar")
                Text(meeting.dateLine)
                if meeting.duration > 0 {
                    Text("·")
                    Text(TimeFormat.duration(meeting.duration))
                }
                if let language = meeting.language, !language.isEmpty, language != "en" {
                    Text("·")
                    Text(Locale.current.localizedString(forLanguageCode: language) ?? language)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if !data.speakers.isEmpty {
                SpeakerChips(meetingID: meeting.id, speakers: data.speakers)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        if meeting.status == .failed {
            ContentUnavailableView {
                Label("Couldn't Transcribe This Meeting", systemImage: "exclamationmark.triangle")
            } description: {
                Text(meeting.errorMessage ?? "Something went wrong.")
            } actions: {
                Button("Try Again") { model.reprocess(meeting.id) }
                    .buttonStyle(.borderedProminent)
            }
        } else if data.segments.isEmpty {
            ProcessingView(meeting: meeting, speechState: model.speech.state)
        } else {
            GeometryReader { proxy in
                if proxy.size.width > 760 {
                    HStack(spacing: 0) {
                        TranscriptView(meeting: meeting, data: data)
                        Divider()
                        InsightsPanel(meeting: meeting, data: data)
                            .frame(width: min(380, proxy.size.width * 0.42))
                    }
                } else {
                    NarrowDetail(meeting: meeting, data: data)
                }
            }
        }
    }
}

/// Tabs for narrow windows.
private struct NarrowDetail: View {
    let meeting: Meeting
    let data: MeetingDetailData
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Summary").tag(0)
                Text("Transcript").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            if tab == 0 {
                InsightsPanel(meeting: meeting, data: data)
            } else {
                TranscriptView(meeting: meeting, data: data)
            }
        }
    }
}

struct ProcessingView: View {
    let meeting: Meeting
    let speechState: SpeechModels.State

    var body: some View {
        VStack(spacing: 14) {
            ProgressView(value: progress) {
                Text(title)
                    .font(.headline)
            } currentValueLabel: {
                Text(detail)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 360)
            Label("Transcribing on this Mac. Audio never leaves it.", systemImage: "lock.shield")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("processingView")
    }

    private var title: String {
        if meeting.status == .waitingForModels, case .working(_, let label) = speechState { return label }
        return meeting.status == .ready ? "Loading…" : meeting.status.label
    }

    private var progress: Double? {
        if meeting.status == .waitingForModels, case .working(let value, _) = speechState { return value }
        return meeting.progress > 0 ? meeting.progress : nil
    }

    private var detail: String {
        if let progress { return "\(Int(progress * 100))%" }
        return meeting.status == .queued ? "Waiting for another meeting to finish" : "Working…"
    }
}

// MARK: - Speakers

struct SpeakerChips: View {
    @Environment(AppModel.self) private var model
    let meetingID: UUID
    let speakers: [Speaker]
    @State private var renaming: Speaker?
    @State private var draft = ""

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(speakers) { speaker in
                    Button {
                        draft = speaker.isUserNamed || speaker.isRecognized ? speaker.name : ""
                        renaming = speaker
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Theme.speakerColor(speaker.colorIndex))
                                .frame(width: 8, height: 8)
                            Text(speaker.name)
                            if speaker.isRecognized {
                                Image(systemName: "waveform.badge.checkmark")
                                    .foregroundStyle(.secondary)
                                    .help("Recognized by voice")
                            } else if !speaker.isUserNamed {
                                Image(systemName: "pencil")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .font(.callout)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.speakerColor(speaker.colorIndex).opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Rename this speaker")
                    .accessibilityIdentifier("speakerChip")
                    .popover(isPresented: Binding(get: { renaming?.key == speaker.key }, set: { if !$0 { renaming = nil } })) {
                        renamePopover(for: speaker)
                    }
                }
            }
        }
    }

    private func renamePopover(for speaker: Speaker) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who is \(speaker.name)?")
                .font(.headline)
            TextField("Name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit { save(speaker) }
            let suggestions = model.knownSpeakerNames.filter { name in
                !speakers.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } &&
                    (draft.isEmpty || name.localizedCaseInsensitiveContains(draft))
            }
            if !suggestions.isEmpty {
                HStack {
                    ForEach(suggestions.prefix(4), id: \.self) { name in
                        Button(name) {
                            draft = name
                            save(speaker)
                        }
                        .controlSize(.small)
                    }
                }
            }
            Text("Name the same voice in two meetings and Meeting Memory will recognize it from then on.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 240, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { renaming = nil }
                Button("Rename") { save(speaker) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
    }

    private func save(_ speaker: Speaker) {
        model.renameSpeaker(meetingID: meetingID, key: speaker.key, to: draft)
        renaming = nil
    }
}

// MARK: - Transcript

struct TranscriptView: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    let data: MeetingDetailData
    @State private var followPlayback = true
    @State private var flashedSegment: Int64?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(data.segments) { segment in
                        TranscriptRow(
                            segment: segment,
                            speaker: data.speaker(segment.speakerKey),
                            isCurrent: isCurrent(segment),
                            isFlashed: flashedSegment == segment.id
                        ) {
                            model.open(meeting.id, at: segment.start, play: true)
                        }
                        .id(segment.id)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 44) // room to scroll the last line clear of the Follow button
                .padding(.horizontal, 8)
            }
            .accessibilityIdentifier("transcript")
            .onChange(of: currentSegmentID) { _, id in
                guard followPlayback, model.player.isPlaying, let id else { return }
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: model.focusRequest) { _, request in
                focus(on: request, proxy: proxy)
            }
            .onAppear {
                focus(on: model.focusRequest, proxy: proxy)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Only useful while this meeting plays.
            if model.player.meetingID == meeting.id && model.player.isPlaying {
                Toggle(isOn: $followPlayback) {
                    Label("Follow", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(10)
                .help("Scroll the transcript along with playback")
            }
        }
    }

    private func focus(on request: AppModel.FocusRequest?, proxy: ScrollViewProxy) {
        guard let request, request.meetingID == meeting.id,
              let target = data.segments.last(where: { $0.start <= request.time + 0.05 }) ?? data.segments.first
        else { return }
        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(target.id, anchor: .center) }
        flashedSegment = target.id
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if flashedSegment == target.id { flashedSegment = nil }
        }
    }

    private var currentSegmentID: Int64? {
        guard model.player.meetingID == meeting.id else { return nil }
        let time = model.player.currentTime
        return data.segments.last(where: { $0.start <= time + 0.05 })?.id
    }

    private func isCurrent(_ segment: TranscriptSegment) -> Bool {
        guard model.player.meetingID == meeting.id, model.player.isPlaying || model.player.currentTime > 0 else { return false }
        return currentSegmentID == segment.id
    }
}

struct TranscriptRow: View {
    let segment: TranscriptSegment
    let speaker: Speaker?
    let isCurrent: Bool
    let isFlashed: Bool
    let onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(TimeFormat.clock(segment.start))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(speaker?.name ?? Speaker.defaultName(for: segment.speakerKey))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.speakerColor(speaker?.colorIndex ?? 0))
                Text(segment.text)
                    .font(.body)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .help("Click to play from here")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("transcriptLine")
    }

    private var background: Color {
        if isFlashed { return Theme.amber.opacity(0.3) }
        if isCurrent { return Theme.accent.opacity(0.14) }
        if hovering { return Color.primary.opacity(0.05) }
        return .clear
    }
}

// MARK: - Player

struct PlayerBar: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    @State private var scrubbing: Double?

    var body: some View {
        let player = model.player
        let isLoaded = player.meetingID == meeting.id
        let duration = max(isLoaded ? player.duration : meeting.duration, 0.1)
        HStack(spacing: 12) {
            Button { player.skip(by: -15) } label: { Image(systemName: "gobackward.15") }
                .buttonStyle(.borderless)
                .help("Back 15 seconds")
            Button {
                if !isLoaded { model.open(meeting.id) }
                player.togglePlay()
            } label: {
                Image(systemName: player.isPlaying && isLoaded ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.borderless)
            .help(player.isPlaying ? "Pause (⌥⌘P)" : "Play (⌥⌘P)")
            .accessibilityIdentifier("playButton")
            Button { player.skip(by: 15) } label: { Image(systemName: "goforward.15") }
                .buttonStyle(.borderless)
                .help("Forward 15 seconds")

            Text(TimeFormat.clock(scrubbing ?? (isLoaded ? player.currentTime : 0)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
            Slider(
                value: Binding(
                    get: { scrubbing ?? (isLoaded ? player.currentTime : 0) },
                    set: { scrubbing = $0 }
                ),
                in: 0...duration
            ) { editing in
                if !editing, let value = scrubbing {
                    if !isLoaded { model.open(meeting.id) }
                    player.seek(to: value)
                    scrubbing = nil
                }
            }
            .controlSize(.small)
            Text(TimeFormat.clock(duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)

            Menu {
                ForEach(PlaybackController.rates, id: \.self) { rate in
                    Button {
                        player.rate = rate
                    } label: {
                        if player.rate == rate { Label(rateLabel(rate), systemImage: "checkmark") } else { Text(rateLabel(rate)) }
                    }
                }
            } label: {
                Text(rateLabel(player.rate))
                    .font(.caption.monospacedDigit())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Playback speed")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func rateLabel(_ rate: Float) -> String {
        rate == 1 ? "1×" : String(format: "%g×", rate)
    }
}
