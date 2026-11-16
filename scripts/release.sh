#!/bin/bash
# Makes a notarized, Sparkle-ready release:  ./scripts/release.sh 0.2.0
#
# Produces dist/XShot-<version>.dmg and dist/appcast.xml. Upload the whole dist/ folder to UPDATES_URL.
#
# One-time setup (see release.env):
#   1. Developer ID Application certificate in the keychain.
#   2. xcrun notarytool store-credentials <NOTARY_PROFILE> --apple-id <you> --team-id <TEAMID>
#   3. .build/artifacts/sparkle/Sparkle/bin/generate_keys   (creates the update-signing key in your keychain)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: release.sh <version>, e.g. 0.2.0}"
source release.env
: "${UPDATES_URL:?set UPDATES_URL in release.env}"
: "${DEVELOPER_ID:?set DEVELOPER_ID in release.env}"

swift package resolve >/dev/null
SPARKLE_BIN=.build/artifacts/sparkle/Sparkle/bin
PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" -p 2>/dev/null || true)"
if [ -z "$PUBLIC_KEY" ]; then
    echo "No Sparkle signing key yet. Run once: $SPARKLE_BIN/generate_keys" >&2
    exit 1
fi

# Sparkle compares CFBundleVersion, so it has to grow with every release.
BUILD="$(date +%Y%m%d%H%M)"

XSHOT_SIGN_IDENTITY="$DEVELOPER_ID" XSHOT_BUNDLE_ID="$BUNDLE_ID" XSHOT_VERSION="$VERSION" XSHOT_BUILD="$BUILD" \
XSHOT_FEED_URL="$UPDATES_URL/appcast.xml" XSHOT_PUBLIC_KEY="$PUBLIC_KEY" ./scripts/build-app.sh

mkdir -p dist
DMG="dist/XShot-$VERSION.dmg"
STAGE="$(mktemp -d)"
cp -R build/XShot.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "XShot" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"

echo "Notarizing (this takes a few minutes)…"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"

# Signs the new dmg with the keychain key and adds it to dist/appcast.xml (older dmgs in dist/ stay listed).
"$SPARKLE_BIN/generate_appcast" --download-url-prefix "$UPDATES_URL/" dist

echo
echo "Done: $DMG and dist/appcast.xml"
echo "Upload the contents of dist/ to $UPDATES_URL"
