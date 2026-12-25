#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
target="$HOME/Applications/Сводка HomeHub.app"
mkdir -p "$HOME/Applications"
if [[ -e "$target" ]]; then
  echo "Приложение уже существует. Сохраните прежнюю копию перед установкой."
  exit 1
fi
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
app="$temp/Сводка HomeHub.app"
mkdir -p "$app/Contents/MacOS"
swiftc ../../macos/Sources/HomeHubCore/*.swift main.swift -o "$app/Contents/MacOS/HomeHubVoice"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Сводка HomeHub</string>
  <key>CFBundleIdentifier</key><string>ru.homehub.voice.local</string>
  <key>CFBundleExecutable</key><string>HomeHubVoice</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
mv "$app" "$target"
open -Ra "$target"
