#!/bin/bash
set -euo pipefail

SOURCE_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
APP_SOURCE="$SOURCE_DIR/WhatsApp-Archiv.app"
SUPPORT_SOURCE="$SOURCE_DIR/Support"
APP_DEST="$HOME/Applications/WhatsApp-Archiv.app"
SUPPORT_DEST="$HOME/Library/Application Support/WhatsAppArchive"

if [[ ! -d "$APP_SOURCE" || ! -d "$SUPPORT_SOURCE" ]]; then
    echo "App oder Support-Dateien fehlen. Bitte Installieren.command direkt aus dem WhatsApp-Archiv-Disk-Image starten."
    read -r -p "Enter zum Schließen …"
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "Python 3 fehlt. Installiere Python 3 und starte Installieren.command erneut."
    read -r -p "Enter zum Schließen …"
    exit 1
fi

mkdir -p "$HOME/Applications" "$SUPPORT_DEST"
for file in "$SUPPORT_SOURCE"/*; do
    cp "$file" "$SUPPORT_DEST/"
done

if [[ ! -x "$SUPPORT_DEST/.venv/bin/python" ]]; then
    python3 -m venv "$SUPPORT_DEST/.venv"
fi
"$SUPPORT_DEST/.venv/bin/python" -m pip install --disable-pip-version-check -r "$SUPPORT_DEST/requirements.txt"

rm -rf "$APP_DEST"
ditto "$APP_SOURCE" "$APP_DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_DEST" || true
open "$APP_DEST"
echo "WhatsApp-Archiv wurde nach $APP_DEST installiert und gestartet."
read -r -p "Enter zum Schließen …"
