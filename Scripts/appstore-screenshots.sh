#!/bin/bash
# Captures the iPhone App Store screenshots (6.9-inch, 1320 x 2868) from the real app in the Simulator.
#
#   Scripts/appstore-screenshots.sh [simulator-udid]
#
# Without a UDID it uses a simulator named "Meeting Memory Shots 6.9" (iPhone 17 Pro Max),
# creating it if needed. It runs AppStoreScreenshotTests (a UI test inside the Simulator; it
# doesn't touch the Mac's mouse or keyboard) and writes AppStore/screenshots/6.9/*.png.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

NAME="Meeting Memory Shots 6.9"
UDID="${1:-$(xcrun simctl list devices -j | python3 -c '
import json, sys
name = sys.argv[1]
for devices in json.load(sys.stdin)["devices"].values():
    for d in devices:
        if d["name"] == name and d.get("isAvailable", True):
            print(d["udid"]); raise SystemExit
' "$NAME")}"
if [ -z "$UDID" ]; then
  UDID="$(xcrun simctl create "$NAME" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max)"
fi

RESULT="build/appstore-shots.xcresult"
EXPORT="build/appstore-shots-export"
OUT="AppStore/screenshots/6.9"
rm -rf "$RESULT" "$EXPORT"
mkdir -p "$EXPORT" "$OUT"

TEST_RUNNER_MM_APPSTORE_SHOTS=1 xcodebuild -workspace MeetingMemory.xcworkspace -scheme MeetingMemoryRecorder \
  -destination "id=$UDID" -derivedDataPath build/DerivedData -clonedSourcePackagesDirPath build/SourcePackages \
  -resultBundlePath "$RESULT" -only-testing:MeetingMemoryRecorderUITests/AppStoreScreenshotTests test -quiet

xcrun xcresulttool export attachments --path "$RESULT" --output-path "$EXPORT"
python3 - "$EXPORT" "$OUT" <<'PY'
import json, pathlib, shutil, sys
export, out = map(pathlib.Path, sys.argv[1:3])
for test in json.loads((export / "manifest.json").read_text()):
    for item in test.get("attachments", []):
        name = (item.get("suggestedHumanReadableName") or item["exportedFileName"]).split("_")[0]
        target = out / (name if name.endswith(".png") else f"{name}.png")
        shutil.copy(export / item["exportedFileName"], target)
        print(target)
PY
