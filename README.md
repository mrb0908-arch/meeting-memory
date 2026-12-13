# Meeting Memory

Meeting Memory records, transcribes and searches your meetings on your Mac. None of it leaves your Mac.

It is a Mac app (macOS 14 or later, Apple silicon) and an iPhone recorder (iOS 17 or later). This is version 1.0.0.

[Download for Mac](https://github.com/mrb0908-arch/meeting-memory/releases/download/v1.0.0/Meeting-Memory-1.0.0.dmg) · [Open-source licenses](https://github.com/mrb0908-arch/meeting-memory/releases/download/v1.0.0/Acknowledgements.txt) · [Get the iPhone recorder](https://apps.apple.com/us/app/meeting-memory-recorder/id6845322581) · [Privacy policy](https://mrb0908-arch.github.io/meeting-memory/privacy.html)

Both apps are free. Open the disk image and drag Meeting Memory to Applications. To transcribe iPhone recordings, choose the Meeting Memory folder in iCloud Drive on your iPhone and open Meeting Memory on your Mac.

<img src="docs/assets/screens/hero-ask.webp" width="760" alt="The Mac app. On the left, Ask answers two questions with quotes and links to the second each was said. On the right, the meeting's transcript with three named speakers.">

## What it does

**Mac**

- Records your microphone and the call's sound (system audio) together. A menu bar item shows that it's recording. You can pause and resume. The recording is saved as it goes, so a crash loses at most a moment.
- Imports audio and video files by drag and drop: m4a, mp3, wav, mp4, mov and a few more.
- Transcribes on the Mac with [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift), with a time for every word. The speech model downloads once, on first run, with a progress bar.
- Tells the speakers apart (SpeakerKit, part of the same package). You can rename them. Once you give a voice the same name in two meetings, it's named for you in new meetings.
- Writes a summary, the decisions, and action items with owner and due date. This runs on the Mac. If you add your own Claude API key, Claude writes them from the transcript text instead.
- Sends action items to Reminders. Exports a meeting as a Markdown note.
- Searches every meeting by keyword and by meaning (SQLite full-text search plus on-device embeddings).
- **Ask** answers questions from your meetings only. Every answer names the meeting and the second it was said; click the citation to hear it. If the answer isn't in your meetings, it says so.
- Filters the library by date, or shows only meetings with open action items. The player follows along in the transcript. Light and dark mode.

**iPhone**

- One screen: record, pause, stop, a timer and a level meter.
- A list of your recordings.
- Each finished recording is copied to **iCloud Drive › Meeting Memory**. The Mac watches that folder and imports it.

## Screenshots

| Transcript and speakers | Action items | Search |
| --- | --- | --- |
| <img src="docs/assets/screens/stack-transcript.webp" width="300" alt="A meeting open in Meeting Memory: speakers Alex, Jordan and Priya, each transcript line with its time, and the summary beside it"> | <img src="docs/assets/screens/stack-actions.webp" width="300" alt="The Action Items view: tasks from the meeting with owners and due dates"> | <img src="docs/assets/screens/stack-search.webp" width="300" alt="Search results for launch, each a transcript line with its speaker and time, the word highlighted"> |

| iPhone: recording | iPhone: recordings |
| --- | --- |
| <img src="docs/assets/screens/iphone-recording.webp" width="220" alt="The iPhone recorder fourteen seconds into a recording, with pause and stop buttons and a level meter"> | <img src="docs/assets/screens/iphone-list.webp" width="220" alt="The iPhone recorder's list of recordings, each marked as sent to your Mac"> |

The Mac screenshots are rendered from the app's real views by `ScreenshotTests`, after it has processed the sample meeting. The iPhone ones come from the Simulator.

## Privacy

- Recordings, transcripts, voice profiles and the search index stay on your Mac.
- iPhone recordings go to your Mac through your own iCloud Drive.
- The only download is the speech models, once. After that, transcription works offline.
- One setting sends text out, and it is off until you turn it on: with your own Claude API key, transcript text (never audio) goes to Anthropic for summaries and answers. The key is kept in the macOS Keychain.

There is no account, no server, no analytics and no tracking. The website in `docs/` loads nothing from other sites. The full privacy policy is `docs/privacy.html`.

## Build

You need Xcode 27.2 or later. [XcodeGen](https://github.com/yonaskolb/XcodeGen) is only needed when you add or remove files.

```sh
open MeetingMemory.xcworkspace
```

| Scheme | What it builds |
| --- | --- |
| `MeetingMemory` | The Mac app, with its unit and golden-path tests |
| `MeetingMemoryRecorder` | The iPhone recorder, with its unit and UI tests |
| `MeetingMemoryUITests` | The Mac UI test (see below) |

`project.yml` is the source of truth for the Xcode project. After adding or removing files, run `xcodegen generate`. The generated project is committed, so the workspace opens without XcodeGen.

Everything that isn't UI or hardware lives in the Swift package `Packages/MeetingMemoryKit`: storage, transcript parsing, search, Ask, summaries, action items, voice memory and Markdown export. Both apps use it.

## Test

```sh
# Core library: parsing, search ranking, Ask, action items, summary fallback
swift test --package-path Packages/MeetingMemoryKit

# Mac: hosted unit tests and the golden path (import, transcribe, speakers,
# summary, search, Ask) on the two-minute sample meeting
xcodebuild -workspace MeetingMemory.xcworkspace -scheme MeetingMemory \
  -destination 'platform=macOS,arch=arm64' test

# iPhone: unit tests and the UI test (record, pause, resume, stop, sent) in the Simulator.
# Use the name of any iPhone simulator you have.
xcodebuild -workspace MeetingMemory.xcworkspace -scheme MeetingMemoryRecorder \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
```

The first Mac test run downloads the speech models (about 630 MB).

The Mac tests run in the background. The app hides its window and never takes focus. The Mac UI test (`MeetingMemoryUITests`) does take over the mouse and keyboard, so run it on a spare Mac or a CI runner, not while you are working.

To render the screenshots again:

```sh
TEST_RUNNER_MM_SCREENSHOTS="$PWD/build/screens" xcodebuild -workspace MeetingMemory.xcworkspace \
  -scheme MeetingMemory -destination 'platform=macOS,arch=arm64' test \
  -only-testing:MeetingMemoryTests/ScreenshotTests
```

The app can also check itself. This runs the golden path on a built app, with no window, and writes a report:

```sh
"Meeting Memory.app/Contents/MacOS/Meeting Memory" --self-test \
  --sample Fixtures/SampleMeeting.m4a --self-test-report self-test.json
```

## Release

```sh
Scripts/release-mac.sh   # archive, self-test, DMG, sign, notarize, staple
Scripts/release-ios.sh   # archive the iPhone recorder and upload it to TestFlight
Scripts/appstore-screenshots.sh   # App Store screenshots of the iPhone recorder (6.9-inch)
```

The first two use an App Store Connect API key. They look for `~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8` and the issuer ID in `~/.config/team/asc/issuer.txt`. You can set `ASC_KEY_PATH`, `ASC_KEY_ID` and `ASC_ISSUER_ID` instead. `SKIP_NOTARIZE=1` skips notarization, and `SKIP_UPLOAD=1` skips the TestFlight upload. The DMG lands in `build/release/`.

The Mac app is signed with Developer ID, uses the hardened runtime, and is notarized. It isn't sandboxed, so that it can capture system audio and read the iCloud Drive folder.

The iPhone recorder's App Store listing (name, description, keywords, category, age rating, privacy answers) is kept in `AppStore/listing.json`, with its screenshots beside it. Its App Store name is **Meeting Memory Recorder**.

## Sample meeting

`Fixtures/SampleMeeting.m4a` is a two-minute meeting about a made-up recipe app. Three synthetic voices from [CMU Flite](http://www.festvox.org/flite/) read the script in `Scripts/make-sample-meeting.py`, and `Fixtures/SampleMeeting.json` has the time of each line. The tests and the self-test use it. Flite and its voices are free software that may be redistributed, including commercially; see `Fixtures/README.md`. To make the file again:

```sh
brew install flite
python3 -I Scripts/make-sample-meeting.py
```

## More

- `DECISIONS.md`: the choices made during the build, and why.
- `docs/`: the website and the privacy policy.
- `MeetingMemoryMac/Resources/Acknowledgements.txt`: the open-source licences for the code inside the Mac app. It is also attached to the release. The website's font licences are in `docs/assets/fonts/`.

© 2026 Shovel Town Tech. All rights reserved.
