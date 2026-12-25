#!/bin/sh
# Check that scripts/check-tap-token.sh refuses a token without write access, changes nothing and never shows the token.
# A stand-in for curl gives the API reply, and a local server answers Git as GitHub does: 403 to the first request of a
# push when the token cannot write. No request goes to GitHub, and the tokens are made up.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
dir=$(mktemp -d); server=""
trap '[ -z "$server" ] || { kill "$server"; wait "$server" 2>/dev/null || true; }; rm -rf "$dir"' EXIT
mkdir "$dir/bin"; git init -q --bare "$dir/tap.git"
cat > "$dir/server.py" <<'EOS'
import base64, http.server, subprocess, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, status, body=b"", **headers):
        self.send_response(status)
        for name, value in headers.items(): self.send_header(name.replace("_", "-"), value)
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        given = self.headers.get("Authorization", "")
        if self.path.startswith("/down/"): return self.reply(502)
        token = base64.b64decode(given[6:]).decode() if given.startswith("Basic ") else ""
        if token not in ("x-access-token:write-token", "x-access-token:read-token"):
            return self.reply(401, WWW_Authenticate='Basic realm="GitHub"')
        if not self.path.endswith("/info/refs?service=git-receive-pack") or token.endswith("read-token"):
            return self.reply(403, b"Write access to repository not granted.", Content_Type="text/plain")
        refs = subprocess.run(["git", "receive-pack", "--stateless-rpc", "--advertise-refs", sys.argv[1]], stdout=subprocess.PIPE, check=True).stdout
        self.reply(200, b"001f# service=git-receive-pack\n0000" + refs, Content_Type="application/x-git-receive-pack-advertisement")
    def do_POST(self):
        open(sys.argv[2] + "/posted", "w").close(); self.reply(500)
    def log_message(self, *args): pass
server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[2] + "/port.new", "w") as file: file.write(str(server.server_port))
import os; os.rename(sys.argv[2] + "/port.new", sys.argv[2] + "/port")
server.serve_forever()
EOS
python3 "$dir/server.py" "$dir/tap.git" "$dir" & server=$!
tries=0; until [ -e "$dir/port" ]; do tries=$((tries + 1)); [ "$tries" -lt 100 ] || { echo "The local server did not start." >&2; exit 1; }; sleep 0.1; done
cat > "$dir/bin/curl" <<'EOS'
#!/bin/sh
echo "curl $*" >> "$TRACE"
[ "$API" != 000 ] || { printf 000; exit 6; }
while [ $# -gt 0 ]; do case "$1" in -D) headers="$2" ;; esac; shift; done
printf 'HTTP/2 200\r\n%s' "$EXPIRY" > "$headers"; printf %s "$API"
EOS
chmod +x "$dir/bin/curl"
# A Git config that stops a commit: the check must not read the one of the runner.
printf '[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = false\n' > "$dir/config"
# check <token> <days> <expiry header or ""> <exit status> <text in the output> [<status of the API> [<folder of the Git server>]]
check() {
    : > "$dir/trace"
    # GIT_TRACE lists each process that Git starts, with its arguments.
    status=0; PATH="$dir/bin:$PATH" TAP_TOKEN="$1" EXPIRY="$3" TRACE="$dir/trace" GIT_TRACE="$dir/trace" GIT_CONFIG_GLOBAL="$dir/config" GIT_CONFIG_SYSTEM="$dir/config" API="${6-200}" \
        GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.http://127.0.0.1:$(cat "$dir/port")/${7-}.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/" \
        sh "$root/scripts/check-tap-token.sh" "$2" > "$dir/out" 2>&1 || status=$?
    [ "$status" = "$4" ] && grep -q "$5" "$dir/out" || { echo "token check ($1, $2 days): got exit $status, want $4 and \"$5\"" >&2; cat "$dir/out" >&2; exit 1; }
    if grep -q "$1" "$dir/out" "$dir/trace"; then echo "The token $1 is in the output or in the arguments of a process." >&2; exit 1; fi
    [ "${6-200}" != 200 ] || grep -q "built-in: git push" "$dir/trace" || { echo "The check did not ask Git." >&2; exit 1; }
    [ ! -e "$dir/posted" ] && [ -z "$(git --git-dir "$dir/tap.git" for-each-ref)" ] || { echo "The check wrote to the repository." >&2; exit 1; }
}
later="github-authentication-token-expiration: $(python3 -c 'import datetime as d; print((d.datetime.now(d.timezone.utc) + d.timedelta(days=10, hours=1)).strftime("%Y-%m-%d %H:%M:%S UTC"))')"
check read-token 0 "" 1 "cannot write to HenryQW/homebrew-tap"
check bad-token 0 "" 1 "cannot write to HenryQW/homebrew-tap"
check bad-token 0 "" 1 "make a new token" 401
# Only a refused token is a reason to change it.
unchanged() { if grep -q "new token\|new one\|cannot write" "$dir/out"; then echo "A failure of GitHub or the network blames the token." >&2; cat "$dir/out" >&2; exit 1; fi; }
check write-token 0 "" 1 "did not answer.*Try again" 000; unchanged
check write-token 0 "" 1 "did not answer.*Try again" 502; unchanged
check write-token 0 "" 1 "did not answer.*Try again" 200 down/; unchanged
check write-token 0 "" 0 "works and does not expire"
check write-token 0 "$later" 0 "works and expires"
check write-token 30 "$later" 1 "in 10 days: make a new token"
echo "The token check needs write access, writes nothing and never shows the token."
