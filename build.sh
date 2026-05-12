#!/bin/bash
set -e
cd "$(dirname "$0")"

APP_NAME="ClipboardHistory"
BUILD_DIR="build"
APP_DIR="${BUILD_DIR}/${APP_NAME}.app"
MACOS_DIR="${APP_DIR}/Contents/MacOS"
DMG="${BUILD_DIR}/${APP_NAME}.dmg"

# Version: CI passes via env (from git tag); local default 1.0.0
VERSION="${VERSION:-1.0.0}"
VERSION="${VERSION#v}"

rm -rf "${APP_DIR}" "${DMG}"
mkdir -p "${MACOS_DIR}" "${APP_DIR}/Contents/Resources"

# 1. Compile
xcrun swiftc -O \
    -o "${MACOS_DIR}/${APP_NAME}" \
    main.swift \
    -framework Cocoa -framework Carbon

# 2. Info.plist
cat > "${APP_DIR}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>com.local.clipboardhistory</string>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>剪贴板历史</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

# 3. Ad-hoc codesign — lets users right-click → Open after downloading
codesign --force --deep --sign - "${APP_DIR}" 2>/dev/null

# 4. Strip quarantine for local launch (no-op on CI)
xattr -dr com.apple.quarantine "${APP_DIR}" 2>/dev/null || true

# 5. Build DMG with /Applications drag target
STAGING="${BUILD_DIR}/dmg-staging"
rm -rf "${STAGING}"
mkdir -p "${STAGING}"
cp -R "${APP_DIR}" "${STAGING}/"
ln -s /Applications "${STAGING}/Applications"

hdiutil create \
    -volname "${APP_NAME} ${VERSION}" \
    -srcfolder "${STAGING}" \
    -ov -format UDZO \
    "${DMG}" >/dev/null

rm -rf "${STAGING}"

echo ""
echo "Built v${VERSION}:"
ls -lh "${APP_DIR}/Contents/MacOS/${APP_NAME}" "${DMG}" | awk '{print "  " $9, "(" $5 ")"}'
echo ""
echo "Install (local test):  open \"$(pwd)/${DMG}\""
