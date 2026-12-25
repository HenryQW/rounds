#!/bin/sh
# Check that the publish step of .github/workflows/release.yml never shows a release without its two files, and that it
# works again after a run that stopped halfway. It runs the text of the step in a temporary folder, with a stand-in for
# gh that keeps the release in a folder, so it reads and writes nothing on GitHub.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/bin"
awk '/- name: / { step = /Publish the release/; text = 0 } text { print substr($0, 11) } step && /run: \|/ { text = 1 }' "$root/.github/workflows/release.yml" > "$dir/step.sh"
grep -q "gh release create" "$dir/step.sh" || { echo "The publish step is not in release.yml." >&2; exit 1; }
# The release is the folder $RELEASE: its files, and "draft" while it is not public. As the real gh, create makes a draft,
# uploads the files, then makes it public, and an upload that fails leaves no release.
cat > "$dir/bin/gh" <<'EOS'
#!/bin/sh
set -eu
if [ "$1 $2" = "release list" ]; then
    case "$*" in *--exclude-drafts*--exclude-pre-releases*) ;; *) echo "The list has drafts or betas." >&2; exit 1 ;; esac
    [ "$OTHERS" != error ] || { echo "HTTP 502" >&2; exit 1; }
    printf '%s\n' $OTHERS; exit 0
fi
[ "$1 $3" = "release v0.1.10" ] || { echo "Not expected: gh $*" >&2; exit 1; }
command="$2"; shift 3
files() { for arg in "$@"; do case "$arg" in build/Rounds.dmg|build/appcast.xml) echo "${arg#build/}" ;; esac; done; }
case "$command" in
    view) [ -d "$RELEASE" ] || { echo "release not found" >&2; exit 1; } ;;
    create)
        [ ! -d "$RELEASE" ] || { echo "a release with the same tag name already exists" >&2; exit 1; }
        [ "$UPLOAD" = ok ] || [ -z "$(files "$@")" ] || exit 1
        mkdir "$RELEASE"; for name in $(files "$@"); do echo new > "$RELEASE/$name"; done ;;
    upload)
        # As the real gh, --clobber deletes the old file before the new one goes up.
        for name in $(files "$@"); do
            [ ! -e "$RELEASE/$name" ] || case " $* " in *" --clobber "*) rm "$RELEASE/$name" ;; *) exit 1 ;; esac
        done
        [ -e "$RELEASE/draft" ] || echo "upload to a public release" >> "$LOG"
        [ "$UPLOAD" = ok ] || exit 1
        for name in $(files "$@"); do echo new > "$RELEASE/$name"; done ;;
    edit)
        case " $* " in
            *" --draft "*) touch "$RELEASE/draft" ;;
            *" --draft=false "*) rm -f "$RELEASE/draft"; case " $* " in *" --latest=false "*) ;; *) echo v0.1.10 > "$LATEST_FILE" ;; esac ;;
        esac ;;
    *) echo "Not expected: gh release $command" >&2; exit 1 ;;
esac
# A public release always has both files, except one that a stopped run left behind.
if [ -d "$RELEASE" ] && [ ! -e "$RELEASE/draft" ] && [ "$LEFT" = no ]; then
    [ -e "$RELEASE/Rounds.dmg" ] && [ -e "$RELEASE/appcast.xml" ] || echo "public without its files after: $command" >> "$LOG"
fi
EOS
chmod +x "$dir/bin/gh"
# check <the release before: no, or its files> <upload: ok or fails> <exit status> <the release after> [<the other public
# releases, or error> [<the latest release after>]]
check() {
    rm -rf "$dir/release"; : > "$dir/log"; echo before > "$dir/latest"; left=no
    if [ "$1" != no ]; then
        mkdir "$dir/release"; for name in $1; do [ "$name" = none ] || echo old > "$dir/release/$name"; done
        case " $1 " in *" draft "*) ;; *) left=yes ;; esac
    fi
    status=0; PATH="$dir/bin:$PATH" RELEASE="$dir/release" UPLOAD="$2" LEFT="$left" LOG="$dir/log" OTHERS="${5-v0.1.9}" LATEST_FILE="$dir/latest" GITHUB_REF_NAME=v0.1.10 VERSION=0.1.10 bash -e "$dir/step.sh" > "$dir/out" 2>&1 || status=1
    got="$status $(if [ -d "$dir/release" ]; then cd "$dir/release"; for name in *; do [ ! -e "$name" ] || printf '%s=%s ' "$name" "$(cat "$name")"; done; else echo no; fi)$(cat "$dir/log")"
    [ "$got" = "$3 $4" ] || { echo "publish step (before: $1, upload: $2): got [$got] want [$3 $4]" >&2; cat "$dir/out" >&2; exit 1; }
    [ -z "${6-}" ] || [ "$(cat "$dir/latest")" = "$6" ] || { echo "publish step (before: $1, others: $5): the latest release is $(cat "$dir/latest"), want $6" >&2; exit 1; }
}
both="Rounds.dmg=new appcast.xml=new "
check no ok 0 "$both"
check no fails 1 no
check none ok 0 "$both"
check Rounds.dmg ok 0 "$both"
check "Rounds.dmg appcast.xml" ok 0 "$both"
# A public release goes back to a draft for the upload, so a failed one leaves the links on the release before it.
check "Rounds.dmg appcast.xml" fails 1 "draft= "
check "Rounds.dmg appcast.xml" ok 0 "$both" "v0.1.9" v0.1.10
check "Rounds.dmg appcast.xml" ok 0 "$both" "v0.1.11 v0.1.9" before
check "Rounds.dmg appcast.xml" ok 1 "Rounds.dmg=old appcast.xml=old " error
check "draft" ok 0 "$both" "" v0.1.10
check "draft" ok 0 "$both"
check "draft Rounds.dmg" ok 0 "$both"
echo "A release is public only with its two files, and a run after a stopped one completes it."
