#!/bin/sh
# Ships inside the app bundle and is started by the previous version during an update.
#   apply_update.sh prepare NEW_APP SUPPORT_DIR
#   apply_update.sh install NEW_APP SUPPORT_DIR INSTALLED_APP PID
set -eu

MODE=$1
NEW_APP=$2
SUPPORT_DIR=$3
SUPPORT_SOURCE="$NEW_APP/Contents/Resources/Support"

if [ "$MODE" = prepare ]; then
    # Runs while the old app is still open, so that a failure can be reported there.
    PYTHON="$SUPPORT_DIR/.venv/bin/python"
    if [ -x "$PYTHON" ] && ! cmp -s "$SUPPORT_SOURCE/requirements.txt" "$SUPPORT_DIR/requirements.txt"; then
        "$PYTHON" -m pip install --disable-pip-version-check -r "$SUPPORT_SOURCE/requirements.txt"
    fi
    exit 0
fi

[ "$MODE" = install ] || exit 2
INSTALLED_APP=$4
APP_PID=$5
PARENT_DIR=$(dirname -- "$INSTALLED_APP")
STAGED_APP="$PARENT_DIR/.WhatsApp-Archiv-update-new.app"
OLD_APP="$PARENT_DIR/.WhatsApp-Archiv-update-old.app"
OLD_SUPPORT="$SUPPORT_DIR/.update-old"

trap '' HUP
mkdir -p "$SUPPORT_DIR"
exec >"$SUPPORT_DIR/update.log" 2>&1
date

WAITED=0
while kill -0 "$APP_PID" 2>/dev/null; do
    if [ "$WAITED" -ge "${UPDATE_WAIT_SECONDS:-60}" ]; then
        echo "App was not closed; update aborted."
        exit 1
    fi
    sleep 1
    WAITED=$((WAITED + 1))
done

copy_support() {
    for file in "$SUPPORT_SOURCE"/*; do
        name=$(basename -- "$file")
        if [ -f "$SUPPORT_DIR/$name" ]; then
            cp -p "$SUPPORT_DIR/$name" "$OLD_SUPPORT/$name" || return 1
        fi
        cp "$file" "$SUPPORT_DIR/$name" || return 1
    done
}

swap() {
    rm -rf "$STAGED_APP" "$OLD_APP" "$OLD_SUPPORT" || return 1
    mkdir "$OLD_SUPPORT" || return 1
    ditto "$NEW_APP" "$STAGED_APP" || return 1
    copy_support || return 1
    mv "$INSTALLED_APP" "$OLD_APP" || return 1
    mv "$STAGED_APP" "$INSTALLED_APP" || return 1
}

if swap; then
    rm -rf "$OLD_APP" "$OLD_SUPPORT" || true
    echo "Update installed."
    open "$INSTALLED_APP"
    exit 0
fi

echo "Update failed; restoring the previous version."
if [ -d "$OLD_APP" ]; then
    rm -rf "$INSTALLED_APP"
    mv "$OLD_APP" "$INSTALLED_APP"
fi
if [ -d "$OLD_SUPPORT" ]; then
    for file in "$OLD_SUPPORT"/*; do
        if [ -f "$file" ]; then cp -p "$file" "$SUPPORT_DIR/"; fi
    done
fi
rm -rf "$STAGED_APP" "$OLD_SUPPORT"
open "$INSTALLED_APP" --args --update-failed
exit 1
