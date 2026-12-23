#!/bin/bash
# Builds the app and takes the manual's screenshots with invented chats. macOS only.
set -euo pipefail

PROJECT_DIR=$(cd -- "$(dirname -- "$0")/../.." && pwd)
WORK_DIR=$(mktemp -d)
OUTPUT_DIR=${1:-"$WORK_DIR/output"}
mkdir -p "$OUTPUT_DIR"

"$PROJECT_DIR/scripts/build_app.sh"
swiftc -o "$WORK_DIR/capture" "$PROJECT_DIR/docs/screenshots/capture.swift"
python3 "$PROJECT_DIR/docs/screenshots/demo_archive.py" "$WORK_DIR/demo"

# The updater only runs outside .build. A lower version makes it offer the current release.
APP="$WORK_DIR/WhatsApp-Archiv.app"
start() {
    "$APP/Contents/MacOS/whatsapp-archive" -archiveStoragePath "$WORK_DIR/demo" -preferredLanguage de \
        -AppleLanguages '(de)' -AppleLocale de_DE -ApplePersistenceIgnoreState YES "$@" &
    APP_PID=$!
}

STATUS=0
ditto "$PROJECT_DIR/.build/WhatsAppArchive.app" "$APP"
start -checkForUpdatesAtLaunch NO
"$WORK_DIR/capture" "$APP_PID" "$OUTPUT_DIR" main || STATUS=1
kill "$APP_PID" || true
wait "$APP_PID" 2>/dev/null || true

plutil -replace CFBundleShortVersionString -string 1.1.0 "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
start
"$WORK_DIR/capture" "$APP_PID" "$OUTPUT_DIR" update || STATUS=1
kill "$APP_PID" || true
exit $STATUS
