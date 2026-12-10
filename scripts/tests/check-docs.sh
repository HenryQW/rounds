#!/bin/sh
# Check that the docs gate accepts a clean fixture and rejects each rule's violation.
set -eu
check="$(cd "$(dirname "$0")/.." && pwd)/check-docs.sh"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
git init -q
mkdir -p docs Sources/Core
printf 'struct Store {}\n' > Sources/Core/Store.swift
printf '# Agents\nSee [the spec](docs/spec.md) and `Sources/Core/Store.swift`.\n' > AGENTS.md
printf '# Spec\n' > docs/spec.md
printf '# Architecture\n`Store` owns the data.\n' > docs/architecture.md
git add -A
"$check" >/dev/null

expect_fail() { # <file> <content>: the gate must refuse it, then the fixture goes back
    cp "$1" "$1.keep"; printf '%s\n' "$2" > "$1"; git add -A
    if "$check" >/dev/null 2>&1; then echo "check-docs accepted: $2" >&2; exit 1; fi
    mv "$1.keep" "$1"; git add -A
}
expect_fail docs/spec.md "Tiles $(printf '\342\200\223') one per state"
expect_fail AGENTS.md 'See [gone](docs/gone.md).'
expect_fail AGENTS.md 'Run `scripts/gone.sh`.'
expect_fail docs/architecture.md '`Gone` owns the data.'
expect_fail Sources/Core/Store.swift '    @State var shown = false'
echo "check-docs accepts a clean fixture and rejects 5 violations."
