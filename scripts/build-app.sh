#!/bin/bash
# Builds dist/GradeLink.app. The same app runs on both Macs.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app=dist/GradeLink.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/gradelink "$app/Contents/MacOS/gradelink"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>digital.smi.gradelink</string>
<key>CFBundleName</key><string>GradeLink</string>
<key>CFBundleExecutable</key><string>gradelink</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>GradeLink sends the picture to the other Mac over the Thunderbolt cable.</string>
</dict></plist>
PLIST
# With a fixed certificate macOS keeps the Screen Recording permission across builds (scripts/make-signing-identity.sh).
keychain="$HOME/Library/Keychains/gradelink-signing.keychain-db"
if [ -z "${CODESIGN_IDENTITY:-}" ] && [ -f "$keychain" ]; then
    security unlock-keychain -p "$(security find-generic-password -s gradelink-signing -w)" "$keychain"
    codesign --force --keychain "$keychain" --sign "GradeLink Local Signing" "$app"
else
    codesign --force --sign "${CODESIGN_IDENTITY:--}" "$app"
fi
echo "$app"
