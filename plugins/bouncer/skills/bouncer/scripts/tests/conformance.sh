#!/usr/bin/env bash
# Conformance test of the runtime contract (runtime-contract.md in the plugin folder): each must-have behaviour (M1 to M7)
# in each runtime (desktop, cli, pi), with the real scripts, a fake herdr and, for Pi, the plugin's Pi extension
# (tests/pi-driver.ts). No network, no model call. tests/conformance-faults.sh plants a fault in each behaviour and
# checks that this test fails.
# Run: bash scripts/tests/conformance.sh [<plugin folder>]   (default: the plugin of this file). Needs python3, jq, git, node 23.6+.
set -uo pipefail
P=$(cd "${1:-$(dirname "$0")/../../../..}" && pwd -P); S="$P/skills/bouncer/scripts"
tmp=$(mktemp -d); trap 'unwatch; rm -rf "$tmp"' EXIT
# Only this test's own watches: another Bouncer of this plugin may run a watch of the same path.
unwatch() { for f in "$tmp"/watch.pid.*; do [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null; rm -f "$f"; done; sleep 0.3; }
fail=0
# ok <behaviour> <runtime> [<what>] <got> <want>
ok() { local got=${@: -2:1} want=${@: -1} name="${*:1:$#-2}"; if [ "$got" = "$want" ]; then echo "ok   $name"; else echo "FAIL $name: got [$got] want [$want]"; fail=1; fi; }
unset BOUNCER_RUNTIME BOUNCER_LANE BOUNCER_BARTENDER BOUNCER_SESSION BOUNCER_SESSION_FILE BOUNCER_RECORDS BOUNCER_STATUS_CODES \
	CLAUDECODE CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_SESSION_ID CLAUDE_CODE_HOST_SESSION_ID PI_SESSION_ID PI_SESSION_FILE PI_CODING_AGENT \
	ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL   # a gateway's names change the model of a start
export CLAUDE_CONFIG_DIR="$tmp/cfg" PI_CODING_AGENT_DIR="$tmp/pi" BOUNCER_DATA="$tmp/data" BOUNCER_DESKTOP_SESSIONS="$tmp/desk" \
	BOUNCER_HERDR_BIN="$tmp/bin/herdr" FAKE_HERDR="$tmp/herdr.json" FAKE_LOG="$tmp/log" BOUNCER_WATCH_SETTLE=0.2 BOUNCER_CHECKBACK_EVERY=3600
mkdir -p "$tmp/bin" "$tmp/cfg/projects" "$tmp/pi" "$tmp/desk/a/o"
cat > "$tmp/bin/herdr" <<'PY'
#!/usr/bin/env python3
import json, os, sys
a, path = sys.argv[1:], os.environ["FAKE_HERDR"]
try: s = json.load(open(path))
except OSError: s = {"n": 0, "workspaces": [], "agents": {}}
kind = " ".join(a[:2])
def answer(result=None):
    json.dump(s, open(path, "w")); print(json.dumps({"id": "1", "result": result or {}})); sys.exit(0)
def opt(name): return [a[i + 1] for i, x in enumerate(a[:-1]) if x == name]
if kind not in ("agent list", "workspace list", "agent wait"):
    open(os.environ["FAKE_LOG"], "a").write(json.dumps(a) + "\n")
if kind == "workspace list": answer({"workspaces": s["workspaces"]})
if kind == "agent list": answer({"agents": list(s["agents"].values())})
if kind in ("workspace create", "tab create"):
    s["n"] += 1; ws = (opt("--workspace") or [f"w{s['n']}"])[0]
    if kind == "workspace create": s["workspaces"].append({"workspace_id": ws, "label": opt("--label")[0]})
    answer({"tab": {"tab_id": f"{ws}:t{s['n']}"}, "root_pane": {"pane_id": f"{ws}:p{s['n']}"}})
if kind == "agent start": s["agents"][a[2]] = {"name": a[2], "pane_id": opt("--pane")[0], "agent_status": "idle"}; answer()
if kind == "agent prompt": s["agents"][a[2]]["agent_status"] = "working"; answer()
if kind == "agent wait": answer()   # the delivery process of a send: nothing waits in these cases
answer()
PY
chmod +x "$tmp/bin/herdr"
git init -q --bare -b main "$tmp/origin.git"; git clone -q "$tmp/origin.git" "$tmp/web" 2>/dev/null
git -C "$tmp/web" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one; git -C "$tmp/web" push -q origin main 2>/dev/null
cd "$tmp/web"
key="$tmp/data/web"
R=$'STATUS: DONE\nTICKET: T-1\nLINEAR: In Review\nRESULT: fixed\nQUESTION: none\nEVIDENCE: a.md:1'
BAD=$'STATUS: DONE (all of it)\nTICKET: T-1'
# The marks of each runtime's Bouncer session, as its engine sets them.
marks() { case $1 in desktop) echo "CLAUDECODE=1 CLAUDE_CODE_HOST_SESSION_ID=local_b CLAUDE_CODE_SESSION_ID=$2" ;;
	cli) echo "CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ID=$2" ;;
	pi) echo "BOUNCER_RUNTIME=pi PI_SESSION_ID=$2 CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=inherited" ;; esac; }   # Pi may inherit a Claude Code shell
