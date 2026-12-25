#!/bin/sh
# Fails if TAP_TOKEN (the release workflow's token for HenryQW/homebrew-tap) does not work, cannot write to the
# repository, or expires in fewer than <days> days. GitHub gives a token's expiry in the
# github-authentication-token-expiration header; a token without one does not expire.
# Usage: TAP_TOKEN=... scripts/check-tap-token.sh <days>
set -e
test -n "$TAP_TOKEN" || { echo "TAP_TOKEN is not set."; exit 1; }
TMP="$(mktemp -d)"
HEADERS="$TMP/headers"
trap 'rm -rf "$TMP"' EXIT
# -H @-: the token comes from stdin, so it is never in the arguments of a process.
# With no answer, the status is 000.
STATUS="$(printf 'Authorization: Bearer %s\n' "$TAP_TOKEN" | curl -sS -o /dev/null -D "$HEADERS" -w '%{http_code}' -H @- \
    -H "Accept: application/vnd.github+json" https://api.github.com/repos/HenryQW/homebrew-tap)" || true
case "$STATUS" in
    200) ;;
    401|403) echo "TAP_TOKEN cannot read HenryQW/homebrew-tap (HTTP $STATUS): make a new token and set the secret again."; exit 1 ;;
    *) echo "GitHub did not answer the check of TAP_TOKEN (HTTP $STATUS). Try again."; exit 1 ;;
esac
# The API reads a public repository with any token. A push shows the write access: GitHub answers its first request with
# 403 when the token cannot write, and a dry run sends nothing after that request. An own repository, because the checkout
# holds the token of the workflow. The first, empty helper removes the ones of the system, which could store the token.
# No Git config of the machine: a signing key or a hook there could stop the check.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q "$TMP/push"
git -C "$TMP/push" -c user.name=check -c user.email=check@localhost commit -q --allow-empty -m check
# shellcheck disable=SC2016 # Git runs the helper, which reads TAP_TOKEN from the environment
if ! LC_ALL=C GIT_TERMINAL_PROMPT=0 git -C "$TMP/push" -c credential.helper= \
    -c credential.helper='!f() { echo username=x-access-token; echo "password=$TAP_TOKEN"; }; f' \
    push --quiet --dry-run https://github.com/HenryQW/homebrew-tap.git HEAD:refs/heads/token-check 2> "$TMP/error"; then
    cat "$TMP/error"
    if grep -q "Authentication failed\|returned error: 40[13]" "$TMP/error"; then
        echo "TAP_TOKEN cannot write to HenryQW/homebrew-tap. Give the token write access to the contents, or make a new one and set the secret again."
    else echo "GitHub did not answer the dry-run push with TAP_TOKEN. Try again."; fi
    exit 1
fi
EXPIRY="$(sed -n 's/^github-authentication-token-expiration: *//Ip' "$HEADERS" | tr -d '\r')"
if [ -z "$EXPIRY" ]; then echo "TAP_TOKEN works and does not expire."; exit 0; fi
DAYS="$(python3 -c 'import sys, datetime as d; e = d.datetime.strptime(sys.argv[1].replace(" UTC", " +0000"), "%Y-%m-%d %H:%M:%S %z"); print((e - d.datetime.now(d.timezone.utc)).days)' "$EXPIRY")"
if [ "$DAYS" -lt "$1" ]; then
    echo "TAP_TOKEN expires on $EXPIRY, in $DAYS days: make a new token and set the secret again (website/docs/release.md)."
    exit 1
fi
echo "TAP_TOKEN works and expires on $EXPIRY, in $DAYS days."
