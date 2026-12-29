#!/bin/sh
# Build and sign the app bundle. --install also copies the app to /Applications.
set -e
cd -P "$(dirname "$0")/.."
INSTALL=false
case "${1:-}" in
    --install) INSTALL=true ;;
    '') ;;
    *) echo "Usage: $0 [--install]" >&2; exit 1 ;;
esac
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="build/Rounds.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/Rounds" "$APP/Contents/MacOS/Rounds"
cp "$BIN/rounds-hook" "$APP/Contents/Helpers/rounds-hook"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# VERSION is the one place the version lives; Settings reads it from there, and Sparkle compares CFBundleVersion. A beta
# build (beta.yml) sets ROUNDS_VERSION and ROUNDS_SHORT_VERSION.
VERSION="${ROUNDS_VERSION:-$(cat VERSION)}"
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string ${ROUNDS_SHORT_VERSION:-$VERSION}" -c "Add :CFBundleVersion string $VERSION" "$APP/Contents/Info.plist"
cp Resources/*.svg Resources/rounds-pi.ts "$APP/Contents/Resources/"
cp Resources/AppIcon.icns Resources/henry.png "$APP/Contents/Resources/"
# Use the release certificate when it is available. An ad-hoc development build has no Keychain service, so it has no
# Linear key and no push values.
RELEASE_CERT=981b67fc67872c2a9dd89da60aa84ed6690c62a8
if security find-identity -p codesigning | grep -i "$RELEASE_CERT" > /dev/null; then
    IDENTITY="$RELEASE_CERT"
else
    IDENTITY=-
fi
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --deep -s "$IDENTITY" "$SPARKLE"
codesign --force -s "$IDENTITY" "$APP/Contents/Helpers/rounds-hook"
if [ "$IDENTITY" = - ]; then
    codesign --force -s - "$APP"
else
    shasum -a 256 -c Resources/LinearKeychain.sha256
    SERVICE="$APP/Contents/XPCServices/com.henryqw.rounds.linear-keychain.xpc"
    mkdir -p "$SERVICE/Contents/MacOS"
    cp Resources/LinearKeychain.plist "$SERVICE/Contents/Info.plist"
    install -m 755 Resources/LinearKeychain.macho "$SERVICE/Contents/MacOS/Rounds Linear Keychain"
    # Sign the same helper bytes with the same options for both channels. Do not re-sign nested code from the app.
    codesign -s "$IDENTITY" --options runtime --timestamp=none "$SERVICE"
    # Keychain items trust this hash. A new value costs each user one new approval for each item.
    EXPECTED="$(cat Resources/LinearKeychain.cdhash)"
    ACTUAL="$(codesign --display --verbose=3 "$SERVICE" 2>&1 | sed -n 's/^CDHash=//p')"
    if [ "$ACTUAL" != "$EXPECTED" ]; then
        printf 'The code signature hash of the Keychain service changed.\nExpected (Resources/LinearKeychain.cdhash): %s\nActual: %s\n' "$EXPECTED" "$ACTUAL" >&2
        exit 1
    fi
    /usr/libexec/PlistBuddy -c 'Add :RoundsLinearKeychainHelper bool true' "$APP/Contents/Info.plist"
    sh scripts/sign-keychain-client.sh "$IDENTITY" "$APP"
fi
codesign --verify --deep --strict "$APP"
if [ "$INSTALL" = true ]; then
    rm -rf "/Applications/Rounds.app"
    cp -R "$APP" /Applications/
    APP="/Applications/Rounds.app"
fi
echo "$APP"
