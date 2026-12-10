#!/bin/bash
# Builds Murmur.app into ./build. Usage: ./build.sh [--install | --zip]
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Murmur.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Universal binary: Apple Silicon and Intel.
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 \
    -target $arch-apple-macos26.0 \
    -sdk "$(xcrun --show-sdk-path)" \
    -o "build/Murmur-$arch" \
    Sources/*.swift
done
lipo -create build/Murmur-arm64 build/Murmur-x86_64 -output "$APP/Contents/MacOS/Murmur"
rm build/Murmur-arm64 build/Murmur-x86_64

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.murmur.dictation</string>
  <key>CFBundleName</key><string>Murmur</string>
  <key>CFBundleExecutable</key><string>Murmur</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.1</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Murmur listens while you hold the dictation key.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Murmur turns your speech into text on this Mac.</string>
</dict>
</plist>
PLIST
VERSION=$(cat VERSION)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"

# Pin the designated requirement to the bundle id, so macOS privacy permissions
# (Accessibility, Microphone) survive rebuilds instead of being tied to one build hash.
codesign --force --sign - --identifier local.murmur.dictation \
  -r="designated => identifier \"local.murmur.dictation\"" "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--zip" ]]; then
  rm -f build/Murmur.zip
  ditto -c -k --norsrc --noextattr --noqtn --keepParent "$APP" build/Murmur.zip
  echo "Zipped build/Murmur.zip"
fi

if [[ "${1:-}" == "--install" ]]; then
  pkill -x Murmur || true
  rm -rf /Applications/Murmur.app
  cp -R "$APP" /Applications/
  open /Applications/Murmur.app
  echo "Installed and launched /Applications/Murmur.app"
fi
