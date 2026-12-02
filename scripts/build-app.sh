#!/bin/bash
# Builds build/XShot.app with Sparkle embedded.
#
# Development (no arguments): signs with the first Apple Development / Developer ID identity so the
# Screen Recording permission survives rebuilds; falls back to ad hoc. No update feed, so it never checks.
#
# Release values come from the environment (scripts/release.sh sets them):
#   XSHOT_SIGN_IDENTITY, XSHOT_BUNDLE_ID, XSHOT_VERSION, XSHOT_BUILD, XSHOT_FEED_URL, XSHOT_PUBLIC_KEY
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP=build/XShot.app
PLIST="$APP/Contents/Info.plist"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp .build/release/XShot "$APP/Contents/MacOS/XShot"
cp Support/Info.plist "$PLIST"
[ -f Support/AppIcon.icns ] && cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R .build/release/Sparkle.framework "$SPARKLE"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/XShot" 2>/dev/null || true

plist() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }
if [ -n "${XSHOT_BUNDLE_ID:-}" ]; then plist "Set :CFBundleIdentifier $XSHOT_BUNDLE_ID"; fi
if [ -n "${XSHOT_VERSION:-}" ]; then plist "Set :CFBundleShortVersionString $XSHOT_VERSION"; fi
if [ -n "${XSHOT_BUILD:-}" ]; then plist "Set :CFBundleVersion $XSHOT_BUILD"; fi
if [ -n "${XSHOT_FEED_URL:-}" ] && [ -n "${XSHOT_PUBLIC_KEY:-}" ]; then
    plist "Add :SUFeedURL string $XSHOT_FEED_URL"
    plist "Add :SUPublicEDKey string $XSHOT_PUBLIC_KEY"
    plist "Add :SUEnableAutomaticChecks bool true"
fi

IDENTITY="${XSHOT_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID/ {print $2; exit}')}"
# XSHOT_SIGN_IDENTITY=- forces ad hoc. Use it for a build handed to someone else before there is a
# Developer ID: an Apple Development signature is only good on the developer's own Macs.
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
    # Hardened runtime, inside out: Sparkle's helpers, the framework, then the app.
    SIGN=(codesign --force --timestamp --options runtime --sign "$IDENTITY")
    "${SIGN[@]}" "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
    "${SIGN[@]}" --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
    "${SIGN[@]}" "$SPARKLE/Versions/B/Autoupdate"
    "${SIGN[@]}" "$SPARKLE/Versions/B/Updater.app"
    "${SIGN[@]}" "$SPARKLE"
    "${SIGN[@]}" --entitlements Support/XShot.entitlements "$APP"
else
    # Ad hoc: no hardened runtime, it would refuse to load the embedded framework.
    codesign --force --deep --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP"
