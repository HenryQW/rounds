#!/bin/sh
# Check that the appcast is well-formed XML and keeps the release notes exactly, for notes with XML characters.
set -eu
appcast="$(cd "$(dirname "$0")/.." && pwd)/appcast.sh"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
nl='
'
check() {
    printf '%s' "$1" > "$dir/notes.md"
    "$appcast" 42 1.2.3 https://example.com/a.dmg 'sparkle:edSignature="c2ln" length="7"' "$dir/notes.md" > "$dir/appcast.xml"
    xmllint --noout "$dir/appcast.xml"
    # xmllint adds one newline; the dot keeps the newlines that $( ) removes.
    got=$(xmllint --xpath 'string(//description)' "$dir/appcast.xml"; echo .)
    got=${got%.}
    if [ "${got%"$nl"}" != "$1" ]; then printf 'appcast changed the notes:\n%s\n' "$1" >&2; exit 1; fi
}
check '## Fixes

- a fix
'
check '- **feed:** keep ]]> and ]]]]> in the notes
'
check '- a & b < c > d "e" '\''f'\'' <![CDATA[ x ]]>'
check '

leading and trailing blank lines

'
echo "appcast keeps 4 sets of notes exactly in a well-formed feed."
