#!/usr/bin/env bash
# Собирает «Домашний календарь.app» (универсальный arm64+x86_64) и zip. Запускать на macOS.
set -euo pipefail
cd "$(dirname "$0")"
VER=$(cat version.txt)
BUILD=${GITHUB_RUN_NUMBER:-1}
APP="build/Домашний календарь.app"
rm -rf build
mkdir -p build
sed -e "s/__VERSION__/$VER/g" -e "s/__BUILD__/$BUILD/g" Info.plist.in > build/Info.plist
# Xcode извлекает App Intents из исполняемого файла и регистрирует фразы Siri.
xcodegen generate
xcodebuild -project HomeHubMac.xcodeproj -scheme HomeHubMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$PWD/build/DerivedData" \
  ARCHS="arm64 x86_64" build
mv build/DerivedData/Build/Products/Release/HomeHubMac.app "$APP"
for arch in arm64 x86_64; do
  lipo "$APP/Contents/MacOS/HomeHubMac" -verify_arch "$arch"
done
test -s "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata"
ICONSET=build/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
# Подпись «на месте» (без аккаунта разработчика): приложение запустится после «Открыть» в контекстном меню.
codesign --force --deep --sign - "$APP"
codesign --verify --strict "$APP"
(cd build && ditto -c -k --keepParent "Домашний календарь.app" HomeHub-Calendar.zip)
echo "Готово: macos/build/HomeHub-Calendar.zip"
