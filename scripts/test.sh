#!/bin/sh
# Command Line Tools builds can miss the Swift Testing macro plugin on incremental builds.
# Tests run serially unless --parallel is given: a parallel run makes the Git and timing tests time out.
set -e
case " $* " in (*" --parallel "*|*" --no-parallel "*) ;; (*) set -- --no-parallel "$@" ;; esac
plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
if [ -f "$plugins/libTestingMacros.dylib" ]; then
    swift build
    exec swift test -Xswiftc -plugin-path -Xswiftc "$plugins" "$@"
fi
exec swift test "$@"
