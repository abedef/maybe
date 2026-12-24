#!/bin/bash
# Gets a development provisioning profile for the team and bundle ID in identity.sh, covering everything in
# Perhaps.entitlements, and puts it in signing/ (not committed). Run it once per Mac, and again when either file
# changes or the profile has expired.
#
# Xcode does the work, on a throwaway project: it registers the bundle ID with those capabilities, registers this
# Mac as a device, and makes the profile. It needs an Apple account with access to the team in Xcode > Settings > Accounts,
# and a development certificate of that team in the keychain. This script never makes a certificate.
set -euo pipefail
cd "$(dirname "$0")"
source ./identity.sh
source ./signing.sh

if [ -z "$(signing_identity)" ]; then
    echo "There is no valid Apple Development certificate for team $TEAM_ID in the keychain. Nothing was changed." >&2
    exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Signing.xcodeproj"
echo 'print("signing")' > "$work/main.swift"
entitlements > "$work/Signing.entitlements"
cat > "$work/Signing.xcodeproj/project.pbxproj" <<PROJECT
// !\$*UTF8*\$!
{
    archiveVersion = 1; classes = {}; objectVersion = 56; rootObject = A00000000000000000000001;
    objects = {
        A00000000000000000000001 = { isa = PBXProject; attributes = { TargetAttributes = { A00000000000000000000004 = { ProvisioningStyle = Automatic; DevelopmentTeam = $TEAM_ID; }; }; }; buildConfigurationList = A00000000000000000000008; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en); mainGroup = A00000000000000000000002; targets = (A00000000000000000000004); };
        A00000000000000000000002 = { isa = PBXGroup; children = (A00000000000000000000003); sourceTree = "<group>"; };
        A00000000000000000000003 = { isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = main.swift; sourceTree = "<group>"; };
        A00000000000000000000004 = { isa = PBXNativeTarget; name = Signing; productName = Signing; productType = "com.apple.product-type.application"; productReference = A00000000000000000000005; buildConfigurationList = A00000000000000000000009; buildPhases = (A00000000000000000000006); buildRules = (); dependencies = (); };
        A00000000000000000000005 = { isa = PBXFileReference; explicitFileType = wrapper.application; path = Signing.app; sourceTree = BUILT_PRODUCTS_DIR; };
        A00000000000000000000006 = { isa = PBXSourcesBuildPhase; files = (A00000000000000000000007); };
        A00000000000000000000007 = { isa = PBXBuildFile; fileRef = A00000000000000000000003; };
        A00000000000000000000008 = { isa = XCConfigurationList; buildConfigurations = (A0000000000000000000000A); defaultConfigurationName = Debug; };
        A00000000000000000000009 = { isa = XCConfigurationList; buildConfigurations = (A0000000000000000000000B); defaultConfigurationName = Debug; };
        A0000000000000000000000A = { isa = XCBuildConfiguration; name = Debug; buildSettings = { SDKROOT = macosx; MACOSX_DEPLOYMENT_TARGET = 27.0; SWIFT_VERSION = 5.0; }; };
        A0000000000000000000000B = { isa = XCBuildConfiguration; name = Debug; buildSettings = { PRODUCT_NAME = Signing; PRODUCT_BUNDLE_IDENTIFIER = "$BUNDLE_ID"; GENERATE_INFOPLIST_FILE = YES; CODE_SIGN_STYLE = Automatic; CODE_SIGN_IDENTITY = "Apple Development"; DEVELOPMENT_TEAM = $TEAM_ID; CODE_SIGN_ENTITLEMENTS = Signing.entitlements; ENABLE_APP_SANDBOX = NO; ENABLE_DEBUG_DYLIB = NO; }; };
    };
}
PROJECT

echo "Asking Apple for a profile for $BUNDLE_ID in team $TEAM_ID…"
if ! xcodebuild -project "$work/Signing.xcodeproj" -scheme Signing -configuration Debug -destination "platform=macOS,arch=$(uname -m)" \
    -derivedDataPath "$work/build" -allowProvisioningUpdates -allowProvisioningDeviceRegistration build > "$work/log" 2>&1; then
    grep -E "error:|warning: .*(provision|sign)" "$work/log" | sort -u >&2 || tail -40 "$work/log" >&2
    exit 1
fi
mkdir -p signing
cp "$work/build/Build/Products/Debug/Signing.app/Contents/embedded.provisionprofile" "$PROFILE"
if ! profile_matches; then
    rm "$PROFILE"
    echo "The profile Xcode made does not cover everything in Perhaps.entitlements for $TEAM_ID.$BUNDLE_ID." >&2
    exit 1
fi
echo "Saved $PWD/$PROFILE, valid until $(profile_value ExpirationDate). Now run ./build-app.sh."
