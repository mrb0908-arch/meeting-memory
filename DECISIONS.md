# Decisions

Choices made during the build where the brief left room. Each one is the simplest option that is still production quality.

## Project

- **One workspace, generated project.** `project.yml` (XcodeGen) is the source of truth. The generated `MeetingMemory.xcodeproj` is committed so the workspace opens without XcodeGen. Run `xcodegen generate` after adding files.
- **Shared Swift package.** `Packages/MeetingMemoryKit` holds everything that isn't UI or hardware: storage, transcript parsing, search, Ask, summaries, action items, voice memory and Markdown export. Both apps use it, and its tests run with `swift test`.
- **Swift 5 language mode** on the Swift 6.4 toolchain. WhisperKit and AVFoundation types are not all `Sendable` yet, and strict mode adds churn without catching real bugs here. App code still uses `@MainActor` and actors.
- Both apps shipped as **1.0.0 (build 1)**. The next Mac build is 2 in `project.yml`. The iPhone build stays at 1.

## Speech and speakers

- **WhisperKit** (`argmax-oss-swift`, pinned to exactly 1.1.1, MIT) for on-device transcription with word timestamps.
- **Default model: Whisper Large v3 Turbo** (`openai_whisper-large-v3-v20240930_626MB`, about 630 MB). Settings offers **Whisper Base** (about 150 MB) for older Macs. The model downloads once from Hugging Face (`argmaxinc/whisperkit-coreml`) into `~/Library/Application Support/Meeting Memory/Models`. Later launches load it from disk without the network. If the copy on disk is damaged, the app downloads only the missing files and tries once more.
- **Diarization: SpeakerKit's Pyannote pipeline** (same package, MIT). It runs on device and gives speaker turns plus a voice fingerprint for each speaker. If diarization fails, the transcript still lands with one speaker instead of the whole meeting failing.
- **Voice memory.** Each speaker's fingerprint is saved with the meeting. A name is remembered once you give the same name to that voice in **two** meetings (cosine similarity ≥ 0.6, with a 0.05 lead over the next-best match). Recognized names fill in new meetings but never replace a name you typed.
- **Audio never leaves the Mac.** Only model files are downloaded. Nothing is uploaded.

## Recording (Mac)

