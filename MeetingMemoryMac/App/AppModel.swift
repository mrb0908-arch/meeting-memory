import AppKit
import MeetingMemoryKit
import Observation
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case allMeetings
    case source(MeetingSource)
    case actionItems
    case ask
}

enum DateFilter: String, CaseIterable, Identifiable {
    case anyTime
    case pastWeek
    case pastMonth
    case pastYear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anyTime: return "Any Time"
        case .pastWeek: return "Past Week"
        case .pastMonth: return "Past Month"
        case .pastYear: return "Past Year"
        }
    }

    func startDate(now: Date = Date()) -> Date? {
        let calendar = Calendar.current
        switch self {
        case .anyTime: return nil
        case .pastWeek: return calendar.date(byAdding: .day, value: -7, to: now)
        case .pastMonth: return calendar.date(byAdding: .month, value: -1, to: now)
        case .pastYear: return calendar.date(byAdding: .year, value: -1, to: now)
        }
    }
}

struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// The app's single source of truth: library, selection, search, Ask, recording and processing.
@Observable
@MainActor
final class AppModel {
    static let shared = AppModel()

    let settings: AppSettings
    let store: MeetingStore
    let search: SearchEngine
    let speech: SpeechModels
    let recorder = RecordingController()
    let player = PlaybackController()
    @ObservationIgnored private(set) var processor: MeetingProcessor!
    @ObservationIgnored private(set) var inbox: ICloudInboxWatcher!
    @ObservationIgnored private let reminders = RemindersExporter()

    private(set) var meetings: [Meeting] = []
    private(set) var openActionCounts: [UUID: Int] = [:]
    private(set) var revisions: [UUID: Int] = [:]
    private(set) var libraryRevision = 0

    var sidebarSelection: SidebarItem? = .allMeetings {
        didSet { if oldValue != sidebarSelection { scheduleSearch() } }
    }
    var selectedMeetingID: UUID?
    var searchText = "" {
        didSet { if oldValue != searchText { scheduleSearch() } }
    }
    private(set) var searchResults: [SearchHit] = []
    private(set) var isSearching = false
    var dateFilter: DateFilter = .anyTime {
        didSet { scheduleSearch() }
    }
    var onlyWithOpenActions = false

    private(set) var answers: [AskAnswer] = []
    private(set) var isAsking = false
    var askDraft = ""

    var alert: AppAlert?
    var showWelcome = false
    var isDropTargeted = false
    private(set) var importsInProgress = 0
    /// Transcript line to scroll to and flash (set by search results and citations).
    var focusRequest: FocusRequest?
    private(set) var startupError: String?

    struct FocusRequest: Equatable {
        var meetingID: UUID
        var time: TimeInterval
        var token = UUID()
    }

    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var observerToken: UUID?
    @ObservationIgnored private var started = false

    private init() {
        // Tests keep their preferences apart from the real app's.
        let defaults = AppPaths.isTesting ? (UserDefaults(suiteName: "com.brownsunited.meetingmemory.testing") ?? .standard) : .standard
        settings = AppSettings(defaults: defaults)
        var openedStore: MeetingStore
        var failure: String?
        do {
            try AppPaths.prepare()
            openedStore = try MeetingStore(path: AppPaths.databaseURL.path)
        } catch {
            failure = "Meeting Memory couldn't open its library (\(error.localizedDescription)). Changes this session won't be saved."
            openedStore = (try? MeetingStore.inMemory())!
        }
        store = openedStore
        startupError = failure
        search = SearchEngine(store: openedStore, embedder: EmbedderFactory.makeDefault())
        speech = SpeechModels(settings: settings)
        processor = MeetingProcessor(store: store, search: search, speech: speech) { [weak self] in
            self?.insightsService() ?? InsightsService()
        }
        inbox = ICloudInboxWatcher { [weak self] url, date in
            guard let self else { return false }
            return await self.importFiles([url], source: .iphone, recordedAt: date, select: false).isEmpty == false
        }
        recorder.onFinished = { [weak self] url, duration, started in
            await self?.addRecording(at: url, duration: duration, startedAt: started)
        }
        recorder.onError = { [weak self] message in
            self?.alert = AppAlert(title: "Recording", message: message)
        }
        reloadLibrary()
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        observerToken = store.observe { [weak self] change in
            Task { @MainActor [weak self] in self?.handle(change) }
        }
        if let startupError {
            alert = AppAlert(title: "Library unavailable", message: startupError)
        }
        recoverInterruptedRecordings()
        for id in (try? store.unfinishedMeetingIDs()) ?? [] {
            processor.enqueue(id)
        }
        let search = search
        Task.detached(priority: .utility) { try? search.reindexIfNeeded() }
        speech.warmUp()
        if settings.importFromICloud && !AppPaths.isTesting { inbox.start() }
        if !settings.hasSeenWelcome && !AppPaths.isTesting { showWelcome = true }
    }

