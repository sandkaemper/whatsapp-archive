#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP_SOURCE="$PROJECT_DIR/.build/WhatsAppArchive.app"
APP_DEST="$HOME/Applications/WhatsApp-Archiv.app"
SUPPORT_DIR="$HOME/Library/Application Support/WhatsAppArchive"

cd "$PROJECT_DIR"
"$PROJECT_DIR/scripts/build_app.sh"

mkdir -p "$HOME/Applications" "$SUPPORT_DIR"
cp "$PROJECT_DIR/requirements.txt" "$SUPPORT_DIR/requirements.txt"
for script in extract_chat_database.py import_chat_archive.py whatsapp_metadata.py backup_archive.py restore_archive.py macos_keychain.py; do
    cp "$PROJECT_DIR/$script" "$SUPPORT_DIR/$script"
done

if [ ! -x "$SUPPORT_DIR/.venv/bin/python" ]; then
    python3 -m venv "$SUPPORT_DIR/.venv"
fi
"$SUPPORT_DIR/.venv/bin/python" -m pip install --disable-pip-version-check -r "$SUPPORT_DIR/requirements.txt"

rm -rf "$APP_DEST"
ditto "$APP_SOURCE" "$APP_DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_DEST" || true
open "$APP_DEST"
printf 'Installiert und gestartet: %s\n' "$APP_DEST"