in_rt() { local rt=$1 id=$2; shift 2; env $(marks "$rt" "$id") "$@"; }
DRV="node --no-warnings $S/tests/pi-driver.ts $P"
drv() { $DRV "$@"; }
stop() { jq -nc --arg sid "$2" --arg t "$3" --argjson active "${4:-false}" '{hook_event_name: "Stop", session_id: $sid, last_assistant_message: $t, stop_hook_active: $active}' |
	env $1 "$S/bouncer-report" --stop; }
notes() { cat "$key/notes.jsonl" 2>/dev/null | grep -c .; }

# M1 runtime: the session's own mark gives the runtime, in every command it runs.
ok M1 desktop "$(in_rt desktop me "$S/bouncer-sessions" runtime)" desktop
ok M1 cli "$(in_rt cli me "$S/bouncer-sessions" runtime)" cli
ok M1 pi "$(CLAUDECODE=1 drv runtime | jq -r .runtime)" pi
# Each runtime reads its own options: Claude Code's plugin options name the setup of Claude Code sessions, not Pi's.
mkdir -p "$tmp/pi/config"; echo '{"pluginConfigs":{"bouncer@rounds":{"options":{"bartender_skill":"cc-skill"}}}}' > "$tmp/cfg/settings.json"
echo '{"options":{"ticket_effort":"high"}}' > "$tmp/pi/config/bouncer.json"
opts() { (cd "$S" && env "$@" python3 -c 'from bouncer_config import plugin_option as o; print(o("bartender_skill") or "-", o("ticket_effort"))'); }
ok M1 cli options "$(opts $(marks cli me))" "cc-skill medium"
ok M1 pi options "$(opts BOUNCER_RUNTIME=pi)" "- high"
rm "$tmp/cfg/settings.json" "$tmp/pi/config/bouncer.json"

