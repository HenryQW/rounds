#!/bin/bash
# For the House Rules sources. Refuses the looks that docs/auto-git/design.md rules out (Surfaces; Type, symbols and numbers): a custom shadow, a custom font,
# a weight other than regular, medium and semibold, a colour that is not a system colour, tracking, and a corner
# radius that is not in `Radius` (4, 6, 8, 12). It reads Swift files only and changes nothing.
# A line that must break a rule says why: `// style-ok: <reason>`.
# Usage: bash scripts/check-style.sh [dir ...]   (default: Sources/AutoGit and Sources/RoundsUI, the looks that both
# parts share). Exit 0: clean. Exit 1: each match as path:line.
set -u
[ $# -gt 0 ] || set -- Sources/AutoGit Sources/RoundsUI
dirs=("$@")
for dir in "${dirs[@]}"; do [ -d "$dir" ] || { echo "check-style: no folder $dir" >&2; exit 2; }; done
found=0
rule() { # rule <message> <pattern> [pattern of a match that is allowed]
    local hits
    hits=$(grep -rnE --include='*.swift' -- "$2" "${dirs[@]}" | grep -v 'style-ok:' || true)
    [ -n "${3:-}" ] && hits=$(printf '%s\n' "$hits" | grep -vE -- "$3" || true)
    [ -z "$hits" ] && return
    found=1
    printf '%s\n' "$hits" | cut -c1-160 | sed "s|\$|   <- $1|"
}
rule "no custom shadow: lift with a fill and a hairline (lifted())" '\.shadow\('
rule "system fonts only" 'Font\.custom\(|\.font\(\.custom\('
rule "weights: regular, medium, semibold" '(weight: *|\.fontWeight\(|\.weight\()\.(bold|heavy|black|light|thin|ultraLight)\b|\.bold\(\)'
rule "system colours only" '(NS)?Color\((srgbRed|calibratedRed|deviceRed|red|hue|white|calibratedWhite|hex):|#colorLiteral|Color\.black\b'
rule "no tracking: the system font tracks each size; a section label uses sectionLabel()" '\.(tracking|kerning)\('
rule "corner radius 4, 6, 8 or 12: use Radius" 'cornerRadius: *[0-9]' 'cornerRadius: *(4|6|8|12)([^0-9.]|$)'
[ "$found" = 0 ] && { echo "check-style: clean (${dirs[*]})"; exit 0; }
echo "check-style: fix the lines above, or add '// style-ok: <reason>' to a line that must stay." >&2
exit 1
