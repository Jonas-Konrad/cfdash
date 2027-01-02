#!/bin/bash
# Builds the app for the simulator, takes screenshots and lets it send pictures to a simulated CFMOTO display on a simulated ride.
# Needs a Mac with Xcode and xcodegen. Results are in build/result.
# "tools/simtest.sh web" only makes the sharp pictures for the website and leaves the tests out.
set -euo pipefail
cd "$(dirname "$0")/.."
WEB=; [ "${1:-}" = web ] && WEB=1
OUT=build/result${WEB:+-web}; mkdir -p "$OUT"
python3 tools/check_strings.py
swiftc -swift-version 5 -o build/logic Core/*.swift Shared/*.swift tests/main.swift && build/logic | tail -3
xcodegen generate
if ! xcodebuild -project CFDash.xcodeproj -scheme CFDash -configuration Release -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build > build/xcodebuild.log 2>&1; then
  grep -E "error:|warning: unre|FAILED" build/xcodebuild.log | sort -u | head -80; exit 1
fi
grep -E "warning:" build/xcodebuild.log | sort -u | head -30 || true
APP=build/dd/Build/Products/Release-iphonesimulator/CFDash.app
ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for v in json.load(sys.stdin)["devices"].values() for d in v if d["name"].startswith("iPhone")))')
xcrun simctl bootstatus "$UDID" -b
xcrun simctl uninstall "$UDID" "$ID" || true
xcrun simctl install "$UDID" "$APP"
xcrun simctl privacy "$UDID" grant location "$ID"
xcrun simctl location "$UDID" set 46.5506,11.8735
xcrun simctl status_bar "$UDID" override --batteryState discharging --batteryLevel 100 --cellularBars 4 || true
EN=(-AppleLanguages "(en)" -AppleLocale en_IE -country IT -demo YES)
DE=(-AppleLanguages "(de)" -AppleLocale de_DE -country DE -demo YES)
GB=(-AppleLanguages "(en)" -AppleLocale en_GB -country GB -demo YES)
DATA=$(xcrun simctl get_app_container "$UDID" "$ID" data)/Documents

# Every page of the display as an image: English in Italy, German, and in the UK with miles.
pages() {
  local n=$1; shift
  rm -f "${DATA:?}/done"
  xcrun simctl launch --terminate-running-process --stderr="$PWD/$OUT/app-$n.err" "$UDID" "$ID" "$@" -shots YES
  for _ in $(seq 90); do [ -f "$DATA/done" ] && break; sleep 1; done
  [ -f "$DATA/done" ] || { echo "no display images for $n"; exit 1; }
  for f in "$DATA"/*.jpg; do cp "$f" "$OUT/display-$n-$(basename "$f")"; done
}
if [ -n "$WEB" ]; then
  xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiBars 3 || true
  pages en "${EN[@]}" -detail 3; pages gb "${GB[@]}" -detail 3
  web() { local n=$1; shift; xcrun simctl launch --terminate-running-process "$UDID" "$ID" "${EN[@]}" "$@"; sleep "${WAIT:-12}"; xcrun simctl io "$UDID" screenshot "$OUT/app-$n.png"; }
  for v in start route ride pass; do web $v -view $v; done
  web bends -view ride-large -bendReport YES
  WAIT=75 web plan -view plan
  WAIT=100 web loop -view loop -half YES
  ls -l "$OUT"; exit 0
fi
pages en "${EN[@]}"; pages de "${DE[@]}"; pages gb "${GB[@]}"

shot() { local n=$1; shift; xcrun simctl launch --terminate-running-process "$UDID" "$ID" "$@"; sleep "${WAIT:-10}"; xcrun simctl io "$UDID" screenshot "$OUT/app-$n.png"; }
for v in small start large route route-large ride ride-large music pass search settings follow; do shot $v "${EN[@]}" -view $v; done
shot bends "${EN[@]}" -view ride-large -bendReport YES
for v in large route-large pass; do shot bottom-$v "${EN[@]}" -view $v -bottom YES; done
WAIT=60 shot plan "${EN[@]}" -view plan
WAIT=60 shot plan-map "${DE[@]}" -view plan -half YES
WAIT=90 shot loop "${DE[@]}" -view loop
shot loop-wishes "${EN[@]}" -view loop -wishes YES
shot fuel "${EN[@]}" -find "Fuel station"
for v in start route-large ride pass settings; do shot de-$v "${DE[@]}" -view $v; done
for v in route-large ride pass; do shot gb-$v "${GB[@]}" -view $v; done
# A tour as a video, so the transitions can be seen.
xcrun simctl launch --terminate-running-process "$UDID" "$ID" "${EN[@]}" -view tour; sleep 4
xcrun simctl io "$UDID" recordVideo --codec h264 --force "$OUT/tour.mov" & REC=$!
sleep 26; kill -INT $REC; wait $REC || true
xcrun simctl ui "$UDID" appearance dark
shot dark "${EN[@]}" -view start
shot dark-route "${EN[@]}" -view route-large
shot camera-app "${EN[@]}" -show warner
xcrun simctl ui "$UDID" content_size accessibility-large
shot text-large "${EN[@]}" -view large
shot text-route "${EN[@]}" -view route-large
xcrun simctl ui "$UDID" content_size large; xcrun simctl ui "$UDID" appearance light

python3 tools/fakedash/fakedash.py --scenario cfdl16 --seconds 45 --strict --bind 127.0.0.1 \
  --out-h264 "$OUT/display.h264" --summary-json "$OUT/result.json" --max-runtime 150 & DASH=$!
sleep 1
xcrun simctl launch --terminate-running-process --stderr="$PWD/$OUT/link.err" "$UDID" "$ID" "${EN[@]}" -fakedash 127.0.0.1
sleep 12
xcrun simctl io "$UDID" screenshot "$OUT/app-connected.png"
# Background test: bring another app to the front, wait 20 s, return. Does not replace locking a real iPhone.
xcrun simctl launch "$UDID" com.apple.Preferences; sleep 20; xcrun simctl launch "$UDID" "$ID"
RESULT=0; wait $DASH || RESULT=$?
# Ignition off and on again: the display closes everything and waits for a new call.
python3 tools/fakedash/fakedash.py --scenario reconnect --seconds 8 --strict --bind 127.0.0.1 --max-runtime 120 > "$OUT/reconnect.txt" & DASH=$!
wait $DASH || RESULT=$?
echo "== Reconnect"; tail -4 "$OUT/reconnect.txt"
grep -hE "\[(ROUTE|MAP|DEMO|FRAMES|VIDEO|LOCKTEST|WEATHER|BUTTONS)\]" "$OUT"/app-en.err "$OUT"/link.err | cut -c1-240 | head -60 || true
grep -h "LOCKTEST" "$OUT/link.err" | python3 -c '
import re, sys
m = re.search(r"LOCKTEST\] (\d+) s, (\d+) new", sys.stdin.read())
sys.exit(0 if m and int(m[1]) >= 15 and int(m[2]) >= int(m[1]) * 10 else "background test: too few new frames")' || RESULT=1
xcrun simctl status_bar "$UDID" clear || true
echo "RESULT=$RESULT"
exit $RESULT
