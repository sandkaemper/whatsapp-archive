#!/bin/sh
# Builds the universal app package that the in-app updater downloads.
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VERSION=$(cat "$PROJECT_DIR/VERSION")
PACKAGE_DIR="$PROJECT_DIR/.build/update"
APP_DIR="$PACKAGE_DIR/WhatsApp-Archiv.app"
ZIP_PATH="$PACKAGE_DIR/WhatsApp-Archiv-$VERSION.zip"

UNIVERSAL=1 "$PROJECT_DIR/scripts/build_app.sh"
rm -rf "$PACKAGE_DIR"
mkdir -p "$PACKAGE_DIR"
ditto "$PROJECT_DIR/.build/WhatsAppArchive.app" "$APP_DIR"
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"
printf 'Created %s\n' "$ZIP_PATH"
