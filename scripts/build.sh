#!/bin/bash
# Builds and checks the app. Then moves it to ~/Applications, and starts it on first install or if it was running.
# With --no-install it stops after the checks and leaves build/Earshot.app: delete that when done.
# Needs only the Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/installed-app.sh
if [[ "${1:-}" != --no-install ]]; then check_app; fi
APP=build/Earshot.app
rm -rf "$APP" build/AppIcon.iconset; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos14.2" Sources/*.swift -o "$APP/Contents/MacOS/Earshot"
"$APP/Contents/MacOS/Earshot" --render-app-icon build/AppIcon.iconset
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" build/AppIcon.iconset
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.pislop.earshot</string>
<key>CFBundleName</key><string>Earshot</string>
<key>CFBundleExecutable</key><string>Earshot</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.2</string>
<key>LSUIElement</key><true/>
<key>NSAudioCaptureUsageDescription</key><string>To send the sound of an app to the output you choose.</string>
</dict></plist>
P
# With the certificate of make-certificate.sh, if it is there, macOS takes a new build for the same app. "-" is a signature without one.
ID="$(security find-identity -p codesigning | sed -n 's/^ *[0-9]*) \([0-9A-F]*\) "Earshot Local Signing".*/\1/p' | head -1)"
# The sandbox without any network entitlement: macOS itself keeps the app off the network. --check tries it.
codesign --force --sign "${ID:--}" --entitlements scripts/Earshot.entitlements "$APP"
"$APP/Contents/MacOS/Earshot" --check
[[ "${1:-}" == --no-install ]] && exit 0

stop_app
# macOS gives permissions to whatever meets this requirement: the certificate, or without one this exact build.
# If it changed, the old permissions would look switched on in System Settings and do nothing.
requirement() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/.*designated => //p'; }
if [[ -d "$DEST" && "$(requirement "$DEST")" != "$(requirement "$APP")" ]]; then
  tccutil reset All com.pislop.earshot >/dev/null 2>&1 || true
  echo "The signature is different: macOS will ask for its permissions again."
fi
mkdir -p "$HOME/Applications"
# Moved, not copied: with a second copy in build/, macOS can open that one at login, next to the installed one.
rm -rf "$DEST"; mv "$APP" "$DEST"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
"$LSREGISTER" -f "$DEST"
if [[ $START != no ]]; then open "$DEST"; fi
echo "Installed $DEST"
