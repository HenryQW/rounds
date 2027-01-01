#!/bin/bash
# Command Line Tools builds can miss the Swift Testing macro plugin on incremental builds.
# Tests run serially unless --parallel is given: a parallel run makes the Git and timing tests time out.
# A test process that exits early with status 0 is a success for `swift test`, so each run that starts must also end.
set -eo pipefail
case " $* " in (*" --parallel "*|*" --no-parallel "*) ;; (*) set -- --no-parallel "$@" ;; esac
plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
if [ -f "$plugins/libTestingMacros.dylib" ]; then
    swift build
    set -- -Xswiftc -plugin-path -Xswiftc "$plugins" "$@"
fi
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
swift test "$@" 2>&1 | tee "$log"
if ! LC_ALL=C awk '/^[^ ]+ Test run started\.$/ { open++ } /^[^ ]+ Test run with / { open-- } END { exit open > 0 }' "$log"; then
    echo "error: a test run started and did not end. Its process stopped in the middle, so some tests did not run." >&2
    exit 1
fi
