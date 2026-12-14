#!/bin/sh
set -eu
cd "$(dirname "$0")"
exec ./homehubcalendar -connect "$PWD/connect.txt"
