#!/bin/bash
# Builds the app file for AltStore and Sideloadly: build/package/CFDash.ipa and the AltStore source next to it.
# These tools sign the app again with the Apple ID of each rider, so no team or certificate is needed here.
set -euo pipefail
cd "$(dirname "$0")/.."
ID=net.cfdash.app   # never change: installed apps only get updates under the same ID
OUT=build/package; rm -rf "$OUT"; mkdir -p "$OUT/Payload"
xcodegen generate
if ! xcodebuild -project CFDash.xcodeproj -scheme CFDash -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath build/dd-package CFDASH_BUNDLE_ID=$ID CFDASH_BIKE_NAME=CFMOTO CFDASH_APP_ENTITLEMENTS=App.entitlements DEVELOPMENT_TEAM= \
  CODE_SIGNING_ALLOWED=NO build > build/package.log 2>&1; then
  grep -E "error:|FAILED" build/package.log | sort -u | head -40; exit 1
fi
APP="$OUT/Payload/CFDash.app"
cp -R build/dd-package/Build/Products/Release-iphoneos/CFDash.app "$APP"
# The signature has no certificate. It only carries the entitlements, AltStore and Sideloadly read them from here.
sed "s/\$(CFDASH_BUNDLE_ID)/$ID/" App.entitlements > "$OUT/e.plist"
for b in "$APP"/PlugIns/*.appex "$APP"; do codesign -f -s - --entitlements "$OUT/e.plist" --generate-entitlement-der "$b"; done

# Checks
codesign --verify --deep --strict "$APP"
get() { /usr/libexec/PlistBuddy -c "Print $2" "$1/Info.plist"; }
for b in "$APP" "$APP/PlugIns/CFDashCast.appex" "$APP/PlugIns/CFDashShare.appex"; do
  [ "$(get "$b" CFDashGroup)" = "group.$ID" ] || { echo "wrong group in $b"; exit 1; }
  codesign -d --entitlements - --xml "$b" 2>/dev/null | grep -q "group.$ID" || { echo "no entitlements in $b"; exit 1; }
  lipo -archs "$b/$(get "$b" CFBundleExecutable)" | grep -q arm64
  echo "$(get "$b" CFBundleIdentifier) $(get "$b" CFBundleShortVersionString) ($(get "$b" CFBundleVersion))"
done
[ "$(get "$APP" CFBundleIdentifier)" = $ID ]
[ ! -e "$APP/embedded.mobileprovision" ]

(cd "$OUT" && zip -qry CFDash.ipa Payload)
python3 tools/altstore.py "$APP/Info.plist" "$OUT/CFDash.ipa" > "$OUT/altstore.json"
rm -rf "$OUT/Payload" "$OUT/e.plist"
ls -l "$OUT"; cat "$OUT/altstore.json"
