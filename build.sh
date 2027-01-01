#!/bin/bash
# Builds build/Transcriber.app
set -euo pipefail
cd "$(dirname "$0")"

swift build --scratch-path .build/app -c release --product Transcriber
APP=build/Transcriber.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BIN="$(swift build --scratch-path .build/app -c release --show-bin-path)"
cp "$BIN/Transcriber" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
for bundle in "$BIN"/*.bundle; do
    [ -d "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
codesign --force --sign - "$APP"
echo "Built $APP"
