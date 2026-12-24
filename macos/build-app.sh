#!/bin/bash
# Builds Perhaps.app into macos/dist. With the profile from ./setup-signing.sh it is signed by the team in identity.sh,
# for the Macs in that profile, and can use iCloud and call Claude through App Attest. Without one it is signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")"
source ./identity.sh
source ./signing.sh
swift build -c release --product Perhaps
app=dist/Perhaps.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
bin=$(swift build -c release --show-bin-path)
cp "$bin/Perhaps" "$app/Contents/MacOS/Perhaps"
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
    <key>CKSharingSupported</key><true/>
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

# Shortcuts reads the app's actions from Metadata.appintents. Xcode makes it for app projects but not for
# packages, so make it here, the way Xcode does, from the values the compiler saved during the build.
arch=$(uname -m)
objects="$bin/../../Intermediates.noindex/Perhaps.build/Release/Perhaps-p.build/Objects-normal/$arch"
values="$objects/Perhaps-primary.swiftconstvalues"
if [ ! -f "$values" ]; then
    echo "error: no App Intents values at $values. This Xcode may keep them elsewhere." >&2
    exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
echo "$values" > "$work/values.txt"
find "$PWD/Sources/Perhaps" -name '*.swift' > "$work/sources.txt"
xcrun appintentsmetadataprocessor \
    --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
    --module-name Perhaps \
    --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
    --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" \
    --platform-family macOS \
    --deployment-target 27.0 \
    --target-triple "$arch-apple-macos27.0" \
    --bundle-identifier "$BUNDLE_ID" \
    --binary-file "$bin/Perhaps" \
    --source-file-list "$work/sources.txt" \
    --swift-const-vals-list "$work/values.txt" \
    --force --compile-time-extraction --deployment-aware-processing --no-app-shortcuts-localization \
    --output "$work"
if ! grep -q AddTransactionIntent "$work/Metadata.appintents/extract.actionsdata"; then
    echo "error: the App Intents metadata does not list the app's actions." >&2
    exit 1
fi
cp -R "$work/Metadata.appintents" "$app/Contents/Resources/"

identity=$(signing_identity)
if profile_matches && [ -n "$identity" ]; then
    cp "$PROFILE" "$app/Contents/embedded.provisionprofile"
    entitlements > dist/Perhaps.entitlements
    codesign --force --sign "$identity" --entitlements dist/Perhaps.entitlements "$app"
    echo "Signed by team $TEAM_ID as $BUNDLE_ID, with iCloud and App Attest."
else
    codesign --force --sign - "$app"
    echo "Signed for this Mac only: there is no valid profile and certificate for $TEAM_ID.$BUNDLE_ID."
    echo "iCloud is off in this build, and the chat needs the user's own API key. Run ./setup-signing.sh for both."
fi
echo "Built $PWD/$app"
