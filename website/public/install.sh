#!/bin/sh
# Installs Rounds: curl -fsSL https://rounds.henry.wang/install.sh | sh
# A download with curl gets no quarantine flag, so macOS does not call Rounds damaged. The script installs only a copy
# signed with the Rounds release certificate, then opens it.
set -eu

URL="https://github.com/HenryQW/rounds/releases/latest/download/Rounds.dmg"
APP="/Applications/Rounds.app"
# SHA-256 of the "Rounds Self-Signed" certificate (it expires on 2046-10-29). Another certificate can have the same name.
CERT="79d814d7989ef3f7b971c9025634c106f82b24aa6a888283748b7eb3eca296dd"

fail() { echo "$1" >&2; exit 1; }
[ "$(uname -m)" = arm64 ] || fail "Rounds needs a Mac with Apple silicon."
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ] || fail "Rounds needs macOS 27 or later."

TMP="$(mktemp -d)"
NEW=""
QUIT=""
there() { [ -e "$1" ] || [ -L "$1" ]; }
cleanup() {
    status=$?
    trap '' HUP INT TERM
    # The swap stopped halfway: the old version goes back first, before a step that can fail.
    if [ -n "$NEW" ]; then
        if there "$NEW/old.app" && ! there "$APP"; then mv "$NEW/old.app" "$APP" || true; fi
        if there "$APP" || ! there "$NEW/old.app"; then rm -rf "$NEW" || true
        else echo "Your version is in $NEW/old.app: move it to $APP." >&2; fi
        if [ "$status" != 0 ] && [ -n "$QUIT" ] && there "$APP"; then echo "Rounds is still in /Applications: open it again." >&2; fi
    fi
    hdiutil detach -quiet "$TMP/mnt" 2>/dev/null || true
    rm -rf "$TMP" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

echo "Downloading Rounds..."
curl -fL --progress-bar "$URL" -o "$TMP/Rounds.dmg"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$TMP/mnt" "$TMP/Rounds.dmg"

codesign --verify --deep --strict "$TMP/mnt/Rounds.app" || fail "The download is not valid. Nothing is installed."
codesign -d --extract-certificates="$TMP/cert" "$TMP/mnt/Rounds.app" 2>/dev/null
[ "$(shasum -a 256 "$TMP/cert0" | cut -d' ' -f1)" = "$CERT" ] || fail "The download is not signed by Rounds. Nothing is installed."

# The full copy is next to the old version before that one moves, so a failed copy (a full disk, no rights) changes nothing.
NEW="$(mktemp -d "$(dirname "$APP")/.Rounds.XXXXXX")" || fail "Cannot write to /Applications. Sign in as an administrator and try again. Nothing is changed."
ditto "$TMP/mnt/Rounds.app" "$NEW/Rounds.app" || fail "Cannot copy Rounds to /Applications. Make sure that the disk has free space and try again. Nothing is changed."
# A running copy quits first, so the new one can replace it.
QUIT=1
osascript -e 'quit app id "com.henryqw.rounds"' 2>/dev/null || true
# A quit can fail (an open alert). A copy that still runs would run on from the moved app, and open would start no new one.
tries=0
while pgrep -x Rounds > /dev/null; do
    if [ "$tries" = 10 ]; then QUIT=""; fail "Rounds is still running. Close its open alert, if there is one, and quit it (right-click its pill, then Quit Rounds). It can also run in another account of this Mac. Then try again. Nothing is changed."; fi
    tries=$((tries + 1)); sleep 1
done
if there "$APP"; then mv "$APP" "$NEW/old.app" || fail "Cannot replace $APP. Sign in as an administrator and try again."; fi
# mv puts the app inside a folder that is there.
if there "$APP"; then fail "Another install put Rounds in /Applications. This one stops."; fi
mv "$NEW/Rounds.app" "$APP" || fail "Cannot put Rounds in /Applications."
# env -i: plain open gives the app the environment of the caller, an agent's tokens included.
env -i open "$APP"
echo "Rounds is installed. Its pill is at the right edge of your screen."
