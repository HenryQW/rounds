#!/bin/sh
# Fails if a commit in <range> breaks a commit rule. Merges are left out.
# - The subject follows Conventional Commits: `type(scope): summary`, with a known type, an optional scope and `!`,
#   and a lower-case summary with no full stop.
# - A feat, fix or perf commit that changes Sources/ also changes docs/spec.md, or says why not with the trailer
#   `Spec: unchanged` (an internal fix with no behaviour the spec describes).
# Usage: scripts/check-commits.sh <range>, for example v0.1.1..HEAD.
set -e
BAD="$(git log --no-merges --format='%h %s' "$1" | grep -Ev '^[0-9a-f]+ (feat|fix|docs|refactor|perf|test|build|ci|chore|revert)(\([a-z0-9._/-]+\))?!?: [a-z0-9].*[^.]$' || true)"
if [ -n "$BAD" ]; then
    echo "Not Conventional Commits (type(scope): lower-case summary, no full stop):"
    echo "$BAD"
    exit 1
fi
SPEC=""
for c in $(git rev-list --no-merges "$1"); do
    git log -1 --format=%s "$c" | grep -Eq '^(feat|fix|perf)[(!:]' || continue
    files="$(git diff-tree --no-commit-id --name-only -r "$c")"
    printf '%s\n' "$files" | grep -q '^Sources/' || continue
    printf '%s\n' "$files" | grep -qx 'docs/spec.md' && continue
    git log -1 --format='%(trailers:key=Spec,valueonly)' "$c" | grep -qx 'unchanged' && continue
    SPEC="$SPEC$(git log -1 --format='%h %s' "$c")
"
done
if [ -n "$SPEC" ]; then
    echo "Changes Sources/ but not docs/spec.md; update the spec in the same commit, or add the trailer 'Spec: unchanged':"
    printf '%s' "$SPEC"
    exit 1
fi
echo "$(git rev-list --no-merges --count "$1") commits follow Conventional Commits and keep the spec in step."
