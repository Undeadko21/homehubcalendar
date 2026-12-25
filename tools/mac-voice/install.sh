#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
name="Сводка HomeHub"
identifier=ru.homehub.voice.local
executable=HomeHubVoice
sources=(main.swift)
if [[ ${1:-} == agenda ]]; then
  name="Расписание HomeHub"
  identifier=ru.homehub.agenda.local
  executable=HomeHubAgenda
  sources=(agenda/Schedule.swift agenda/main.swift)
fi
target="$HOME/Applications/$name.app"
mkdir -p "$HOME/Applications"
if [[ -e "$target" ]]; then
  echo "Приложение уже существует. Сохраните прежнюю копию перед установкой."
  exit 1
fi
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
app="$temp/$name.app"
mkdir -p "$app/Contents/MacOS"
swiftc ../../macos/Sources/HomeHubCore/*.swift "${sources[@]}" -o "$app/Contents/MacOS/$executable"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>$identifier</string>
  <key>CFBundleExecutable</key><string>$executable</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
mv "$app" "$target"
open -Ra "$target"
