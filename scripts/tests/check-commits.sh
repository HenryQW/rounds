#!/bin/sh
# Check that the commit gate accepts good commits and rejects a bad subject and a source change without the spec.
set -eu
check="$(cd "$(dirname "$0")/.." && pwd)/check-commits.sh"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
git init -q
commit() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty "$@"; }
mkdir -p Sources docs
commit -m 'chore: start'
echo 1 > Sources/a.swift; echo 1 > docs/spec.md; git add -A; commit -m 'feat(core): add a with its spec'
echo 2 > Sources/a.swift; git add -A; commit -m 'fix(core): tidy a' -m 'Spec: unchanged'
echo 3 > Sources/a.swift; git add -A; commit -m 'refactor(core): move a'
"$check" HEAD~3..HEAD >/dev/null

echo 4 > Sources/a.swift; git add -A; commit -m 'fix(core): change a'
if "$check" HEAD~1..HEAD >/dev/null; then echo 'check-commits accepted a source fix without the spec' >&2; exit 1; fi
commit -m 'Fix the thing.'
if "$check" HEAD~1..HEAD >/dev/null; then echo 'check-commits accepted a bad subject' >&2; exit 1; fi
echo "check-commits accepts good commits and rejects 2 violations."
