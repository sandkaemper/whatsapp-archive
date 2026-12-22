#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP_DIR="$PROJECT_DIR/.build/WhatsAppArchive.app"
CONTENTS_DIR="$APP_DIR/Contents"

cd "$PROJECT_DIR"
APP_VERSION=$(cat "$PROJECT_DIR/VERSION")
set -- -c release --product whatsapp-archive
if [ "${UNIVERSAL:-0}" = 1 ]; then
    # Requires Xcode; the Command Line Tools can only build for the current architecture.
    set -- "$@" --arch arm64 --arch x86_64
fi
swift build "$@"
BIN_DIR=$(swift build "$@" --show-bin-path)
rm -rf "$APP_DIR"
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"
cp "$BIN_DIR/whatsapp-archive" "$CONTENTS_DIR/MacOS/whatsapp-archive"
iconutil -c icns "$PROJECT_DIR/Resources/AppIcon.iconset" -o "$CONTENTS_DIR/Resources/AppIcon.icns"
cp -R "$PROJECT_DIR/Resources/en.lproj" "$CONTENTS_DIR/Resources/en.lproj"
# The updater takes the helper scripts of the new version from here.
mkdir -p "$CONTENTS_DIR/Resources/Support"
for script in requirements.txt extract_chat_database.py import_chat_archive.py whatsapp_metadata.py backup_archive.py restore_archive.py macos_keychain.py scripts/apply_update.sh; do
    cp "$PROJECT_DIR/$script" "$CONTENTS_DIR/Resources/Support/"
done
cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>whatsapp-archive</string>
    <key>CFBundleIdentifier</key><string>local.whatsapparchive.viewer</string>
    <key>CFBundleName</key><string>WhatsApp-Archiv</string>
    <key>CFBundleDisplayName</key><string>WhatsApp-Archiv</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleDevelopmentRegion</key><string>de</string>
    <key>CFBundleLocalizations</key><array><string>de</string><string>en</string></array>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>$APP_VERSION</string>
    <key>CFBundleVersion</key><string>$APP_VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
</dict>
</plist>
PLIST
printf 'Created %s\n' "$APP_DIR"
