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
    stub hdiutil '[ "$1" = attach ] || exit 0
while [ "$1" != -mountpoint ]; do shift; done
mkdir -p "$2/Rounds.app"; echo new > "$2/Rounds.app/version"'
    stub codesign ':'
    stub shasum "echo $cert"
    stub osascript 'echo quit >> "$LOG"'
    stub env 'echo open >> "$LOG"'
    stub ditto 'mkdir -p "$2"; [ "$FAIL" != copy ] || { echo "No space left on device" >&2; exit 1; }; cp -R "$1/." "$2/"'
    # The second rename puts the new app in place: it fails, or the user presses Control-C there.
    stub mv 'case "$FAIL $1" in "swap "*/.Rounds.*/Rounds.app) exit 1 ;; "stop "*/.Rounds.*/Rounds.app) kill -INT "$PPID"; exit 1 ;; esac; exec /bin/mv "$@"'
}
for name in osascript env ditto mv hdiutil; do
    [ "$(PATH="$dir/bin:$PATH" command -v "$name")" = "$dir/bin/$name" ] || { echo "No stand-in for $name." >&2; exit 1; }
done
# check <failure> <version before, or none> <version after, or none> <log>
check() {
    [ ! -e "$apps" ] || chmod u+w "$apps"; rm -rf "$apps"; mkdir "$apps"; : > "$dir/log"
    [ "$2" = none ] || { mkdir "$apps/Rounds.app"; echo "$2" > "$apps/Rounds.app/version"; }
    [ "$1" != rights ] || chmod a-w "$apps"
    status=0; PATH="$dir/bin:$PATH" TMPDIR="$dir/tmp" LOG="$dir/log" FAIL="$1" sh "$dir/install.sh" > "$dir/out" 2>&1 || status=1
    got="$status $(cat "$apps/Rounds.app/version" 2>/dev/null || echo none) $(tr '\n' ' ' < "$dir/log")left: $(find "$apps" "$dir/tmp" -mindepth 1 -maxdepth 1 ! -name Rounds.app)"
    want="$([ "$1" = "" ] && echo 0 || echo 1) $3 $4left: "
    if [ "$got" != "$want" ]; then printf 'install (failure: %s, before: %s): got [%s] want [%s]\n' "${1:-none}" "$2" "$got" "$want" >&2; cat "$dir/out" >&2; exit 1; fi
}
check "" old new "quit open "
check "" none new "quit open "
check copy old old ""
check copy none none ""
check rights old old ""
check swap old old "quit "
check swap none none "quit "
check stop old old "quit "
echo "The install script replaces the app, and keeps the old one when the copy, the rights or the swap fail."
