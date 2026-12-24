# Shared by setup-signing.sh and build-app.sh. Source identity.sh first.
PROFILE=signing/Perhaps.provisionprofile

# The SHA-1 of a valid development certificate of the team that has its private key in the keychain, or nothing.
signing_identity() {
    local hash name
    while read -r hash name; do
        if security find-certificate -a -Z -c "$name" -p | awk -v want="$hash" '/^SHA-1 hash:/ { on = ($3 == want) } on && !/^SHA/' \
            | openssl x509 -noout -subject 2>/dev/null | grep -q "OU *= *$TEAM_ID"; then
            echo "$hash"
            return
        fi
    done < <(security find-identity -v -p codesigning | sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) "(Apple Development: .*)"$/\1 \2/p')
}

# Prints one value of the profile, by its property list path.
profile_value() { security cms -D -i "$PROFILE" 2>/dev/null | plutil -extract "$1" raw -o - - 2>/dev/null; }

# Perhaps.entitlements for the team and bundle ID in identity.sh.
entitlements() { sed -e "s/TEAM_ID/$TEAM_ID/g" -e "s/BUNDLE_ID/$BUNDLE_ID/g" Perhaps.entitlements; }

# Whether the profile is for this app, still valid, and covers every entitlement in Perhaps.entitlements.
profile_matches() {
    [ -f "$PROFILE" ] || return 1
    [ "$(profile_value 'Entitlements.com\.apple\.application-identifier')" = "$TEAM_ID.$BUNDLE_ID" ] || return 1
    [[ "$(profile_value ExpirationDate)" > "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]] || return 1
    local key
    while read -r key; do
        profile_value "Entitlements.${key//./\\.}" > /dev/null || { echo "The profile does not cover $key." >&2; return 1; }
    done < <(entitlements | sed -nE 's|^ *<key>(.*)</key>$|\1|p')
}
