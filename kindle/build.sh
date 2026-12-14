#!/bin/sh
set -eu
cd "$(dirname "$0")"
output_dir="${1:-../dist}"
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT HUP INT TERM
extension="$stage/extensions/homehubcalendar"
mkdir -p "$extension" "$stage/documents"
cp extension/config.xml extension/menu.json extension/start.sh "$extension/"
cp documents/HomeHubCalendar.sh "$stage/documents/"
CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -trimpath -ldflags '-s -w' -o "$extension/homehubcalendar" .
(cd "$stage" && zip -q -r "$output_dir/HomeHubCalendar-Kindle-0.1.0.zip" extensions documents)
