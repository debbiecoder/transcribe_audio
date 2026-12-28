#!/bin/bash
# Builds build/Transcriber.app
set -euo pipefail
cd "$(dirname "$0")"

swift build --scratch-path .build/app -c release --product Transcriber
APP=build/Transcriber.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build --scratch-path .build/app -c release --show-bin-path)/Transcriber" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"
echo "Built $APP"
