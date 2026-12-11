#!/bin/bash
# Builds a release Hearthbox.app in ./dist, ad-hoc signed (no paid Apple Developer ID, so it is not
# notarized), plus dist/Hearthbox-<version>.zip and dist/Hearthbox-<version>.dmg for GitHub Releases.
#
#   scripts/make-app.sh                 # version 0.4.0 (or $VERSION), build number = git commit count
#   VERSION=0.4.0 scripts/make-app.sh
#   NO_APPLE_INTELLIGENCE=1 scripts/make-app.sh   # compile out Apple Intelligence / face grouping
#                                                 # (for SDKs that lack them, e.g. older CI runners)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.5.0}"
VERSION="${VERSION#v}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

# Command Line Tools alone cannot build the Apple Intelligence parts (no macro plugins): use Xcode if present.
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p 2>/dev/null)" == /Library/Developer/CommandLineTools* ]]; then
  XCODE="$(ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -1 || true)"
  if [[ -n "$XCODE" ]]; then export DEVELOPER_DIR="$XCODE/Contents/Developer"; fi
fi

FLAGS=()
if [[ -n "${NO_APPLE_INTELLIGENCE:-}" ]]; then FLAGS+=(-Xswiftc -DNO_APPLE_INTELLIGENCE); fi
swift build -c release ${FLAGS[@]+"${FLAGS[@]}"}
BIN="$(swift build -c release ${FLAGS[@]+"${FLAGS[@]}"} --show-bin-path)/Hearthbox"

APP=dist/Hearthbox.app
rm -rf "$APP" dist/Organizer.app dist/Hearthbox-*.zip dist/Hearthbox-*.dmg
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Hearthbox"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Hearthbox</string>
  <key>CFBundleDisplayName</key><string>Hearthbox</string>
  <key>CFBundleIdentifier</key><string>com.rprasath.hearthbox</string>
  <key>CFBundleExecutable</key><string>Hearthbox</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPhotoLibraryUsageDescription</key><string>Hearthbox shows your Photos library next to your folders and finds folder copies of photos that are already in it. It only reads: the library is never changed and nothing is downloaded from iCloud.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Hearthbox adds a reminder when you choose Add to Reminders for an expiry, renewal or due date.</string>
  <key>NSRemindersUsageDescription</key><string>Hearthbox adds a reminder when you choose Add to Reminders for an expiry, renewal or due date.</string>
  <key>NSAppleEventsUsageDescription</key><string>Hearthbox asks Photos to show an item when you choose Open in Photos.</string>
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Sort with Hearthbox</string></dict>
      <key>NSMessage</key><string>sortWithHearthbox</string>
      <key>NSPortName</key><string>Hearthbox</string>
      <key>NSRequiredContext</key><dict/>
      <key>NSSendFileTypes</key>
      <array><string>public.image</string><string>public.movie</string><string>public.content</string><string>public.folder</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Photos, videos, documents and folders</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array><string>public.image</string><string>public.movie</string><string>public.content</string><string>public.folder</string></array>
    </dict>
  </array>
  <key>NSHumanReadableCopyright</key><string>Open source · github.com/rprasath/hearthbox</string>
</dict></plist>
PLIST

# Ad-hoc signature (no Developer ID), hardened runtime off: macOS asks once on first open.
codesign --force --deep --sign - "$APP"
codesign --verify --deep "$APP"

ZIP="dist/Hearthbox-${VERSION}.zip"
ditto -c -k --keepParent "$APP" "$ZIP"

DMG="dist/Hearthbox-${VERSION}.dmg"
STAGE="$(mktemp -d)"
ditto "$APP" "$STAGE/Hearthbox.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Hearthbox ${VERSION}" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"

echo "Built $APP (version ${VERSION}, build ${BUILD})"
echo "      $ZIP"
echo "      $DMG"
