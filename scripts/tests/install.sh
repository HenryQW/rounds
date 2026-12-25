#!/bin/sh
# Check that website/public/install.sh keeps the old app on each failure. It runs a copy of the script in a temporary
# folder, with a stand-in for each system command, so it never touches /Applications or a running Rounds.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
dir=$(mktemp -d)
trap 'chmod -R u+w "$dir"; rm -rf "$dir"' EXIT
apps="$dir/Applications"; mkdir "$dir/bin" "$dir/tmp"
sed "s|^APP=.*|APP=\"$apps/Rounds.app\"|" "$root/website/public/install.sh" > "$dir/install.sh"
if grep '"/Applications' "$dir/install.sh"; then echo "The copy still names /Applications." >&2; exit 1; fi
cert=$(sed -n 's/^CERT="\(.*\)"/\1/p' "$dir/install.sh")
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$dir/bin/$1"; chmod +x "$dir/bin/$1"; }
stub uname 'echo arm64'
stub sw_vers 'echo 27.0'
stub curl ':'
# shellcheck disable=SC2016 # the stand-ins read their own arguments
{
    # A detach that fails leaves a folder that rm cannot remove, as a mounted image does.
    stub hdiutil 'if [ "$1" = detach ]; then [ "$FAIL" != detach ] || chmod a-w "$3"; exit 0; fi
while [ "$1" != -mountpoint ]; do shift; done
mkdir -p "$2/Rounds.app"; echo new > "$2/Rounds.app/version"'
    # mktemp of macOS ignores TMPDIR.
    stub mktemp '[ $# != 1 ] || set -- -d "$TMPDIR/XXXXXX"; exec /usr/bin/mktemp "$@"'
    stub codesign ':'
    stub shasum "echo $cert"
    stub osascript 'echo quit >> "$LOG"'
    # Rounds runs until the third look; "runs": it does not quit.
    stub pgrep '[ "$*" = "-x Rounds" ] || exit 2; [ "$FAIL" != runs ] || exit 0; echo >> "$LOG.looks"; [ "$(wc -l < "$LOG.looks")" -lt 3 ]'
    stub sleep ':'
    stub env 'echo open >> "$LOG"'
    stub ditto 'mkdir -p "$2"; [ "$FAIL" != copy ] || { echo "No space left on device" >&2; exit 1; }; cp -R "$1/." "$2/"'
    # The second rename puts the new app in place: it fails, the user presses Control-C there, or the way back fails too.
    # Another install is quicker: it puts its app at the path after the first rename.
    stub mv 'case "$FAIL $1" in "swap "*/.Rounds.*/Rounds.app|"detach "*/.Rounds.*/Rounds.app|"both "*/.Rounds.*) exit 1 ;; "stop "*/.Rounds.*/Rounds.app) kill -INT "$PPID"; exit 1 ;; esac
/bin/mv "$@" || exit 1
case "$FAIL $1" in "other "*/Applications/Rounds.app) mkdir "$1"; echo other > "$1/version" ;; esac'
}
for name in osascript pgrep sleep env ditto mv hdiutil mktemp; do
    [ "$(PATH="$dir/bin:$PATH" command -v "$name")" = "$dir/bin/$name" ] || { echo "No stand-in for $name." >&2; exit 1; }
done
# check <failure> <version before, link or none> <version after, or none> <log> [<what stays: copy, image>]
check() {
    [ ! -e "$apps" ] || chmod u+w "$apps"; rm -rf "$apps"; mkdir "$apps"; : > "$dir/log"; : > "$dir/log.looks"
    [ "$2" != link ] || ln -s "$dir/no-app" "$apps/Rounds.app"
    [ "$2" = none ] || [ "$2" = link ] || { mkdir "$apps/Rounds.app"; echo "$2" > "$apps/Rounds.app/version"; }
    [ "$1" != rights ] || chmod a-w "$apps"
    status=0; PATH="$dir/bin:$PATH" TMPDIR="$dir/tmp" LOG="$dir/log" FAIL="$1" sh "$dir/install.sh" > "$dir/out" 2>&1 || status=1
    got="$status $(cat "$apps/Rounds.app/version" 2>/dev/null || echo none) $(tr '\n' ' ' < "$dir/log")left: $(ls -A "$apps" | sed -n 's/^\.Rounds\..*/copy/p')$(ls "$dir/tmp" | sed 's/.*/image/')"
    chmod -R u+w "$dir/tmp"; rm -rf "$dir/tmp"; mkdir "$dir/tmp"
    want="$([ "$1" = "" ] && echo 0 || echo 1) $3 $4left: ${5-}"
    if [ "$got" != "$want" ]; then printf 'install (failure: %s, before: %s): got [%s] want [%s]\n' "${1:-none}" "$2" "$got" "$want" >&2; cat "$dir/out" >&2; exit 1; fi
}
check "" old new "quit open "
check "" none new "quit open "
check copy old old ""
check copy none none ""
check rights old old ""
check swap old old "quit "
grep -q "Rounds is still in /Applications: open it again." "$dir/out" || { echo "The script does not say that the old app is there." >&2; exit 1; }
# Rounds does not quit: the swap does not start, and the script does not call the old app closed.
check runs old old "quit "
if ! grep -q "Rounds is still running.*alert.*account" "$dir/out" || grep -q "open it again\|is installed" "$dir/out"; then echo "The script does not say that Rounds still runs." >&2; exit 1; fi
# The detach fails too: the old app is back all the same.
check detach old old "quit " image
# The way back fails too: the script says where the old app is.
check both old none "quit " copy
if ! grep -q "Your version is in .*/old.app" "$dir/out" || grep -q "still in" "$dir/out"; then echo "The script does not say where the old app is." >&2; exit 1; fi
check swap none none "quit "
check stop old old "quit "
check swap link none "quit "
check "" link new "quit open "
check other old other "quit "
[ ! -e "$apps/Rounds.app/Rounds.app" ] || { echo "One app is inside the other." >&2; exit 1; }
echo "The install script replaces the app, and keeps the old one when the copy, the rights, the quit or the swap fail."
