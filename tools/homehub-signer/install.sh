#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
root="$HOME/Library/Application Support/HomeHubSigner"
label=ru.homehub.signer
plist="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
mkdir -p "$root" "$HOME/Library/LaunchAgents"
chmod 700 "$root"
cargo build --locked --release --jobs 4
bin="$root/homehub-signer"
install -m 700 "${CARGO_TARGET_DIR:-target}/release/homehub-signer" "$bin.new"
codesign --force --sign - "$bin.new"
codesign --verify --strict "$bin.new"
if [[ ! -f "$root/phone" ]]; then "$bin.new" bind; fi
if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
fi
mv "$bin.new" "$bin"
# Режим наблюдения до отдельной авторизации.
plutil -create xml1 "$plist.new"
plutil -insert Label -string "$label" "$plist.new"
plutil -insert ProgramArguments -json '[]' "$plist.new"
plutil -insert ProgramArguments.0 -string "$bin" "$plist.new"
plutil -insert ProgramArguments.1 -string auto "$plist.new"
plutil -insert RunAtLoad -bool YES "$plist.new"
plutil -insert StartInterval -integer 21600 "$plist.new"
plutil -insert ProcessType -string Background "$plist.new"
plutil -lint "$plist.new"
mv "$plist.new" "$plist"
launchctl bootstrap "$domain" "$plist"
echo "HomeHub Signer установлен. Проверка при входе и каждые 6 часов."
