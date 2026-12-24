#!/bin/bash
# Builds Perhaps.app into macos/dist, signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")"
source ./identity.sh
swift build -c release --product Perhaps
app=dist/Perhaps.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Perhaps" "$app/Contents/MacOS/Perhaps"
cp ../LICENSE "$app/Contents/Resources/LICENSE"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>Perhaps</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>ClaudeClientID</key><string>$CLAUDE_CLIENT_ID</string>
    <key>CFBundleName</key><string>Perhaps</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.finance</string>
    <key>LSMinimumSystemVersion</key><string>27.0</string>
    <key>NSHumanReadableCopyright</key><string>AGPLv3. Not affiliated with or endorsed by Maybe Finance Inc.</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
echo "Built $PWD/$app"
