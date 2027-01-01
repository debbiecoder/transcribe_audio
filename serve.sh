#!/bin/bash
# Opens the browser UI that mirrors the running Mac app. Usage: ./serve.sh [port]
set -euo pipefail
cd "$(dirname "$0")"

PORT="${1:-8080}"
URL="http://localhost:${PORT}"

if ! curl -fsS "$URL/" >/dev/null 2>&1; then
    APP="build/Transcriber.app"
    if [ ! -x "$APP/Contents/MacOS/Transcriber" ]; then
        ./build.sh
    fi
    open -n "$APP" --args "$PORT"
    for _ in $(seq 1 40); do
        if curl -fsS "$URL/" >/dev/null 2>&1; then break; fi
        sleep 0.25
    done
fi

if ! curl -fsS "$URL/" >/dev/null 2>&1; then
    echo "The Transcriber app did not start its web UI at $URL" >&2
    exit 1
fi
open "$URL"
