#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP_DIR="$PROJECT_DIR/.build/WhatsAppArchive.app"
STAGING_DIR="$PROJECT_DIR/.build/distribution"
VERSION=$(cat "$PROJECT_DIR/VERSION")
DMG_PATH="$PROJECT_DIR/.build/WhatsApp-Archiv-$VERSION.dmg"

: "${DEVELOPER_ID_APPLICATION:?Set DEVELOPER_ID_APPLICATION to the Developer ID Application certificate name or SHA-1.}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to the notarytool keychain profile name.}"

if ! security find-identity -v -p codesigning | grep -F "$DEVELOPER_ID_APPLICATION" | grep -q 'Developer ID Application:'; then
    printf 'No matching Developer ID Application identity: %s\n' "$DEVELOPER_ID_APPLICATION" >&2
    exit 1
fi

cd "$PROJECT_DIR"
./scripts/build_app.sh

codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR/Support"
ditto "$APP_DIR" "$STAGING_DIR/WhatsApp-Archiv.app"
ln -s /Applications "$STAGING_DIR/Applications"
cp "$PROJECT_DIR/docs/benutzerhandbuch.html" "$STAGING_DIR/Benutzerhandbuch.html"
cp -R "$PROJECT_DIR/docs/images" "$STAGING_DIR/images"
cp "$PROJECT_DIR/requirements.txt" "$STAGING_DIR/Support/requirements.txt"
for script in extract_chat_database.py import_chat_archive.py whatsapp_metadata.py backup_archive.py restore_archive.py macos_keychain.py; do
    cp "$PROJECT_DIR/$script" "$STAGING_DIR/Support/$script"
done
cp "$PROJECT_DIR/scripts/distribution_install.command" "$STAGING_DIR/Installieren.command"
chmod +x "$STAGING_DIR/Installieren.command"

rm -f "$DMG_PATH"
hdiutil create -volname "WhatsApp-Archiv $VERSION" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH"
xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"
shasum -a 256 "$DMG_PATH" | tee "$DMG_PATH.sha256"

printf '\nNotarized download ready:\n%s\n' "$DMG_PATH"
printf 'SHA-256 file:\n%s.sha256\n' "$DMG_PATH"
