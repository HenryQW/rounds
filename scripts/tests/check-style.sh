#!/bin/bash
# Test of scripts/check-style.sh: bash scripts/tests/check-style.sh
# It prints only a failure.
set -u
check="$(cd "$(dirname "$0")/.." && pwd)/check-style.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
expect() { # expect <name> <exit code> <count of reported lines> <swift source>
    rm -rf "$tmp/S"; mkdir -p "$tmp/S"; printf '%s\n' "$4" > "$tmp/S/a.swift"
    out=$(bash "$check" "$tmp/S" 2>/dev/null); code=$?
    lines=$(printf '%s\n' "$out" | grep -c '<-')
    if [ "$code" != "$2" ] || [ "$lines" != "$3" ]; then echo "FAIL $1: exit $code, $lines lines (want $2, $3)"; fail=1; fi
}
expect "clean code passes" 0 0 'Text("a").font(.caption.weight(.semibold)).background(.quaternary, in: .rect(cornerRadius: 6))
RoundedRectangle(cornerRadius: Radius.box).strokeBorder(.separator, lineWidth: 0.5)
let c = Color(nsColor: .systemRed); let d = NSColor(name: nil) { _ in .systemBlue }'
expect "shadow" 1 1 'Text("a").shadow(radius: 4)'
expect "custom font" 1 1 'Text("a").font(.custom("Inter", size: 13))'
expect "heavy weights" 1 3 'Text("a").bold()
Text("a").fontWeight(.heavy)
let f = NSFont.systemFont(ofSize: 13, weight: .light)'
expect "medium and semibold pass" 0 0 'Text("a").fontWeight(.medium)
let f = NSFont.systemFont(ofSize: 13, weight: .semibold)'
expect "custom colours" 1 3 'let a = Color(red: 0.1, green: 0.2, blue: 0.3)
let b = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
let c = Color.black'
expect "tracking" 1 1 'Text("a").tracking(-0.5)'
expect "radius off the scale" 1 2 'RoundedRectangle(cornerRadius: 10)
x.background(.red, in: .rect(cornerRadius: 2.5))'
expect "radius on the scale" 0 0 'RoundedRectangle(cornerRadius: 12); RoundedRectangle(cornerRadius: 4)'
expect "a waiver with a reason passes" 0 0 'Text("a").tracking(0.4) // style-ok: the one tracked label'
bash "$check" "$tmp/none" >/dev/null 2>&1; code=$?
[ "$code" = 2 ] || { echo "FAIL a missing folder is exit $code (want 2)"; fail=1; }
[ "$fail" = 0 ] && echo "check-style-test: 11 cases pass"
exit $fail
