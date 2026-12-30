#!/bin/bash
# Builds dist/GradeLink.app. The same app runs on both Macs.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app=dist/GradeLink.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/gradelink "$app/Contents/MacOS/gradelink"
icon=.build/AppIcon.icns
if [ ! -f "$icon" ] || [ scripts/make-icon.swift -nt "$icon" ]; then
    set=.build/AppIcon.iconset
    rm -rf "$set"
    mkdir -p "$set"
    swift scripts/make-icon.swift "$set/icon_512x512@2x.png"
    for size in 16 32 128 256 512; do
        sips -z $size $size "$set/icon_512x512@2x.png" --out "$set/icon_${size}x${size}.png" >/dev/null
        [ $size -lt 512 ] && sips -z $((size * 2)) $((size * 2)) "$set/icon_512x512@2x.png" --out "$set/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$set" -o "$icon"
fi
cp "$icon" "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>digital.smi.gradelink</string>
<key>CFBundleName</key><string>GradeLink</string>
<key>CFBundleExecutable</key><string>gradelink</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2.0</string>
<key>CFBundleVersion</key><string>2</string>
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
