#!/bin/sh
# Check the exit status of scripts/test.sh, with a `swift` that only prints the lines of a test run.
set -eu
scripts="$(cd "$(dirname "$0")/.." && pwd)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
printf '#!/bin/sh\necho "%s"\n' "$dir" > "$dir/xcode-select"
printf '#!/bin/sh\ncat "%s/output"\nexit "$(cat "%s/status")"\n' "$dir" "$dir" > "$dir/swift"
chmod +x "$dir/xcode-select" "$dir/swift"
start='◇ Test run started.'
pass='✔ Test run with 2 tests in 1 suite passed after 0.1 seconds.'
fail='✘ Test run with 2 tests in 1 suite failed after 0.1 seconds with 1 issue.'
# check <name> <status of swift test> <status of the script> <line>...
check() {
    name="$1"; want="$3"
    echo "$2" > "$dir/status"
    shift 3
    printf '%s\n' "$@" > "$dir/output"
    got=0
    PATH="$dir:$PATH" "$scripts/test.sh" > "$dir/shown" 2>&1 || got=$?
    if [ "$got" != "$want" ]; then echo "$name: got status $got, want $want" >&2; exit 1; fi
    if ! grep -qF "$1" "$dir/shown"; then echo "$name: the output is not shown" >&2; exit 1; fi
}
check "two complete runs" 0 0 "$start" "$pass" "$start" "$pass"
check "no test matches" 0 0 "warning: No matching test cases were run"
check "the second of three runs stops" 0 1 "$start" "$pass" "$start" '◇ Test "Test run with a name" started.' "$start" "$pass"
check "a failed test" 7 7 "$start" "$fail"
echo "test.sh passes complete runs, and fails a run that stops in the middle and a failed test."
