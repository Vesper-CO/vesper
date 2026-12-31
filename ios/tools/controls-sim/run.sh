#!/bin/bash
# The touch controls in the iOS Simulator (main.m): builds the harness from the app's own files,
# runs its checks, then takes a screenshot of each state.
#   run.sh <output folder>   (checks.txt and shots/*.png in it)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../../Natives/vesper"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
APP="$OUT/build/ControlsSim.app"
ID=xyz.playvesper.controls-sim
rm -rf "$OUT/build" "$OUT/shots" && mkdir -p "$APP" "$OUT/shots"

SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -isysroot "$SDK" -fobjc-arc -O1 -g \
    -Wall -Wno-incomplete-implementation -Wno-objc-property-implementation -Wno-objc-protocol-property-synthesis \
    -I "$SRC" "$HERE/main.m" "$SRC/VesperControlsLayout.m" "$SRC/VesperControlsEditor.m" "$SRC/VesperHorizonControls.m" "$SRC/VesperGamepad.m" "$SRC/VesperMouseKeys.m" "$SRC/VesperVoice.m" \
    -framework UIKit -framework GameController -framework AVFoundation -framework QuartzCore -framework CoreGraphics -framework Foundation -lz \
    -o "$APP/ControlsSim"
cat > "$APP/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>ControlsSim</string>
  <key>CFBundleName</key><string>ControlsSim</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSMicrophoneUsageDescription</key><string>Test</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1</string>
  <key>MinimumOSVersion</key><string>17.0</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UIRequiresFullScreen</key><true/>
  <key>UIStatusBarHidden</key><true/>
  <key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationLandscapeRight</string><string>UIInterfaceOrientationLandscapeLeft</string></array>
</dict></plist>
PLIST
codesign -s - --force "$APP" > /dev/null

DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devs = [d for rt, ds in json.load(sys.stdin)["devices"].items() if "iOS" in rt for d in ds if d["name"].startswith("iPhone") and "Pro" in d["name"] and "Max" not in d["name"]]
print(devs[-1]["udid"])')
xcrun simctl boot "$DEVICE" 2> /dev/null || true
xcrun simctl bootstatus "$DEVICE" -b > /dev/null
echo "Simulator: $(xcrun simctl list devices | grep "$DEVICE" | sed 's/^ *//')"
xcrun simctl install "$DEVICE" "$APP"

SIMCTL_CHILD_VCE_STATE=test xcrun simctl launch --console-pty --terminate-running-process "$DEVICE" "$ID" 2>&1 | tee "$OUT/checks.txt" || true

for state in default default-selected default-drag default-palette default-gestures-off custom custom-selected custom-keys shaped-selected play-shaped play-default play-custom play-menu play-menu-shift play-menu-editor play-default-voice play-custom-voice; do
    SIMCTL_CHILD_VCE_STATE=$state xcrun simctl launch --terminate-running-process "$DEVICE" "$ID" > /dev/null
    sleep 4
    xcrun simctl io "$DEVICE" screenshot "$OUT/shots/$state.png" > /dev/null 2>&1
    sips -r 270 "$OUT/shots/$state.png" > /dev/null # the screen is saved upright for a phone: turn it to landscape
    xcrun simctl terminate "$DEVICE" "$ID" || true
done
# Leaving the app and coming back: Settings in front for 8 s, then Vesper's stand-in again. The
# last size the game is sent must be landscape (the stretched picture after coming back).
SIMCTL_CHILD_VCE_STATE=background xcrun simctl launch --terminate-running-process "$DEVICE" "$ID" > /dev/null
sleep 5
xcrun simctl io "$DEVICE" screenshot "$OUT/shots/background-before.png" > /dev/null 2>&1
xcrun simctl launch "$DEVICE" com.apple.Preferences > /dev/null
sleep 8
xcrun simctl launch "$DEVICE" "$ID" > /dev/null
sleep 5
xcrun simctl io "$DEVICE" screenshot "$OUT/shots/background-after.png" > /dev/null 2>&1
sips -r 270 "$OUT/shots/background-before.png" "$OUT/shots/background-after.png" > /dev/null
cp "$(xcrun simctl get_app_container "$DEVICE" "$ID" data)/Documents/sizes.log" "$OUT/sizes.log"
xcrun simctl terminate "$DEVICE" "$ID" || true
python3 - "$OUT/sizes.log" << 'PY' | tee -a "$OUT/checks.txt"
import sys
lines = open(sys.argv[1]).read().splitlines()
print("".join("  " + l + "\n" for l in lines), end="")
sizes = [l for l in lines if " size " in l]
came_back = any("BecomeActive" in l for l in lines[1:]) and any("EnterBackground" in l for l in lines)
def dims(l, key):
    w, h = l.split(key + "=")[1].split()[0].split("x")
    return float(w), float(h)
last = dims(sizes[-1], "new") if sizes else (0, 0)
ok = came_back and last[0] > last[1]
print(("PASS" if ok else "FAIL") + " back from the background: the game's last size is landscape (%gx%g)" % last)
if any(dims(l, "old")[0] < dims(l, "old")[1] for l in sizes):
    print("NOTE winit's old way gave a portrait size at some point")
PY
ls "$OUT/shots"
grep -q "^ALL PASSED" "$OUT/checks.txt" && ! grep -q "^FAIL" "$OUT/checks.txt"
