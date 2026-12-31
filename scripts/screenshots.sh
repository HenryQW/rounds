#!/bin/sh
# The pictures of the README and the website, from demo data (Demo.swift of Rounds and of AutoGit), of the window only,
# to website/public/screenshots. Run scripts/bundle.sh first, and pnpm install in website/ (its sharp makes the files
# small). Names after the script take only those pictures.
# The demo runs from a temporary copy with a bundle id of its own, so AppKit saves no window or split position in the
# settings of the installed app, which keeps running. The windows take the focus, so each picture waits until the user is
# idle for 20 s. It sends no keys or pointer events.
set -e
cd "$(dirname "$0")/.."
ROOT=$PWD
OUT=$ROOT/website/public/screenshots
# <name> <demo arguments>
SHOTS="window-light --demo-scene window-prs --demo-appearance light
last-call-light --demo-scene window-last-call --demo-house-rules --demo-appearance light
auto-review-light --demo-scene settings-auto-approve --demo-review bot --demo-appearance light
activity-light --demo-scene activity --demo-appearance light
ai-quota-light --demo-scene settings-ai-quota --demo-appearance light"
for name in "$@"; do
    printf '%s\n' "$SHOTS" | cut -d ' ' -f 1 | grep -qxF -- "$name" || { echo "no picture named $name" >&2; exit 1; }
done
# The real path, as pgrep sees it. In two steps: a failed mktemp must stop the script before cleanup deletes $TMP.
TMP=$(mktemp -d)
TMP=$(cd "$TMP" && pwd -P)
APP=$TMP/Rounds.app/Contents/MacOS/Rounds
pid=""
cleanup() {
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
    rm -rf "$TMP"
    defaults delete com.henryqw.rounds.screenshots >/dev/null 2>&1 || true
}
trap cleanup EXIT
mkdir -p "$OUT"

ditto build/Rounds.app "$TMP/Rounds.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.henryqw.rounds.screenshots" "$TMP/Rounds.app/Contents/Info.plist"
codesign --force -s - "$TMP/Rounds.app" 2>/dev/null

# Prints the id of the largest normal on-screen window of a process.
cat > "$TMP/window-id.swift" <<'EOF'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as! [[String: Any]]
let ids = windows.filter { $0[kCGWindowOwnerPID as String] as? Int == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) == 0 }
    .map { w -> (Int, Double) in
        let b = w[kCGWindowBounds as String] as! [String: Double]
        return (w[kCGWindowNumber as String] as! Int, b["Width"]! * b["Height"]!)
    }
guard let best = ids.max(by: { $0.1 < $1.1 }) else { exit(1) }
print(best.0)
EOF
swiftc -o "$TMP/window-id" "$TMP/window-id.swift" 2>/dev/null

idle() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }

# shoot <name> <demo arguments>
shoot() {
    name=$1; shift
    until [ "$(idle)" -ge 20 ]; do sleep 2; done
    # open, not the binary: macOS gives a window of a background process no focus, and its switches then look off.
    # env -i: the app would else get the environment of the caller, an agent's tokens included.
    env -i open -n "$TMP/Rounds.app" --args --demo --demo-key "$@"
    until pid=$(pgrep -f "^$APP "); do sleep 0.1; done
    tries=0
    until "$TMP/window-id" "$pid" >/dev/null; do
        tries=$((tries + 1))
        # Up to 2 minutes: the demo of House Rules reads the whole temp folder of the user first, which can be large.
        if [ $tries -gt 480 ]; then echo "no window for $name" >&2; exit 1; fi
        sleep 0.25
    done
    # The slide, the page of the scene and the first frames of the glasses.
    sleep 3
    screencapture -x -o -l "$("$TMP/window-id" "$pid")" "$TMP/$name.png"
    kill "$pid"
    while kill -0 "$pid" 2>/dev/null; do sleep 0.1; done
    pid=""
    (cd website && node -e '
        const { createRequire } = require("node:module");
        const sharp = createRequire(require.resolve("blume/package.json"))("sharp");
        sharp(process.argv[1]).png({ palette: true, quality: 90, effort: 10 }).toFile(process.argv[2]);
    ' "$TMP/$name.png" "$OUT/$name.png")
    echo "website/public/screenshots/$name.png"
}

while read -r name args; do
    case " $* " in ("  "|*" $name "*) ;; (*) continue ;; esac
    # shellcheck disable=SC2086  # the demo arguments are words
    shoot "$name" $args </dev/null
done <<EOF
$SHOTS
EOF
