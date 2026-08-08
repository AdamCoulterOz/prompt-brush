#!/bin/zsh
# Builds a release binary and wraps it in a minimal .app bundle.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP=build/PromptBrush.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/PromptBrush "$APP/Contents/MacOS/PromptBrush"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>PromptBrush</string>
    <key>CFBundleIdentifier</key><string>dev.adamcoulter.promptbrush</string>
    <key>CFBundleName</key><string>PromptBrush</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "Built $APP — run with: open $APP  (or move it to /Applications)"
