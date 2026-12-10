#!/bin/sh
# Run from the repository root. Fails when tracked text breaks a rule that agents and people used to check by hand:
# - an em or en dash in any tracked text file (docs and UI copy use commas, brackets or full stops);
# - a relative Markdown link to a file that does not exist;
# - a backticked repository path in an agent-facing doc that does not exist;
# - a backticked UpperCamel name in docs/architecture.md that is not a Swift declaration, a source or test file, or a
#   repository file;
# - `@State` in Sources (Command Line Tools have no SwiftUI macro plugin; view state lives in @Observable classes).
set -eu
fail=0
say() { printf '%s\n' "$*" >&2; fail=1; }

em=$(printf '\342\200\224') en=$(printf '\342\200\223')  # as octal bytes, so this file passes its own check
dashes=$(git grep -n -I -F -e "$em" -e "$en" -- . ':!website/pnpm-lock.yaml' ':!website/package-lock.json' || true)
[ -z "$dashes" ] || say "Em or en dash (use a comma, brackets or a full stop):
$dashes"

links=$(git ls-files -z '*.md' | xargs -0 perl -ne '
    while (/\]\(([^)\s#]+)(?:#[^)\s]*)?\)/g) {
        my $l = $1;
        next if $l =~ m{^(?:[a-z]+:|/)};
        (my $d = $ARGV) =~ s{[^/]*$}{};
        print "$ARGV:$.: $l\n" unless -e "$d$l";
    }
    close ARGV if eof;')
[ -z "$links" ] || say "Relative link to a missing file:
$links"

agent_docs="AGENTS.md docs/architecture.md $(git ls-files '*SKILL.md' 'plugins/*/skills/*/references/*.md' | tr '\n' ' ')"
paths=$(for f in $agent_docs; do
    perl -ne 'print "$ARGV:$.: $1\n" while /`((?:[\w.-]+\/)+[\w.-]+\.(?:swift|sh|md|json|py|yml|tsx?|plist))`/g' "$f"
done | while IFS= read -r line; do
    p=${line##*: }; f=${line%%:*}
    case $p in (.context/*|\~/*|\<*) continue ;; esac
    [ -e "$p" ] || [ -e "$(dirname "$f")/$p" ] || git ls-files | grep -q "/$p\$" || printf '%s\n' "$line"
done)
[ -z "$paths" ] || say "Backticked path that does not exist:
$paths"

names=$(perl -ne 'print "$1\n" while /`([A-Z][A-Za-z0-9]+)`/g' docs/architecture.md | sort -u | while read -r n; do
    case " Idle UserDefaults " in (*" $n "*) continue ;; esac  # a ticket key and a Foundation type
    git grep -q -P "\b(struct|class|enum|protocol|actor|typealias|func|let|var)\s+$n\b" -- Sources && continue
    git ls-files | grep -q -E "(^|/)$n(\.[a-z]+)?\$" && continue
    git ls-files | grep -q -E "(^|/)$n/" && continue
    printf '%s\n' "$n"
done)
[ -z "$names" ] || say "Name in docs/architecture.md with no declaration or file:
$names"

state=$(git grep -n -P '^\s*@State\b' -- Sources || true)
[ -z "$state" ] || say "@State does not compile with Command Line Tools; keep view state in an @Observable class:
$state"

[ "$fail" = 0 ] && echo "Docs and source text checks passed."
exit "$fail"