    private func handle(_ change: MeetingStore.Change) {
        switch change {
        case .library:
            reloadLibrary()
        case .meeting(let id):
            revisions[id, default: 0] += 1
            reloadLibrary()
        }
    }

    func reloadLibrary() {
        meetings = (try? store.meetings()) ?? []
        openActionCounts = (try? store.openActionItemCounts()) ?? [:]
        libraryRevision += 1
        if let selectedMeetingID, !meetings.contains(where: { $0.id == selectedMeetingID }) {
            self.selectedMeetingID = nil
        }
    }

    func revision(for id: UUID) -> Int { revisions[id] ?? 0 }

    func meeting(_ id: UUID?) -> Meeting? {
        guard let id else { return nil }
        return meetings.first { $0.id == id }
    }

    // MARK: Library list

    /// Meetings for the current sidebar item and filters, newest first.
    var visibleMeetings: [Meeting] {
        let from = dateFilter.startDate()
        return meetings.filter { meeting in
            if case .source(let source) = sidebarSelection, meeting.source != source {
                if !(source == .imported && meeting.source == .sample) { return false }
            }
            if let from, meeting.date < from { return false }
            if onlyWithOpenActions && (openActionCounts[meeting.id] ?? 0) == 0 { return false }
            return true
        }
    }

    var currentSearchFilter: SearchFilter {
        var filter = SearchFilter(from: dateFilter.startDate())
        if case .source(let source) = sidebarSelection {
            filter.sources = source == .imported ? [.imported, .sample] : [source]
        }
        return filter
    }

    // MARK: Search

