#!/bin/bash
# Builds "Claude Desk.app" (release build, icon, Info.plist, ad-hoc signature) and installs it in /Applications.
#   scripts/make-app.sh            build + install
#   scripts/make-app.sh --no-install   build only (into build/)
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
app="build/Claude Desk.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/ClaudeDesk "$app/Contents/MacOS/ClaudeDesk"
# Notifications can only play sounds bundled in the app: copy the Mac alert sounds in.
cp /System/Library/Sounds/*.aiff "$app/Contents/Resources/"
cp prices.json "$app/Contents/Resources/"

# Icon: the app draws it (AppIcon.swift); iconutil turns the sizes into AppIcon.icns.
work=$(mktemp -d)
.build/release/ClaudeDesk --write-icon "$work/icon.png"
mkdir "$work/AppIcon.iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "$work"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Claude Desk</string>
  <key>CFBundleDisplayName</key><string>Claude Desk</string>
  <key>CFBundleIdentifier</key><string>local.claude-desk</string>
  <key>CFBundleExecutable</key><string>ClaudeDesk</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>Claude Desk session link</string>
    <key>CFBundleURLSchemes</key><array><string>claudedesk</string></array>
  </dict></array>
  <key>NSMicrophoneUsageDescription</key><string>Claude Code's voice input records from the microphone in a session.</string>
</dict></plist>
PLIST

# Sign with a lasting identity when there is one: macOS remembers privacy answers (like access to the
# Desktop folder) per signature, and an ad-hoc signature changes on every build, so it would ask again.
# Set SIGN_IDENTITY to pick another certificate; with none found it falls back to ad-hoc.
identity="${SIGN_IDENTITY:-Local Self-Signed}"
if security find-identity -v -p codesigning | grep -q "\"$identity\""; then
  codesign --force --sign "$identity" "$app"
else
  echo "no \"$identity\" certificate: signing ad-hoc (macOS will ask for folder access after each build)"
  codesign --force --sign - "$app"
fi
echo "built $app"

if [ "${1:-}" != "--no-install" ]; then
  rm -rf "/Applications/Claude Desk.app"
  ditto "$app" "/Applications/Claude Desk.app"
  echo "installed /Applications/Claude Desk.app"
fi
