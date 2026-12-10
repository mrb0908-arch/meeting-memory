import XCTest
@testable import MeetingMemoryRecorder

@MainActor
final class RecorderTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RecorderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "RecorderTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeFile(_ library: RecordingLibrary, seconds: TimeInterval = 1) throws -> URL {
        let url = library.newRecordingURL()
        try SimulatedRecorder.writeTone(to: url, seconds: seconds)
        return url
    }

    func testLibraryPersistsRecordingsAndUploadState() throws {
        let library = RecordingLibrary(root: root)
        let url = try makeFile(library)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("iPhone Recording "))
        let recording = library.add(fileURL: url, date: Date(), duration: 1)
        XCTAssertEqual(library.pending.map(\.fileName), [recording.fileName])

        library.setUpload(.uploading, for: recording.fileName)
        let reopened = RecordingLibrary(root: root)
        XCTAssertEqual(reopened.recordings.count, 1)
        XCTAssertEqual(reopened.recordings.first?.upload, .pending, "An upload cut off mid-way is retried")

        reopened.setUpload(.uploaded, for: recording.fileName)
        XCTAssertTrue(RecordingLibrary(root: root).pending.isEmpty)

        reopened.delete(reopened.recordings[0])
        XCTAssertTrue(RecordingLibrary(root: root).recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testNewFileNamesNeverCollide() throws {
        let library = RecordingLibrary(root: root)
        let date = Date()
        let first = library.newRecordingURL(date: date)
        try Data().write(to: first)
        let second = library.newRecordingURL(date: date)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(second.lastPathComponent.hasSuffix(" 2.m4a"))
    }

    func testUploaderCopiesIntoTheChosenFolder() throws {
        let library = RecordingLibrary(root: root)
        let uploader = CloudUploader(defaults: defaults)
        XCTAssertFalse(uploader.hasFolder)
        XCTAssertThrowsError(try uploader.upload(try makeFile(library)))

        let destination = root.appendingPathComponent("Drive/Meeting Memory", isDirectory: true)
        uploader.setDirectFolder(destination)
        XCTAssertTrue(uploader.hasFolder)
        XCTAssertEqual(uploader.destinationDescription, "Meeting Memory")
        let file = try makeFile(library)
        try uploader.upload(file)
        try uploader.upload(file) // replacing a previous copy is fine
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent(file.lastPathComponent).path))

        uploader.forgetFolder()
        XCTAssertFalse(uploader.hasFolder)
    }

    func testRecordPauseStopSendsTheFile() async throws {
        let destination = root.appendingPathComponent("Drive/Meeting Memory", isDirectory: true)
        let uploader = CloudUploader(defaults: defaults)
        uploader.setDirectFolder(destination)
        let model = RecorderModel(library: RecordingLibrary(root: root), uploader: uploader, recorder: SimulatedRecorder(), usesAudioSession: false)

        await model.start()
        XCTAssertEqual(model.state, .recording)
        try await Task.sleep(for: .milliseconds(1200))
        model.togglePause()
        XCTAssertEqual(model.state, .paused)
        model.togglePause()
        XCTAssertEqual(model.state, .recording)
        model.stop()

        XCTAssertEqual(model.state, .idle)
        XCTAssertEqual(model.recordings.count, 1)
        let recording = try XCTUnwrap(model.recordings.first)
        XCTAssertEqual(recording.upload, .uploaded)
        XCTAssertGreaterThanOrEqual(recording.duration, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent(recording.fileName).path))
    }

    func testRecordingsWaitUntilAFolderIsChosen() async throws {
        let uploader = CloudUploader(defaults: defaults)
        let model = RecorderModel(library: RecordingLibrary(root: root), uploader: uploader, recorder: SimulatedRecorder(), usesAudioSession: false)
        await model.start()
        model.stop()
        XCTAssertEqual(model.recordings.first?.upload, .pending)

        uploader.setDirectFolder(root.appendingPathComponent("Later", isDirectory: true))
        model.uploadPending()
        XCTAssertEqual(model.recordings.first?.upload, .uploaded)
    }

    func testLevelNormalization() {
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: 0), 1)
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: -50), 0)
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: -160), 0)
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: -25), 0.5, accuracy: 0.001)
        XCTAssertEqual(MicrophoneRecorder.normalized(decibels: .nan), 0)
    }
}
