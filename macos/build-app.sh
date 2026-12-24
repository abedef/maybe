#!/bin/bash
# Builds Perhaps.app into macos/dist. With the profile from ./setup-signing.sh it is signed by the team in identity.sh,
# for the Macs in that profile, and can call Claude through App Attest. Without one it is signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")"
source ./identity.sh
source ./signing.sh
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
identity=$(signing_identity)
if profile_matches && [ -n "$identity" ]; then
    cp "$PROFILE" "$app/Contents/embedded.provisionprofile"
    entitlements > dist/Perhaps.entitlements
    codesign --force --sign "$identity" --entitlements dist/Perhaps.entitlements "$app"
    echo "Signed by team $TEAM_ID as $BUNDLE_ID, with App Attest."
else
    codesign --force --sign - "$app"
    echo "Signed for this Mac only: there is no valid profile and certificate for $TEAM_ID.$BUNDLE_ID."
    echo "The chat then needs the user's own API key. Run ./setup-signing.sh to use App Attest."
fi
echo "Built $PWD/$app"
