#!/bin/bash
# Builds the Mac release: archive, launch-gate self-test, DMG, notarization, staple.
#
#   Scripts/release-mac.sh            # everything
#   SKIP_NOTARIZE=1 Scripts/release-mac.sh
#
# Notarization uses an App Store Connect API key. By default it looks for
# ~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8 and the issuer ID in
# ~/.config/team/asc/issuer.txt; override with ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID.
# The key's contents are never printed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml | head -1)"
OUT="$ROOT/build/release"
ARCHIVE="$OUT/MeetingMemory.xcarchive"
APP="$ARCHIVE/Products/Applications/Meeting Memory.app"
DMG="$OUT/Meeting-Memory-$VERSION.dmg"
IDENTITY="Developer ID Application"

step() { printf '\n== %s\n' "$*"; }

mkdir -p "$OUT"

step "Archive Meeting Memory $VERSION (Release)"
rm -rf "$ARCHIVE"
xcodebuild -workspace MeetingMemory.xcworkspace -scheme MeetingMemory -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath build/DerivedData-Release -clonedSourcePackagesDirPath build/SourcePackages \
  -archivePath "$ARCHIVE" archive -quiet

step "Check the signature"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --verbose=2 "$APP" 2>&1 | grep -E "^(Authority|TeamIdentifier|Runtime Version|Timestamp)=" || true
if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q "get-task-allow"; then
  echo "The app carries get-task-allow; notarization would reject it." >&2
  exit 1
fi
if [ -e "$APP/Contents/Resources/SampleMeeting.m4a" ]; then
  echo "The sample meeting is in the release build; it must stay out (system-voice license)." >&2
  exit 1
fi

step "Launch gate: headless golden path on the Release build"
REPORT="$OUT/self-test.json"
"$APP/Contents/MacOS/Meeting Memory" --self-test --sample "$ROOT/Fixtures/SampleMeeting.m4a" --self-test-report "$REPORT"
echo "Self-test report: $REPORT"

step "Build the disk image"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Meeting Memory.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Meeting Memory $VERSION" -srcfolder "$STAGE" -ov -format UDZO -quiet "$DMG"
codesign --sign "$IDENTITY" --timestamp "$DMG"
codesign --verify --verbose=2 "$DMG"

if [ "${SKIP_NOTARIZE:-0}" = "1" ]; then
  echo "Skipping notarization (SKIP_NOTARIZE=1). $DMG is signed but not notarized."
  exit 0
fi

step "Notarize"
KEY_PATH="${ASC_KEY_PATH:-$(ls "$HOME"/.appstoreconnect/private_keys/AuthKey_*.p8 2>/dev/null | head -1)}"
KEY_ID="${ASC_KEY_ID:-$(basename "${KEY_PATH:-x}" .p8 | sed 's/^AuthKey_//')}"
ISSUER="${ASC_ISSUER_ID:-$(cat "$HOME/.config/team/asc/issuer.txt" 2>/dev/null || true)}"
if [ -z "${KEY_PATH:-}" ] || [ ! -f "$KEY_PATH" ] || [ -z "$KEY_ID" ] || [ -z "$ISSUER" ]; then
  echo "No App Store Connect API key found; the DMG is signed but not notarized." >&2
  exit 2
fi
xcrun notarytool submit "$DMG" --key "$KEY_PATH" --key-id "$KEY_ID" --issuer "$ISSUER" --wait --timeout 2h \
  --output-format json > "$OUT/notarization.json"
STATUS="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status",""))' "$OUT/notarization.json")"
echo "Notarization: $STATUS"
if [ "$STATUS" != "Accepted" ]; then
  SUBMISSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "$OUT/notarization.json")"
  xcrun notarytool log "$SUBMISSION" --key "$KEY_PATH" --key-id "$KEY_ID" --issuer "$ISSUER" "$OUT/notarization-log.json" || true
  echo "See $OUT/notarization-log.json" >&2
  exit 3
fi

step "Staple and check"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
(cd "$OUT" && shasum -a 256 "$(basename "$DMG")") | tee "$DMG.sha256"
echo "Done: $DMG"