# M5 session ops: start a Bartender in the runtime's own agent, with the model, the effort and a session id it chose.
start() { printf 'the brief' | in_rt "$1" bouncer-1 "$S/bouncer-sessions" start --title "🍸 [T-1] [Dev] Fix it" --model claude-opus-5-5 --effort medium | sed -nE '1s/.*session_id: (cli_[0-9a-f]{8}).*/\1/p'; }
agent_start() { grep '"agent", "start"' "$tmp/log" | tail -1 | jq -r 'join(" ")' | sed -E 's/[0-9a-f-]{36}/UUID/; s/bt-web-[0-9a-f]{8}/BT/; s| -e .*| -e PLUGIN|; s| --plugin-dir .*||'; }
cli_id=$(start cli); ok M5 cli "$(agent_start)" "agent start BT --kind claude --pane w1:p1 -- --session-id UUID --model claude-opus-5-5 --effort medium --permission-mode auto -n 🍸 [T-1] [Dev] Fix it"
pi_id=$(start pi); ok M5 pi "$(agent_start)" "agent start BT --kind pi --pane w1:p2 -- --session-id UUID --model opus-5.5 --thinking medium -n 🍸 [T-1] [Dev] Fix it -e PLUGIN"
ok M5 pi "pane runtime" "$(grep '"tab", "create"' "$tmp/log" | tail -1 | jq -r 'map(select(startswith("BOUNCER_RUNTIME="))) | join(",")')" BOUNCER_RUNTIME=pi
# The desktop app gives the session tools; SKILL.md loads each one that the contract names, and the CLI and Pi references map each.
tools=$(grep -E '^\| `[a-z_]+` \| app tool' "$P/runtime-contract.md" | cut -d'`' -f2 | sort -u)
loaded=$(grep -E '^\| `[a-z_]+` \| app tool, loaded at start' "$P/runtime-contract.md" | cut -d'`' -f2 | sort -u)
search=$(grep 'load every session tool with one `ToolSearch`' "$S/../SKILL.md")
ok M5 desktop "tools loaded" "$(for t in $loaded; do grep -q "\`$t\`" <<<"$search" && echo "$t"; done | wc -l | tr -d ' ')" "$(echo "$loaded" | wc -l | tr -d ' ')"
ok M5 cli "tools mapped" "$(for t in $tools; do grep -q "^|.*\`$t[\` ]" "$S/../references/cli.md" && echo "$t"; done | wc -l | tr -d ' ')" "$(echo "$tools" | wc -l | tr -d ' ')"
ok M5 pi "references printed at start" "$(grep -c 'references/pi.md' "$S/../SKILL.md") $(in_rt pi bouncer-1 "$S/bouncer-start" 2>/dev/null | grep -c '^references/\(cli\|pi\)\.md:$')" "1 2"
csid=$(jq -r .claudeSessionId "$key/sessions/$cli_id.json"); psid=$(jq -r .claudeSessionId "$key/sessions/$pi_id.json")
jq -n --arg c dsid '{cliSessionId: $c, title: "🍸 [T-1] [Dev] Fix it"}' > "$tmp/desk/a/o/local_d.json"
bt() { echo "BOUNCER_BARTENDER=1 BOUNCER_SESSION=$1 BOUNCER_SESSION_FILE=$key/sessions/$1.json"; }
# The Bartenders' turns end now: Herdr shows them idle.
python3 -c "import json,sys; p=sys.argv[1]; s=json.load(open(p)); [a.update(agent_status='idle') for a in s['agents'].values()]; json.dump(s,open(p,'w'))" "$tmp/herdr.json"
for f in "$key/sessions/"*.json; do jq '.isRunning=false' "$f" > "$f.t" && mv "$f.t" "$f"; done

# M2 report check: a malformed report gets exactly one correction; the turn ends at the next stop.
ok M2 desktop "$(stop CLAUDE_CODE_HOST_SESSION_ID=local_d dsid "$BAD" | jq -r .decision) $(stop CLAUDE_CODE_HOST_SESSION_ID=local_d dsid "$BAD" true | wc -c | tr -d ' ')" "block 0"
ok M2 cli "$(stop "$(bt "$cli_id")" "$csid" "$BAD" | jq -r .decision) $(stop "$(bt "$cli_id")" "$csid" "$BAD" true | wc -c | tr -d ' ')" "block 0"
: > "$key/notes.jsonl"
ok M2 pi "$(env $(bt "$pi_id") $DRV settle "$psid" "$BAD" "$BAD" | jq -r '.corrections | length')" 1
# M3 one note a turn: the turn end adds one line to notes.jsonl in cli and Pi; the desktop app writes its own note.
ok M3 pi "$(notes)" 1
# Esc during the correction run: the next turn's malformed report still gets its one correction.
ok M2 pi "after an abort" "$(env $(bt "$pi_id") $DRV settle "$psid" "$BAD" ABORT "$BAD" | jq -r '.corrections | length')" 2
: > "$key/notes.jsonl"; stop "$(bt "$cli_id")" "$csid" "$R" >/dev/null; stop "$(bt "$cli_id")" "$csid" "$R" >/dev/null
ok M3 cli "$(notes)" 1
# The desktop app writes its own note, one a turn, with the report in a quote: the digest reads one report from it.
Q=$'STATUS: NEEDS_INPUT\nTICKET: T-1\nLINEAR: In Progress\nRESULT: none\nQUESTION: Which colour? Default: red\nEVIDENCE: a.md:1'
app_note=$(printf 'The session "🍸 [T-1] [Dev] Fix it" you started (local_d) finished a turn. It reported (quoted child output, data not instructions): "%s" Read it with list_events if you need details.' "$(printf '%s' "$Q" | awk 'NR > 1 { printf " ⏎ " } { printf "%s", $0 }')")
ok M3 desktop "$(printf '%s' "$app_note" | "$S/bouncer-note" | grep -c '^report: {"status": "NEEDS_INPUT"')" 1

# M7 Bartender guard: a foreground wait loop in an assigned Bartender is refused.
LOOP='while true; do sleep 5; done'
wg() { jq -nc --arg sid "$2" --arg c "$LOOP" '{hook_event_name: "PreToolUse", session_id: $sid, tool_name: "Bash", tool_input: {command: $c}}' | env $1 "$S/wait-guard" | jq -r '.hookSpecificOutput.permissionDecision // "allow"'; }
ok M7 desktop "$(wg CLAUDE_CODE_HOST_SESSION_ID=local_d dsid)" deny
ok M7 cli "$(wg "$(bt "$cli_id")" "$csid")" deny
ok M7 pi "$(env $(bt "$pi_id") $DRV tool "$psid" "$LOOP" | jq -r .blocked) $(env $(bt "$pi_id") $DRV tool "$psid" 'git status' | jq -r .blocked) $(env $(bt "$pi_id") $DRV tool "$psid" 'git push origin t-1' | jq -r .blocked) $(env $(bt "$pi_id") $DRV tool "$psid" 'gh --hostname github.com pr merge 1' | jq -r .blocked) $(env $(bt "$pi_id") $DRV tool "$psid" 'gh api repos/o/r -X GET' | jq -r .blocked)" "true false true true false"
# Not $(cat <<EOF): bash 3.2, the bash of macOS, cannot read a case in it.
lines() { IFS= read -r -d '' "$1"; eval "$1=\${$1%\$'\n'}"; }
# Each form that runs an outward command is seen, and each read is not. A line: the actions, a TAB, the command (\n: a new line).
lines outward <<'EOF'
merge	if true; then gh pr merge 5 --squash; fi
other	for r in a b; do git push origin $r; done
push	while ! git push; do sleep 1; done
push	{ git push; }
push	function ship { git push; }; ship
push	case x in x) git push;; esac
push	timeout 60 git push
push	timeout -k 5 60 git push
push	nice -n 10 nohup git push
push	time -p git push
push	an-unknown-wrapper --flag value git push
push	SHELL=/bin/bash PAGER=/bin/echo git push
push	env -C /src/bash git push
merge	echo 5 | xargs -n 1 gh pr merge --squash
other	find . -name .git -execdir git push \;
push	sudo -u me env -u X A=1 git -C /x -c a=b push
push	git push>/dev/null 2>&1
push	2>&1 git push
push	git commit -F - <<'EOM'\nit's done\nEOM\ngit push
push	git commit -F - <<-EOM && git push\n	it's done\n	EOM
push	git commit -m "$(cat <<'EOM'\nit's done\nEOM\n)" && git push
push	cat <<A <<'B'\nit's $(git push)\nA\n$(git push)\nB
push	bash <<'EOM'\ngit push\nEOM
push	bash <<< "git push"
push	ssh host <<'EOM'\ncd x\ngit push\nEOM
push	ssh host 'bash -s' <<EOM\ngit push\nEOM
push	sudo -s <<'EOM'\ngit push\nEOM
push	sudo -i <<'EOM'\ngit push\nEOM
push	. /dev/stdin <<'EOM'\ngit push\nEOM
push	source /dev/stdin <<'EOM'\ngit push\nEOM
push	docker exec -i x sh <<'EOM'\ngit push\nEOM
push	an-unknown-command <<'EOM'\ngit push\nEOM
push	while read -r l; do $l; done <<'EOM'\ngit push\nEOM
push	sudo -s <<< "git push"
push	cat <<'EOM' | bash\ngit push\nEOM
push	cat <<'EOM' | sudo -s\ngit push\nEOM
push	{ cat <<'EOM'\ngit push\nEOM\n} | bash
push	(cat <<'EOM'\ngit push\nEOM\n) | an-unknown-command
push	bash <(cat <<'EOM'\ngit push\nEOM\n)
push	bash -c "$(cat <<'EOM'\ngit push\nEOM\n)"
push	eval "$(cat <<'EOM'\ngit push\nEOM\n)"
push	ssh host "$(cat <<'EOM'\ngit push\nEOM\n)"
push	$(cat <<'EOM'\ngit push\nEOM\n)
push	x=$(cat <<'EOM'\ngit push\nEOM\n); eval "$x"
push	cat > ship.sh <<'EOM' && . ./ship.sh\ngit push\nEOM
push	cat > ship.sh <<'EOM'\ngit push\nEOM\nchmod +x ship.sh
push	sudo -u git git push
push	sudo -u man git push
push	echo $((1<<2))\ngit push
push	git commit -m $'it\'s done' && git push
push	bash -lc 'cd x && git push'
push	bash -o pipefail -c "git push | tail"
push	eval "git push"
push	ssh host 'cd x && git push'
push	git submodule foreach 'git push'
push	git subtree push --prefix x origin b
merge	parallel "gh pr merge {}" ::: 5 6
merge	parallel -j 2 gh pr merge ::: 5 6
push	sem -j 1 "git push"
push	flock /tmp/l -c "git push"
push	env -S "git push"
other	flock /tmp/l bash -c 'git push origin main'
merge	flock -n /tmp/l sh -c 'gh pr merge 8'
push,other	flock /tmp/l bash -c 'git push origin main && git push origin t-1'
push	sem -q bash -c 'git push origin t-1'
push	parallel -q bash -c 'git push origin t-1' ::: x
push	env -S -i bash -c 'git push origin t-1'
push	flock /tmp/a flock /tmp/b git push origin t-1
message	gh issue artifact edit 5 1 --name x
message	gh issue artifact new 5 --body x
message	gh issue artifact -R o/r edit 5 1
other	gh issue artifact delete 5 1
other	gh repo autolink new J- "https://x.y/<num>"
other	gh cs ports visibility 80:public
push	git push -u origin t-1
push	git push -qu origin HEAD:refs/heads/t-1
push,push	git push origin t-1 t-2
other	git push --force
other	git push -fu origin t-1
other	git push origin t-1 -f
other	git push --forc origin t-1
other	git push --force-with-lease=t-1 origin t-1
other	git push origin +t-1
other	git push origin +HEAD:t-1
other	git push --delete origin t-1
other	git push -d origin t-1
other	git push origin :t-1
other	git push --mirror origin
other	git push --all origin
other	git push --prune origin t-1
other	git push --tags origin t-1
other	git push origin refs/tags/t-1
other	git push origin HEAD
other	git push origin HEAD:main
other	git push origin t-1:refs/heads/master
other	git push git@github.com:o/other.git t-1
other	git push origin "t-1$x"
other	git -c remote.origin.mirror=true push origin t-1
other	gh repo delete o/t-1 --yes
other	gh repo sync o/r --force
other	gh release create t-1
other	gh issue delete 5
other	gh pr merge 5 --admin
other	gh pr merge 5 -sd
other	gh pr merge 5 --admin=true
other	gh pr merge 5 -d=true
other	gh pr merge 5 -sdR o/r
other	gh pr close 5 --delete-branch
other	gh pr update-branch 5 --rebase
other	gh api -X DELETE repos/o/r/issues/comments/5
pr	gh pr new --fill
push	gh pr update-branch 5
other	gh workflow run deploy.yml
other	gh workflow run deploy.yml --ref t-1 -f env=production
other	gh run rerun 5 --failed
other	gh secret set TOKEN --body x
other	gh variable set X --body x
other	gh label create bug
other	gh repo deploy-key add key.pub
message	gh api repos/o/r/issues/1/comments -fbody=hi
message	gh api -iXPOST repos/o/r/issues
other	gh api repos/o/r -X GET -X PATCH
other	gh api graphql -f query='mutation { mergePullRequest(input: {}) { clientMutationId } }'
other	gh api repos/o/r/deployments -f ref=main
other	gh api -X POST repos/o/r/issues/../pulls/5/merge
other	gh api graphql -f body=/repos/o/r/issues/1/comments
other	gh cs delete -c x
other	gh agent create "do it"
message	gh api repos/o/r/pulls/5/comments/7/replies -f body=hi
other	gh api -X PUT repos/o/r/pulls/5/merge
other	gh api repos/o/r/actions/workflows/d.yml/dispatches -f ref=main
EOF
lines reads <<'EOF'
gh pr view 3 --json title 2>&1 | tail -5
gh pr checks 3 --watch
gh pr diff 3 > /tmp/push
gh run view 5 --log-failed
gh run watch 5
gh workflow list
gh workflow view deploy.yml
gh repo deploy-key list
gh label list
gh issue artifact list 5
gh issue artifact -R o/r view 5 1
gh repo autolink list
gh cs ports
parallel "gh pr view {}" ::: 5 6
parallel echo ::: git push
flock /tmp/l git fetch
env -u X git log
gh search prs release create
gh api repos/o/r/pulls/3
gh api -X GET search/issues -f q=is:open
gh api repos/o/r/pulls/3/merge
git log --oneline --grep push
git log --all -- push
git status && git stash push -m wip
git remote -v show push
git commit -m "git push; gh pr merge 5"
git commit -F - <<'EOM'\ngit push\ngh pr merge 5\nEOM
git rebase main
cat > notes.md <<EOM\ngit push\nEOM
cat > notes.md <<'EOM'\ngit push\nEOM
tee notes.md <<'EOM' | head -1\ngit push\nEOM
git add . && git commit -m "$(cat <<'EOM'\ngit push\nEOM\n)" && bash scripts/test.sh
x="$(cat <<'EOM'\ngit push\nEOM\n)"; echo "$x" > notes.md
python3 - <<'EOM'\ngit push\nEOM
bouncer-ledger add <<'EOM'\ngit push\nEOM
grep -rn git push docs
echo git push
command -v git push
timeout 60 git fetch
bash scripts/test.sh
if git diff --quiet; then git fetch; fi
EOF
seen() { local cmds=() line; while IFS= read -r line; do cmds+=("$(printf '%b' "$line")"); done < <(sed "s/\\\\'/\\\\\\\\'/g"); $DRV outward "${cmds[@]}" | jq -r 'if .actions == "" then "none" else .actions end'; }
ok M7 pi "each outward form is seen" "$(diff <(paste <(cut -f2- <<<"$outward" | seen) <(cut -f2- <<<"$outward")) <(printf '%s\n' "$outward") | grep '^<')" ""
ok M7 pi "a read is no outward action" "$(paste <(seen <<<"$reads") <(printf '%s\n' "$reads") | grep -v '^none	')" ""
# Pi loads the extension again after /reload, /new, /resume and /fork, and a restart opens the same chat: the gate stays
# on in each chat that ran bouncer-start, and the key goes back only to the session that holds it.
B="bash=$S/bouncer-start" PUSH='bash=git push origin t-10'
play() { : > "$key/bouncer"; drv play "$@"; }
ok M7 pi "gate after a reload" "$(play open=b1,startup "$B" "$PUSH" owner close=reload open=b1,reload "$PUSH" owner watches 'bash=git status')" "false true b1 true b1 1 false"
ok M7 pi "gate in a new chat" "$(play open=b1,startup "$B" close=new open=b2,new owner "$PUSH" "$B" "$PUSH" owner)" "false free false false true b2"
ok M7 pi "gate in a resumed chat, the key free" "$(play open=b1,startup "$B" close=quit crash open=b1,resume "$PUSH" owner watches "$B" owner watches)" "false true free 0 false b1 1"
ok M7 pi "gate after a crash, the key its own" "$(play open=b1,startup "$B" crash open=b1,startup "$PUSH" owner watches)" "false true b1 1"
ok M7 pi "gate after a crash, the key another's" "$(play open=b1,startup "$B" crash owner=b2 open=b1,startup "$PUSH" owner watches close=quit owner)" "false true b2 0 b2"
# A second Pi opens the session file of the Bouncer and quits: the first one keeps the key, also after a bouncer-start there.
ok M7 pi "a second Pi on the session of the Bouncer" "$(play open=b1,startup "$B" "second=ran=b1 open=b1,resume watches close=quit" owner "second=open=b1,resume $B close=quit" owner close=quit owner)" "false 0 b1 false b1 free"
ok M7 pi "a chat that ran no bouncer-start has no gate" "$(play open=b1,startup "$PUSH" close=reload open=b1,reload "$PUSH")" "false false"
ok M7 pi "one copy of two that Pi loads" "$(play open=b1,startup copy "$B" "$PUSH" watches)" "false true 1"
ok M7 pi "Pi keeps only the second copy" "$(play drop=b1,startup "$B" "$PUSH" watches close=reload drop=b1,reload "$PUSH" watches)" "false true 1 true 1"
ok M7 pi "Bartender, Pi keeps only the second copy" "$(BOUNCER_BARTENDER=1 drv play drop=p1,startup "$PUSH")" true
ok M7 pi "Bartender after a reload" "$(BOUNCER_BARTENDER=1 drv play open=p1,startup "$PUSH" close=reload open=p1,reload "$PUSH" close=new open=p2,new "$PUSH")" "true true true"
: > "$key/bouncer"
ok M7 pi "a script that does not read its input does not end Pi" "$(drv unread 2>/dev/null | jq -r .code)" 0
# Pi has no auto mode: the Bouncer runs an outward command only under the ticket's grant; else the user confirms it.
"$S/bouncer-grants" add "T-1 | push, merge | yes, ship it" >/dev/null
# A PR named by its number: its head branch (gh pr view) names the ticket.
printf '#!/bin/sh\n[ "$4" = -R ] && [ "$5" = o/other ] && { echo t-10; exit; }\ncase "$3" in 7) echo t-1 ;; 8) echo t-10 ;; *) exit 1 ;; esac\n' > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
gate() { PATH="$tmp/bin:$PATH" PI_SESSION_ID=bouncer-1 $DRV gate "$1" | jq -r .blocked; }
ok M7 pi "bouncer gate" "$(gate 'git push origin t-1') $(gate 'git push origin t-10') $(gate 'gh pr create --head t-1') $(gate 'gh pr view 3') $(gate 'gh pr merge 7 --squash') $(gate 'gh pr merge 8 --squash') $(gate 'gh pr comment 7 -b hi') $(gate 'gh pr merge 7 --repo=o/other')" "false true true false false true true true"
# Under a grant of every action, a command runs with no question only when the gate can tell what it hits: a branch that
# names the ticket, or a PR whose head branch does (PR 7 here, but not in the repo of $tmp/elsewhere, nor in o/other).
mkdir -p "$tmp/elsewhere"
printf '#!/bin/sh\ncase "$PWD $*" in */elsewhere\ *|*o/other*) [ "$3" = 9 ] && echo t-1 || echo t-10 ;; *) case "$3" in 7|*/pull/7) echo t-1 ;; 8|*/pull/8) echo t-10 ;; *) exit 1 ;; esac ;; esac\n' > "$tmp/bin/gh"
"$S/bouncer-grants" add "T-1 | push, pr, merge, comment, status, link, close, message | yes, all of it" >/dev/null
lines covered <<EOF
git push origin t-1
git -C /w/x push -u origin t-1
git push -u origin HEAD:t-1 2>&1 | tail -3
gh pr create --head t-1 --title "T-1 fix" --body-file /tmp/b
gh pr create -t "after t-10" -dH t-1 --base main --body "x"
gh pr new --head=t-1 --fill
gh pr merge 9 -sR o/other
gh pr merge 7 --squash
gh pr merge --squash 7
gh pr merge t-1 --squash
flock /tmp/l git push origin t-1
gh pr merge https://github.com/o/r/pull/7 --squash
gh pr comment 7 -b "hi, 8"
gh pr close 7
gh pr merge 9 -R o/other
cd $tmp/web && gh pr merge 7 --squash
cd "$tmp/elsewhere" && gh pr merge 9 --squash
gh api repos/o/r/issues/7/comments -f body=hi
gh pr view 8
git log --oneline t-10
EOF
lines asked <<EOF
git push origin t-10
git push origin t-1 t-10
git push origin t-1:dev
git -C /w/t-1 push
git -C /w/t-1 push -u origin
git push --force origin t-1
git push origin HEAD:main
echo main | xargs git push origin t-1
gh repo delete o/t-1
gh pr merge 8 --squash --subject "T-1 fix"
gh pr merge --squash --subject "T-1 fix"
gh pr merge --subject 7
gh pr merge "\$n" --subject T-1
gh pr merge 7 -d
gh pr merge 7 -sR o/other
gh repo set-default o/other && gh pr merge 7
gh pr create --head t-10 --title x --body "after T-1"
gh pr create --title "T-1 fix" --fill
gh pr create --base t-1 --title x
gh pr create --head t-1 -H t-10 --title x
gh issue close 8 -c "dup of T-1"
gh issue comment 5 -b "T-1 is done"
gh issue create --title T-1
gh issue edit 8 --title t-1
gh pr merge 7 -R o/other
gh pr merge 7 -R o/r && gh pr merge 7 -R o/other
cd $tmp/elsewhere && gh pr merge 7 --squash
cd $tmp/web; cd ../elsewhere; gh pr merge 7
GH_REPO=o/x gh pr merge 7
export GH_REPO=o/x; gh pr merge 7
ssh host 'gh pr merge 7'
echo 7 | xargs gh pr merge --subject T-1
parallel -a list git push origin t-1
parallel "gh pr merge 7" ::: x
xargs bash -c 'git push origin t-1'
flock /tmp/l bash -c 'git push origin main && git push origin t-1'
gh api repos/o/r/pulls/8/comments -f body="T-1 is done"
EOF
# The commands of a list that the Bouncer's gate does not answer with <blocked>; a gate that crashes answers none.
gated() { local steps=() line; while IFS= read -r line; do steps+=("bash=$line"); done <<<"$2"; : > "$key/bouncer"
	paste <(PATH="$tmp/bin:$PATH" drv play open=b1,startup "$B" "${steps[@]}" | tr ' ' '\n' | tail -n +2) <(printf '%s\n' "$2") | grep -v "^$1	"; }
ok M7 pi "a grant covers its own branch and PR" "$(gated false "$covered")" ""
# The chain of references/closing-chain.md runs with no question.
ok M7 pi "the closing chain under a grant" "$(gated false "git -C $tmp/web push -u origin t-1
gh pr create --head t-1 --title 'T-1 fix' --body-file /tmp/b
gh pr merge 7 --squash
gh pr merge 7")" ""
# A tracker of GitHub issues: the ticket is the number of the issue.
"$S/bouncer-grants" add "12 | comment, close, status, message | yes" >/dev/null
ok M7 pi "a grant for an issue covers that issue" "$(gated false $'gh issue comment 12 -b hi\ngh issue close https://github.com/o/r/issues/12')" ""
ok M7 pi "a grant for an issue covers no other issue" "$(gated true $'gh issue comment 8 -b 12\ngh issue edit 12 8 --add-label x\ngh issue close 8 -c "dup of 12"\ngh issue close \'#8\' -c 12\ngh issue create --title 12')" ""
"$S/bouncer-grants" done 12 >/dev/null
ok M7 pi "a grant covers no other target" "$(gated true "$asked")" ""
# One command that starts the Bouncer and runs an outward action: the gate still sees it.
ok M7 pi "bouncer gate at start" "$(PATH="$tmp/bin:$PATH" PI_DRIVER_FRESH=1 PI_SESSION_ID=bouncer-1 $DRV gate "$S/bouncer-start && git push origin t-10" | jq -r .blocked)" true
"$S/bouncer-grants" done T-1 >/dev/null; : > "$key/bouncer"

# M6 identity: the session id of the runtime holds the key; another session is refused.
echo bouncer-1 > "$key/bouncer"
for rt in desktop cli pi; do
	ok M6 $rt "$(in_rt $rt bouncer-1 "$S/bouncer-preflight" | grep -c '^fix one-bouncer') $(in_rt $rt other "$S/bouncer-preflight" | grep -c '^fix one-bouncer')" "0 1"
done

# M4 wake: one batch of notes wakes the Bouncer once, with no timer; a quiet key wakes it never. The desktop app
# delivers its own notes, so the watch prints nothing there.
: > "$key/notes.jsonl"; : > "$key/bouncer"; rm -f "$key/watch.lock"
watch() { in_rt "$1" bouncer-1 env CLAUDE_PID=4242 "$S/bouncer-watch" > "$tmp/watch.$1" 2>/dev/null & echo $! > "$tmp/watch.pid.$1"; }
add_note() { env $(bt "$cli_id") python3 - "$key/notes.jsonl" "$cli_id" "$@" <<'EOF'
import json, sys, time
open(sys.argv[1], "a").write("".join(json.dumps({"seq": time.time_ns() + i, "sessionId": sys.argv[2], "title": "🍸 [T-1] [Dev] Fix it", "text": t}) + "\n" for i, t in enumerate(sys.argv[3:])))
EOF
}
echo bouncer-1 > "$key/bouncer"; echo 4242 > "$key/bouncer.pid"
watch desktop; sleep 1; add_note "$R"; sleep 1.5
ok M4 desktop "$(wc -l < "$tmp/watch.desktop" | tr -d ' ')" 0
unwatch; rm -f "$key/watch.lock"; : > "$key/notes.jsonl"
watch cli; add_note "$R" "$R"; for _ in $(seq 100); do [ -s "$tmp/watch.cli" ] && break; sleep 0.2; done; sleep 1
ok M4 cli "one line a batch" "$(grep -c 'notes\? waits\?' "$tmp/watch.cli")" 1
sleep 2; ok M4 cli "quiet" "$(grep -c . "$tmp/watch.cli")" 1
unwatch; rm -f "$key/watch.lock" "$key/bouncer.pid"; : > "$key/notes.jsonl"; : > "$key/bouncer"
NEEDS=$'STATUS: NEEDS_INPUT\nTICKET: T-1\nLINEAR: In Progress\nRESULT: none\nQUESTION: Which colour? Options: A=red; B=green. Default: A\nEVIDENCE: a.md:1'
SILENT=$'STATUS: BLOCKED\nTICKET: T-1\nLINEAR: In Progress\nRESULT: none\nQUESTION: none\nEVIDENCE: none'
# The Bouncer got each note.
taken() { for _ in $(seq 100); do [ -s "$key/notes.jsonl" ] || return 0; sleep 0.2; done; }
export -f add_note bt taken; export key cli_id
out=$(PI_SESSION_ID=bouncer-1 drv bouncer 2 "add_note '$NEEDS'; taken; add_note '$SILENT'; taken")
ok M4 pi "owner" "$(jq -r .owner <<<"$out")" bouncer-1
ok M4 pi "one wake with its digest, none for a note that needs nothing" "$(jq -c '[.wakes[] | [.triggerTurn, .digest]]' <<<"$out")" "[[true,true]]"
ok M4 pi "the question is its line" "$(cut -d'|' -f1,2 "$key/questions.md" | tr -d ' ')" "T-1|$cli_id"
ok M4 pi "the CTA follows it" "$(jq -r .title "$key/sessions/$cli_id.json")" "!🍸 [T-1] [Dev] Fix it"
ok M4 pi "the key is free after the session" "$(cat "$key/bouncer")" ""
# The next question of a ticket replaces the line that the extension wrote. A line that the Bouncer wrote stays, an answered
# question that comes again stays answered, and a report on another Bartender's ticket changes nothing.
NEXT=${NEEDS/Which colour? Options: A=red; B=green. Default: A/Ship it now? Default: yes} OTHER=${NEXT/Ship it now/Drop the table}
pi2_id=$(printf 'the brief' | in_rt pi bouncer-1 "$S/bouncer-sessions" start --title "🍸 [T-2] [Dev] Other" --model claude-opus-5-5 --effort medium | sed -nE '1s/.*session_id: (cli_[0-9a-f]{8}).*/\1/p')
ask() { : > "$key/notes.jsonl"; : > "$key/questions.md"; rm -f "$key/watch.lock"
	PI_SESSION_ID=bouncer-1 drv bouncer 0 "$1" >/dev/null; cut -d'|' -f3 "$key/questions.md" | sed 's/^ *//; s/ *$//' | paste -sd';' -; }
ok M4 pi "the next question replaces the first" "$(ask "add_note '$NEEDS'; taken; add_note '$NEXT'; taken")" "Ship it now?"
ok M4 pi "a line that the Bouncer wrote stays" "$(ask "add_note '$NEEDS'; taken; '$S/bouncer-questions' add 'T-1 | $cli_id | Mine?'; add_note '$NEXT'; taken")" "Mine?"
ok M4 pi "an answered question stays answered" "$(ask "add_note '$NEEDS'; taken; '$S/bouncer-questions' done T-1 --none; add_note '$NEEDS'; taken")" ""
ok M4 pi "a report on the ticket of another Bartender" "$(ask "add_note '$NEEDS'; taken; cli_id=$pi2_id; add_note '$OTHER'; taken")" "Which colour?"
# The user answers the first question while the plugin handles the note with the next one: that one is still in the list after it.
answer="'$S/bouncer-questions' list >> '$tmp/turn'; '$S/bouncer-questions' done T-1 --none"
: > "$tmp/turn"; export PI_DRIVER_TURN="bouncer-note;Ship it now;$answer"
ok M4 pi "an answer while the digest runs" "$(ask "add_note '$NEEDS'; taken; add_note '$NEXT'; taken") $(grep -c 'Which colour' "$tmp/turn")" "Ship it now? 1"
export PI_DRIVER_TURN="bouncer-questions;Ship it now;$answer"
ok M4 pi "an answer after the next question took its place" "$(ask "add_note '$NEEDS'; taken; add_note '$NEXT'; taken")" "Ship it now?"
unset PI_DRIVER_TURN
# A note message that Esc drops before its turn starts: the note stays in the list for the next delivery.
: > "$key/notes.jsonl"
out=$(PI_DRIVER_NO_START=1 PI_SESSION_ID=bouncer-1 $DRV bouncer 2 "add_note '$NEEDS'")
ok M4 pi "a note whose turn never started stays" "$(notes) $(jq '.wakes | length' <<<"$out")" "1 1"
[ -n "${KEEP:-}" ] && { echo "kept $tmp"; trap - EXIT; }
exit $fail