- **Microphone via AVAudioEngine, system audio via ScreenCaptureKit** (audio-only stream that leaves out Meeting Memory's own sounds). They are written to **two time-aligned 16-bit PCM CAF files**, so a crash loses at most the last buffer. On stop, they are mixed into one AAC `.m4a`.
- **Crash recovery.** Files left in `Recording In Progress` are mixed and imported on the next launch.
- **No echo cancellation.** It would change how the other people on the call sound. Headphones give the cleanest result, and the welcome screen says so.
- **Without Screen Recording permission** the app records the microphone only and says so, instead of refusing to record.

## Import

- **Audio files are copied as-is** (m4a, mp3, wav, aif/aiff, caf, aac). **Video files** (mp4, mov, m4v) have their soundtrack extracted to `.m4a`, and the video is not kept.
- **Drag and drop, the Import button, Finder "Open With", and the iPhone folder** all go through the same importer.

## Storage, search and Ask

- **SQLite** (the system library) in one file, `Library.sqlite`, with audio next to it in `Audio/`. Full-text search uses **FTS5** with the Porter stemmer.
- **Local embeddings.** Apple's on-device `NLEmbedding` sentence vectors are blended with a hashed bag-of-words vector. There's no extra model to download, it works offline, and it is fast enough for thousands of meetings using a plain cosine scan.
- **Ranking.** BM25 (keyword) and cosine similarity (meaning) are fused with reciprocal-rank fusion, with a boost for exact phrase matches.
- **Ask answers only from your meetings.** It retrieves matching passages and builds the answer from transcript sentences. Every claim carries a citation (meeting name and timestamp) that opens and plays that moment. If no passage shares the question's subject or is close in meaning, it says "I couldn't find that in your meetings." instead of guessing.
- **With a Claude API key,** Claude writes the answer from the retrieved excerpts only and must cite them. Any claim without a valid citation is dropped before it is shown.
- **"What did we decide…" is answered by the decision.** When a question asks about a decision and some matching sentences read as decisions ("we decided", "let's go with", "agreed"), Ask answers from those only. An opinion from the discussion around a decision never outranks the decision itself.

## Summaries, decisions and action items

- **Local by default.** An extractive summary, key points, decisions and action items (owner and due date when spoken, such as "by Friday" or "next Tuesday") are computed on the Mac.
- **Optional Claude** (`claude-opus-5-5`) when you add an API key in Settings. The app calls the Messages API over HTTPS with a JSON-schema structured output, because there is no official Swift SDK. **Only transcript text is sent, never audio.** The key is stored in the macOS Keychain. Without a key, or if a call fails, the local result is used and the app says which one you're seeing.
- **Exports.** Action items go to **Apple Reminders** (EventKit, default list, with a note pointing back to the meeting and timestamp). The **Markdown note** contains the summary, decisions, action items and the full transcript.

## iPhone companion

- **Transfer through iCloud Drive without an iCloud container.** A CloudKit or ubiquity container needs extra provisioning and App Store Connect setup. Instead, the iPhone app saves each finished recording into a folder you pick once in the Files picker (**iCloud Drive › Meeting Memory**), remembered with a security-scoped bookmark. The Mac app watches `~/Library/Mobile Documents/com~apple~CloudDocs/Meeting Memory`, downloads iCloud placeholders, waits until the file stops growing, imports it, and moves it to `Meeting Memory/Imported on Mac`.
- **Recorder.** AVAudioRecorder writes AAC (44.1 kHz, mono, 64 kbps, about 30 MB an hour). Recording continues while the phone is locked (background audio). A phone call pauses it.
- **Recordings stay on the phone** until you delete them, so nothing is lost if iCloud is slow. Uploads that didn't finish are retried when the app opens.

## Distribution

- **Mac: Developer ID, not sandboxed, notarized DMG.** Reading the iCloud Drive folder directly and capturing system audio are simplest outside the sandbox. Release builds use hardened runtime and a secure timestamp.
- **Apple silicon only** (`ARCHS = arm64`). WhisperKit is built for Apple silicon, and one architecture keeps the app smaller and the build simpler. The website and README say so.
- **Debug builds are signed ad hoc without hardened runtime,** so the hosted unit tests can load into the app.
- **Two release scripts.** `Scripts/release-mac.sh` archives the Mac app, checks the signature, runs the golden-path self-test on the signed Release app, builds and signs the DMG, notarizes it with the App Store Connect API key, staples the ticket and checks it with Gatekeeper (`spctl`). `Scripts/release-ios.sh` archives the iPhone recorder and uploads it to TestFlight with the same key. Neither prints the key.
- **iPhone via the [App Store](https://apps.apple.com/us/app/meeting-memory-recorder/id6845322581)** with TestFlight for beta testing, automatic signing, team DQCG6D4Q9N. The recorder ships a privacy manifest (`PrivacyInfo.xcprivacy`: no tracking, no data collected, UserDefaults for its own settings), which App Store Connect requires. It also declares that it uses no non-exempt encryption, so builds don't stop at the export-compliance question.
- **Bundle IDs:** `com.brownsunited.meetingmemory` (Mac) and `com.brownsunited.meetingmemory.ios` (iPhone).
- **App Store name: Meeting Memory Recorder.** "Meeting Memory" was already taken on the App Store. The listing lives in `AppStore/listing.json`: Productivity (with Business second), free, every age-rating answer "none", and "Data Not Collected" for App Privacy. The support link is the Shovel Town Tech contact page, and the privacy policy is `docs/privacy.html` on the website.
- **Every App Store country except mainland China.** Apps there need a government (ICP) filing number.
- **App Store screenshots come from a UI test.** `AppStoreScreenshotTests` (opt-in) records, pauses and stops in the 6.9-inch iPhone Simulator, and `Scripts/appstore-screenshots.sh` saves the frames to `AppStore/screenshots/6.9`. They show the real app at Apple's required size.
- **Open-source licences ship with the Mac app.** `Acknowledgements.txt` (WhisperKit and SpeakerKit under the MIT License, and code derived from swift-transformers under the Apache License 2.0) is bundled, and the About window shows it. It uses the system label colour so it is readable in dark mode. Build 1 predates this file. Its release and the website link to the licences separately. Build 2 includes them in the app. The iPhone recorder contains no third-party code.
- **Free direct download.** The Mac app and iPhone recorder are free. The source is public, with all rights reserved by Shovel Town Tech. Third-party components keep their own licences.
- **Download from GitHub Releases, website from GitHub Pages.** The DMG and its SHA-256 checksum are attached to the `v1.0.0` release, and Pages serves the site from `/docs`.

## Testing

- **The Mac UI test (XCUITest) is compiled but not run on a Mac someone is using.** It takes over the mouse and keyboard, so it lives in its own scheme, `MeetingMemoryUITests`, for a dedicated test Mac or CI runner. The same golden path is covered in the background in three ways:
  - `MeetingMemoryTests/GoldenPathTests` runs inside the app process and drives the same model the buttons call.
  - The app's `--self-test` mode is run against the signed Release build.
  - Kit unit tests cover parsing, ranking, Ask, action items and the summary fallback.
- **The iPhone UI test runs in the Simulator** (record → pause → resume → stop → sent), which doesn't touch the Mac's mouse or keyboard. With `-uiTesting`, the app swaps the microphone for a generated tone and uses a temporary folder.
- **Hosted tests and `--self-test` run headless.** The app becomes an accessory app, hides its window and never takes focus. Each run gets a throwaway library in the temporary folder. They share the downloaded speech models so those download only once.
- **Screenshots** for the README and website are rendered from the real views, off screen and inside the app process (`ScreenshotTests`, opt-in), after the app has processed the sample meeting. Nothing captures the screen. The iPhone screenshots come from the Simulator.

## Sample meeting

- **A made-up meeting about a made-up app.** `Scripts/make-sample-meeting.py` has three voices read a 19-line script about launching a fictional recipe app, and writes `Fixtures/SampleMeeting.m4a` (129.5 seconds) and the script with timings (`SampleMeeting.json`). The topic is fictional so the sample never makes claims about Meeting Memory itself. The tests check the transcript, speakers, decisions, action items and Ask answers against this script.
- **Voices from CMU Flite.** Flite's built-in CMU ARCTIC voices (`rms`, `awb` and `slt`) are free software that may be redistributed, including commercially, so the sample can live in a public repository (`Fixtures/README.md` has the notice). macOS system voices were used at first, but Apple licenses them for personal, non-commercial use only. Flite read "FAQ" as a word that Whisper heard as "fact", so the script spells it out for the voice while the written line keeps "FAQ".
- **The sample audio is not in Release builds.** The Release configuration leaves `SampleMeeting.m4a` out (`EXCLUDED_SOURCE_FILE_NAMES`), so the "Add Sample Meeting" buttons don't appear there. To run the self-test on a Release build, point it at the file: `--self-test --sample Fixtures/SampleMeeting.m4a`.

## Website

- **A static page in `/docs`** for GitHub Pages: plain HTML and CSS with a few lines of script. Nothing is built or bundled.
- **No third-party requests.** The fonts (Hanken Grotesk, Newsreader and IBM Plex Mono, all SIL Open Font License) are served from `docs/assets/fonts`. There are no analytics, trackers or CDNs, which suits a page whose point is privacy.
- **Only real facts.** It has no testimonials, user counts or invented figures. The chart is drawn from the sample meeting's own audio, and the speaker turns and moments are what the app found in it.
- **A privacy policy page,** `docs/privacy.html`, covers both apps. The App Store listing links to it.
- **Font licences sit next to the fonts** (`docs/assets/fonts/OFL-*.txt`), as the SIL Open Font License asks.

## Keyboard

- **Play/pause is ⌥⌘P, not Space,** so typing in search or Ask never toggles playback. ⌘← and ⌘→ skip back and forward, ⇧⌘R starts or stops recording, ⇧⌘P pauses, ⌘I imports and ⌘K opens Ask.
