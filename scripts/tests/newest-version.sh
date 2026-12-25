#!/bin/sh
# Check the version that wins on the Beta channel, with a feed that scripts/appcast.sh writes.
set -eu
scripts="$(cd "$(dirname "$0")/.." && pwd)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
echo '- a note with <sparkle:version>99.0.0</sparkle:version>' > "$dir/notes.md"
# check <version of the feed> <version of the release> <newest>
check() {
    "$scripts/appcast.sh" "$1" "$1 beta (abc)" https://example.com/a.dmg 'length="7"' "$dir/notes.md" > "$dir/appcast.xml"
    got="$("$scripts/newest-version.sh" "$dir/appcast.xml" "$2")"
    if [ "$got" != "$3" ]; then echo "newest of $1 and $2: got $got, want $3" >&2; exit 1; fi
}
check 0.1.9 0.1.9 0.1.9
check 0.1.9 0.1.10 0.1.10
check 0.1.10 0.1.9 0.1.10
check 0.1.10.1 0.1.10 0.1.10.1
check 0.1.9.57 0.1.10 0.1.10
check 0.1.9.10 0.1.9.9 0.1.9.10
check 0.9.9 1.0.0 1.0.0
echo '<rss></rss>' > "$dir/appcast.xml"
if "$scripts/newest-version.sh" "$dir/appcast.xml" 0.1.9 2>/dev/null; then echo "A feed with no version was read." >&2; exit 1; fi
echo "newest-version compares 7 pairs of versions, and stops on a feed with no version."
