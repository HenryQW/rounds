#!/bin/sh
# Check that the beta steps of .github/workflows/release.yml and beta.yml never replace a newer build. It runs the text of
# each step in a temporary folder, with stand-ins for gh and git, so it reads and writes nothing on GitHub.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/bin"
for workflow in release beta; do
    awk '/- name: Publish the beta/ { step = 1 } step && text { print substr($0, 11) } step && /run: \|/ { text = 1 }' "$root/.github/workflows/$workflow.yml" > "$dir/$workflow.sh"
    grep -q "gh release upload beta" "$dir/$workflow.sh" || { echo "The beta step is not in $workflow.yml." >&2; exit 1; }
done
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
# check <workflow> <its version> <version on the Beta channel, none or error> <exit status> <number of uploads>
check() {
    rm -rf "$dir/work"; mkdir -p "$dir/work/build"; ln -s "$root/scripts" "$dir/work/scripts"; echo "$2" > "$dir/work/VERSION"; : > "$dir/log"
    echo new > "$dir/work/build/appcast.xml"
    status=0; (cd "$dir/work" && PATH="$dir/bin:$PATH" LOG="$dir/log" BETA="$3" GITHUB_REF_NAME="v$2" ROUNDS_VERSION="$2" ROUNDS_SHORT_VERSION="$2 beta" bash -e "$dir/$1.sh") > "$dir/out" 2>&1 || status=$?
    got="$status $(grep -c 'release upload beta' "$dir/log" || true) $(wc -l < "$dir/log" | tr -d ' ')"
    case "$got" in "$4 $5 0") [ "$5" = 0 ] ;; "$4 $5 "*) [ "$5" != 0 ] ;; *) false ;; esac ||
        { echo "beta step of $1.yml, version $2, with $3 on the channel: got [$got] (status, uploads, writes), want [$4 $5]" >&2; cat "$dir/out" >&2; exit 1; }
    # The feed of the channel, read for the compare, is never the feed that the step uploads.
    [ "$1" = release ] || grep -qx new "$dir/work/build/appcast.xml" || { echo "The beta step of $1.yml uploads the old feed." >&2; exit 1; }
}
check release 0.1.10 0.1.9.57 0 2
check release 0.1.10 0.1.10 0 2
check release 0.1.10 none 0 2
check release 0.1.10 0.1.10.1 0 0
check release 0.1.10 error 1 0
check beta 0.1.9.57 0.1.9.56 0 2
check beta 0.1.9.57 0.1.9.57 0 2
check beta 0.1.9.57 none 0 2
check beta 0.1.9.57 0.1.9.58 0 0
check beta 0.1.9.57 0.1.10 0 0
check beta 0.1.9.57 error 1 0
echo "The beta steps replace an older build, keep a newer one, and stop when GitHub does not answer."
