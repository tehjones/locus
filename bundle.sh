#!/bin/bash
set -euo pipefail

APP_NAME="Locus"
BUNDLE_ID="com.sergey.locus"
VERSION="0.1.0"
ICON_FILE="Resources/Locus.icns"
SIGNING_IDENTITY="${LOCUS_SIGNING_IDENTITY:--}"
if [ -z "${BUILD_NUMBER:-}" ]; then
    BUILD_NUMBER="$(printf "%03d" "$(git rev-list --count HEAD 2>/dev/null || echo 1)")"
fi
APP_DIR="$APP_NAME.app"

swift build -c release --product "$APP_NAME"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp ".build/release/$APP_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"
cp "$ICON_FILE" "$APP_DIR/Contents/Resources/Locus.icns"

cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key>
    <string>Locus</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

if [ "$SIGNING_IDENTITY" = "-" ]; then
    echo "WARNING: Signing ad hoc. Accessibility permission will not survive changed builds."
    echo "Set LOCUS_SIGNING_IDENTITY to a stable code-signing identity to preserve it."
fi

codesign --force --sign "$SIGNING_IDENTITY" "$APP_DIR"

echo "Built $APP_DIR version $VERSION ($BUILD_NUMBER)"
echo ""
echo "To install:"
echo "  cp -r $APP_DIR /Applications/"
