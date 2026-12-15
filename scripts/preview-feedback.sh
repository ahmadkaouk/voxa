#!/usr/bin/env bash
# Renders the review, the Coach window, practice and the Shortcuts page with synthetic
# fixtures, in light and dark. No microphone, Keychain, network or user history.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/.build/feedback-previews"
# A minimal bundle, so the headline font is found the way the packaged app finds it.
APP_DIR="$BUILD_DIR/FeedbackPreview.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>FeedbackPreview</string>
<key>CFBundleIdentifier</key><string>com.voxa.feedback-preview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
ditto "$ROOT_DIR/Sources/Voxa/Resources/Fonts" "$APP_DIR/Contents/Resources/Fonts"
sources=()
for source in "$ROOT_DIR"/Sources/Voxa/*.swift; do
  case "${source##*/}" in VoxaApp.swift) ;; *) sources+=("$source") ;; esac
done
swiftc -parse-as-library -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$ROOT_DIR/.build/preview-module-cache" \
  "${sources[@]}" "$ROOT_DIR/scripts/preview/FeedbackPreview.swift" -o "$APP_DIR/Contents/MacOS/FeedbackPreview"
"$APP_DIR/Contents/MacOS/FeedbackPreview" "$BUILD_DIR"