    private func scheduleSearch() {
        searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await self?.performSearch()
        }
    }

    /// Runs the current search now (the search field debounces into this).
    func performSearch() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        let filter = currentSearchFilter
        let search = search
        let hits = (try? await Task.detached(priority: .userInitiated) {
            try search.search(query, filter: filter, limit: 80)
        }.value) ?? []
        guard query == searchText.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        searchResults = hits
        isSearching = false
    }

    // MARK: Opening meetings

    /// Selects a meeting and, optionally, jumps to a moment in it.
    func open(_ meetingID: UUID, at time: TimeInterval? = nil, play: Bool = false) {
        selectedMeetingID = meetingID
        guard let meeting = meeting(meetingID) else { return }
        player.load(meetingID: meetingID, url: AppPaths.audioURL(for: meeting.audioFile), knownDuration: meeting.duration)
        if let time {
            player.seek(to: time, play: play)
            focusRequest = FocusRequest(meetingID: meetingID, time: time)
        } else if play {
            player.play()
        }
    }

    func play(_ citation: Citation) {
        open(citation.meetingID, at: citation.timestamp, play: true)
    }

    // MARK: Import

    func chooseFilesToImport() {
        let panel = NSOpenPanel()
        panel.title = "Import Audio or Video"
        panel.prompt = "Import"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Audio, .mp3, .wav, .mpeg4Movie, .quickTimeMovie]
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await importFiles(urls) }
    }

    /// Imports files into the library and queues them for transcription. Returns the new meeting ids.
    @discardableResult
    func importFiles(_ urls: [URL], source: MeetingSource = .imported, recordedAt: Date? = nil, select: Bool = true) async -> [UUID] {
        var created: [UUID] = []
        var failures: [String] = []
        for url in urls {
            importsInProgress += 1
            defer { importsInProgress -= 1 }
            let id = UUID()
            do {
                let imported = try await AudioImporter.importFile(url, id: id)
                let fileDate = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                let date = recordedAt ?? (source == .imported ? fileDate : Date())
                let title: String
                switch source {
                case .iphone: title = RecordingNaming.defaultTitle(for: date, source: .iphone)
                case .sample: title = "Launch Planning Sync"
                default: title = RecordingNaming.title(fromFileName: url.lastPathComponent)
                }
                let meeting = Meeting(
                    id: id, title: title, date: date, duration: imported.duration, source: source,
                    audioFile: imported.relativePath, originalFileName: url.lastPathComponent
                )
                try store.insert(meeting)
                created.append(id)
                processor.enqueue(id)
            } catch {
                failures.append((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
        reloadLibrary()
        if select, created.count == 1, let id = created.first {
            if sidebarSelection == .ask || sidebarSelection == .actionItems { sidebarSelection = .allMeetings }
            open(id)
        }
        if !failures.isEmpty {
            alert = AppAlert(title: failures.count == 1 ? "Couldn't import a file" : "Couldn't import \(failures.count) files", message: failures.joined(separator: "\n"))
        }
        return created
    }

    /// The sample meeting (about two minutes, three speakers): bundled in Debug builds, or passed with
    /// `--sample <path>`. Release builds leave it out, so the self-test passes it with `--sample`.
    static let sampleURL: URL? = {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--sample"), arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: arguments[index + 1])
        }
        return Bundle.main.url(forResource: "SampleMeeting", withExtension: "m4a")
    }()

    var hasSample: Bool { Self.sampleURL != nil }

    /// Adds the sample meeting, when this build has one.
    @discardableResult
    func importSample() async -> UUID? {
        guard let url = Self.sampleURL else {
            alert = AppAlert(title: "Sample missing", message: "The sample meeting isn't in this copy of the app.")
            return nil
        }
        return await importFiles([url], source: .sample).first
    }

    func handleDrop(_ urls: [URL]) -> Bool {
        let supported = urls.filter(AudioImporter.isSupported)
        guard !supported.isEmpty else {
            alert = AppAlert(title: "Can't import that", message: "Drop audio (m4a, mp3, wav) or video (mp4, mov) files.")
            return false
        }
        Task { await importFiles(supported) }
        return true
    }

    // MARK: Recording

    func toggleRecording() {
        Task { await recorder.toggle(includeSystemAudio: settings.recordSystemAudio) }
    }

    private func addRecording(at url: URL, duration: TimeInterval, startedAt: Date) async {
        let meeting = Meeting(
            title: RecordingNaming.defaultTitle(for: startedAt, source: .recorded),
            date: startedAt, duration: duration, source: .recorded,
            audioFile: "Audio/\(url.lastPathComponent)"
        )
        do {
            try store.insert(meeting)
            processor.enqueue(meeting.id)
            reloadLibrary()
            if sidebarSelection == .ask || sidebarSelection == .actionItems { sidebarSelection = .allMeetings }
            open(meeting.id)
        } catch {
            alert = AppAlert(title: "Recording", message: "The recording was saved to \(url.path) but couldn't be added to the library.")
        }
    }

    private func recoverInterruptedRecordings() {
        let leftovers = RecordingController.leftoverRecordings()
        guard !leftovers.isEmpty else { return }
        Task {
            for files in leftovers {
                let output = AppPaths.audioFolder.appendingPathComponent("\(UUID().uuidString).m4a")
                let date = (try? files.mic.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                if let duration = try? await AudioCaptureSession.mix(files, to: output) {
                    let meeting = Meeting(
                        title: "Recovered recording – " + RecordingNaming.defaultTitle(for: date, source: .recorded).replacingOccurrences(of: "Meeting – ", with: ""),
                        date: date, duration: duration, source: .recorded, audioFile: "Audio/\(output.lastPathComponent)"
                    )
                    try? store.insert(meeting)
                    processor.enqueue(meeting.id)
                }
                try? FileManager.default.removeItem(at: files.folder)
            }
            reloadLibrary()
        }
    }

    // MARK: Editing

    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? store.rename(id, title: trimmed)
    }

    func delete(_ id: UUID) {
        guard let meeting = meeting(id) else { return }
        if player.meetingID == id { player.unload() }
        if selectedMeetingID == id { selectedMeetingID = nil }
        try? store.delete(id)
        try? FileManager.default.removeItem(at: AppPaths.audioURL(for: meeting.audioFile))
        searchResults.removeAll { $0.meetingID == id }
        reloadLibrary()
    }

    func reprocess(_ id: UUID) {
        processor.enqueue(id)
    }

    func regenerateSummary(_ id: UUID) {
        Task { await processor.regenerateInsights(for: id) }
    }

    func revealInFinder(_ id: UUID) {
        guard let meeting = meeting(id) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([AppPaths.audioURL(for: meeting.audioFile)])
    }

    // MARK: Speakers

    func renameSpeaker(meetingID: UUID, key: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try store.renameSpeaker(meetingID: meetingID, key: key, name: trimmed)
            applyVoiceMemoryToLibrary()
            if meeting(meetingID)?.insightsOrigin == .onDevice {
                regenerateSummary(meetingID)
            }
        } catch {
            alert = AppAlert(title: "Couldn't rename speaker", message: error.localizedDescription)
        }
    }

    /// Once a voice has been named in two meetings, name it everywhere else it appears.
    func applyVoiceMemoryToLibrary() {
        guard let samples = try? store.namedVoiceSamples() else { return }
        let profiles = VoiceMemory.profiles(from: samples)
        guard profiles.contains(where: \.isActive), let unnamed = try? store.unnamedVoices() else { return }
        for (meetingID, voices) in Dictionary(grouping: unnamed, by: \.meetingID) {
            let names = VoiceMemory.recognize(speakers: voices.map { ($0.key, $0.embedding) }, profiles: profiles)
            guard !names.isEmpty else { continue }
            let taken = Set(((try? store.speakers(meetingID: meetingID)) ?? []).filter(\.isUserNamed).map { $0.name.lowercased() })
            let usable = names.filter { !taken.contains($0.value.lowercased()) }
            try? store.applyRecognizedNames(meetingID: meetingID, names: usable)
        }
    }

    var voiceProfiles: [VoiceProfile] {
        _ = libraryRevision
        return VoiceMemory.profiles(from: (try? store.namedVoiceSamples()) ?? [])
    }

    func forgetVoice(_ name: String) {
        try? store.forgetVoice(named: name)
        reloadLibrary()
    }

    /// Names typed for speakers before, for quick picking.
    var knownSpeakerNames: [String] {
        voiceProfiles.map(\.name)
    }

    // MARK: Action items

    func setDone(_ item: ActionItem, _ done: Bool) {
        try? store.setActionItemDone(item.id, meetingID: item.meetingID, done: done)
    }

    func addToReminders(meetingID: UUID) {
        guard let meeting = meeting(meetingID), let items = try? store.actionItems(meetingID: meetingID) else { return }
        Task {
            do {
                let created = try await reminders.export(items, meeting: meeting)
                try store.setReminderIDs(created, meetingID: meetingID)
                let count = created.count
                alert = AppAlert(
                    title: count == 0 ? "Already in Reminders" : "Added to Reminders",
                    message: count == 0 ? "Every open action item from this meeting is already in Reminders." : "\(count) action item\(count == 1 ? "" : "s") added to your default Reminders list."
                )
            } catch {
                alert = AppAlert(title: "Reminders", message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    // MARK: Export

    func markdown(for meetingID: UUID) -> String? {
        guard let meeting = meeting(meetingID) else { return nil }
        return MarkdownExporter.note(
            meeting: meeting,
            speakers: (try? store.speakers(meetingID: meetingID)) ?? [],
            segments: (try? store.segments(meetingID: meetingID)) ?? [],
            decisions: (try? store.decisions(meetingID: meetingID)) ?? [],
            actionItems: (try? store.actionItems(meetingID: meetingID)) ?? []
        )
    }

    func exportMarkdown(meetingID: UUID) {
        guard let meeting = meeting(meetingID), let text = markdown(for: meetingID) else { return }
        let panel = NSSavePanel()
        panel.title = "Export Meeting Note"
        panel.nameFieldStringValue = MarkdownExporter.fileName(for: meeting)
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            alert = AppAlert(title: "Export failed", message: error.localizedDescription)
        }
    }

    // MARK: Ask

    @discardableResult
    func ask(_ question: String) async -> AskAnswer {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        isAsking = true
        defer { isAsking = false }
        let remote: (any RemoteAnswerGenerating)? = settings.useClaudeForAsk ? anthropicClient().map { ClaudeAnswerGenerator(client: $0) } : nil
        let engine = AskEngine(store: store, search: search, remote: remote)
        let answer = await Task.detached(priority: .userInitiated) {
            await engine.answer(trimmed)
        }.value
        answers.insert(answer, at: 0)
        return answer
    }

    func clearAnswers() {
        answers.removeAll()
    }

    // MARK: Claude (optional)

    func anthropicClient() -> AnthropicClient? {
        guard let key = KeychainStore.apiKey() else { return nil }
        return AnthropicClient(configuration: AnthropicConfiguration(apiKey: key))
    }

    func insightsService() -> InsightsService {
        InsightsService(local: LocalInsightsGenerator(), remote: anthropicClient().map { ClaudeInsightsGenerator(client: $0) })
    }
}
