#!/bin/bash
# Archives the iPhone recorder and uploads it to App Store Connect for TestFlight.
#
#   Scripts/release-ios.sh            # archive and upload
#   SKIP_UPLOAD=1 Scripts/release-ios.sh
#
# Signing and upload use an App Store Connect API key (same lookup as release-mac.sh).
# The upload needs an app record for com.brownsunited.meetingmemory.ios in App Store Connect.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OUT="$ROOT/build/release"
ARCHIVE="$OUT/MeetingMemoryRecorder.xcarchive"
TEAM="$(sed -n 's/^ *DEVELOPMENT_TEAM: *//p' project.yml | head -1)"
mkdir -p "$OUT"

KEY_PATH="${ASC_KEY_PATH:-$(ls "$HOME"/.appstoreconnect/private_keys/AuthKey_*.p8 2>/dev/null | head -1)}"
KEY_ID="${ASC_KEY_ID:-$(basename "${KEY_PATH:-x}" .p8 | sed 's/^AuthKey_//')}"
ISSUER="${ASC_ISSUER_ID:-$(cat "$HOME/.config/team/asc/issuer.txt" 2>/dev/null || true)}"
AUTH=()
if [ -n "${KEY_PATH:-}" ] && [ -f "$KEY_PATH" ] && [ -n "$KEY_ID" ] && [ -n "$ISSUER" ]; then
  AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER")
fi

printf '\n== Archive the iPhone recorder (Release)\n'
rm -rf "$ARCHIVE"
xcodebuild -workspace MeetingMemory.xcworkspace -scheme MeetingMemoryRecorder -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData-Release-iOS -clonedSourcePackagesDirPath build/SourcePackages \
  -archivePath "$ARCHIVE" "${AUTH[@]}" archive -quiet
echo "Archived: $ARCHIVE"

if [ "${SKIP_UPLOAD:-0}" = "1" ]; then exit 0; fi
if [ ${#AUTH[@]} -eq 0 ]; then
  echo "No App Store Connect API key found; archive made, upload skipped." >&2
  exit 2
fi

printf '\n== Upload to App Store Connect (TestFlight)\n'
PLIST="$OUT/ExportOptions-iOS.plist"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>testFlightInternalTestingOnly</key><false/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$PLIST" -exportPath "$OUT/ios-export" "${AUTH[@]}"
echo "Uploaded. The build appears in TestFlight once App Store Connect finishes processing it."
