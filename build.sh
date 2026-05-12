#!/bin/bash
set -e
cd "$(dirname "$0")"

APP_NAME="ClipboardHistory"
APP_DIR="build/${APP_NAME}.app"
MACOS_DIR="${APP_DIR}/Contents/MacOS"

rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${APP_DIR}/Contents/Resources"

xcrun swiftc -O \
    -o "${MACOS_DIR}/${APP_NAME}" \
    main.swift \
    -framework Cocoa -framework Carbon

cat > "${APP_DIR}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>com.local.clipboardhistory</string>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>剪贴板历史</string>
    <key>CFBundleVersion</key><string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

# Strip quarantine (avoid Gatekeeper prompt for local build)
xattr -dr com.apple.quarantine "${APP_DIR}" 2>/dev/null || true

echo ""
echo "Built: $(pwd)/${APP_DIR}"
echo "Run:   open \"$(pwd)/${APP_DIR}\""
