#!/bin/sh
# Check that the beta step of .github/workflows/release.yml never replaces a newer build. It runs the text of the step in
# a temporary folder, with stand-ins for gh and git, so it reads and writes nothing on GitHub.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/bin"
awk '/- name: Publish the beta/ { step = 1 } step && text { print substr($0, 11) } step && /run: \|/ { text = 1 }' "$root/.github/workflows/release.yml" > "$dir/step.sh"
grep -q "gh release upload beta" "$dir/step.sh" || { echo "The beta step is not in release.yml." >&2; exit 1; }
printf '#!/bin/sh\necho "git $*" >> "$LOG"\n' > "$dir/bin/git"
cat > "$dir/bin/gh" <<'EOF'
#!/bin/sh
case "$*" in
    "release view beta"*)
        case "$BETA" in none) echo "release not found" >&2; exit 1 ;; error) echo "HTTP 502" >&2; exit 1 ;; esac
        printf 'appcast.xml\nRounds-%s.dmg\n' "$BETA" ;;
    "release download beta"*)
        echo "<sparkle:version>$BETA</sparkle:version>" > build/beta/appcast.xml ;;
    "release download"*) touch build/Rounds.dmg build/appcast.xml ;;
    "release view"*) echo notes ;;
    *) echo "gh $*" >> "$LOG" ;;
esac
EOF
chmod +x "$dir/bin/gh" "$dir/bin/git"
# check <version on the Beta channel, none or error> <exit status> <number of uploads>; the release is 0.1.10
check() {
    rm -rf "$dir/work"; mkdir "$dir/work"; ln -s "$root/scripts" "$dir/work/scripts"; echo 0.1.10 > "$dir/work/VERSION"; : > "$dir/log"
    status=0; (cd "$dir/work" && PATH="$dir/bin:$PATH" LOG="$dir/log" BETA="$1" GITHUB_REF_NAME=v0.1.10 bash -e "$dir/step.sh") > "$dir/out" 2>&1 || status=$?
    got="$status $(grep -c 'release upload beta' "$dir/log" || true) $(wc -l < "$dir/log" | tr -d ' ')"
    case "$got" in "$2 $3 0") [ "$3" = 0 ] ;; "$2 $3 "*) [ "$3" != 0 ] ;; *) false ;; esac ||
        { echo "beta step with $1 on the channel: got [$got] (status, uploads, writes), want [$2 $3]" >&2; cat "$dir/out" >&2; exit 1; }
}
check 0.1.9.57 0 2
check 0.1.10 0 2
check none 0 2
check 0.1.10.1 0 0
check error 1 0
echo "The beta step replaces an older build, keeps a newer one, and stops when GitHub does not answer."
