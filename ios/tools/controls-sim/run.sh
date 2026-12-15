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
    -I "$SRC" "$HERE/main.m" "$SRC/VesperControlsLayout.m" "$SRC/VesperControlsEditor.m" "$SRC/VesperHorizonControls.m" \
    -framework UIKit -framework QuartzCore -framework CoreGraphics -framework Foundation \
    -o "$APP/ControlsSim"
cat > "$APP/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>ControlsSim</string>
  <key>CFBundleName</key><string>ControlsSim</string>
  <key>CFBundlePackageType</key><string>APPL</string>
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

for state in default default-selected default-drag default-palette default-gestures-off custom custom-selected custom-keys play-default play-custom play-menu play-menu-editor; do
    SIMCTL_CHILD_VCE_STATE=$state xcrun simctl launch --terminate-running-process "$DEVICE" "$ID" > /dev/null
    sleep 4
    xcrun simctl io "$DEVICE" screenshot "$OUT/shots/$state.png" > /dev/null 2>&1
    sips -r 270 "$OUT/shots/$state.png" > /dev/null # the screen is saved upright for a phone: turn it to landscape
    xcrun simctl terminate "$DEVICE" "$ID" || true
done
ls "$OUT/shots"
grep -q "^ALL PASSED" "$OUT/checks.txt"
