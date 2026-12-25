#!/usr/bin/env bash
# Planted faults for tests/conformance.sh: for each must-have behaviour of each runtime, a copy of the plugin with one
# fault must make conformance.sh print FAIL for that behaviour and runtime. A fault whose text is not in its file fails too.
# Run: bash scripts/tests/conformance-faults.sh ["<check>"...]   (default: every fault; a check is "M1 desktop")
set -uo pipefail
P=$(cd "$(dirname "$0")/../../../.." && pwd -P)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
# <check that must fail> TAB <file in the plugin> TAB <text> TAB <fault in its place>
faults=$(cat <<'EOF'
M1 pi	skills/bouncer/scripts/bouncer_config.py	if forced in ("desktop", "cli", "pi"):	if forced in ("desktop", "cli"):
M1 pi options	skills/bouncer/scripts/bouncer_config.py	    if runtime() == "pi":	    if False:
M1 cli	skills/bouncer/scripts/bouncer_config.py	return "cli" if os.environ.get("CLAUDECODE") == "1"	return "desktop" if os.environ.get("CLAUDECODE") == "1"
M1 desktop	skills/bouncer/scripts/bouncer_config.py	if re.fullmatch(r"local_[\w-]+", os.environ.get("CLAUDE_CODE_HOST_SESSION_ID", ""))	if False
M2 desktop	skills/bouncer/scripts/bouncer-report	    if not errs: return None, False	    return None, False
M2 cli	skills/bouncer/scripts/bouncer-report	    if not errs: return None, False	    return None, False
M2 pi	pi/extension.ts	if (!reason || corrected) { corrected = false; return; }	if (!reason || !corrected) { corrected = true; return; }
M3 cli	skills/bouncer/scripts/bouncer-sessions	    if answer is not None: add_note(folder, rec, answer)	    if answer is not None: add_note(folder, rec, answer); add_note(folder, rec, answer)
M3 pi	pi/extension.ts	"agent_before_settle", async (event, ctx) => {	"agent_before_settle", async (event, ctx) => { return;
M3 desktop	skills/bouncer/scripts/bouncer-note	HEADER = re.compile(r'^\s*The session "[^\n]*" you started \(((?:local|cli)_[\w-]+)\)	HEADER = re.compile(r'^\s*The session "[^\n]*" you started \(((?:cli)_[\w-]+)\)
M4 desktop	skills/bouncer/scripts/bouncer-watch	if runtime() == "desktop":	if False:
M4 cli	skills/bouncer/scripts/bouncer-watch	            if not set(lines) - told:	            if True:
M4 pi	pi/extension.ts		if (text && silentDigest(text)) { await take(); return; }		await take(); return;
M7 pi	pi/extension.ts			const group = found < 0 ? skipOptions(words, at + 1, ghOptions) : found,			const group = skipOptions(words, at + 1, ghOptions),
M7 pi each outward form is seen	pi/extension.ts			if (char === "\n") yield* heredocCommands(source, cursor);			
M7 pi each outward form is seen	pi/extension.ts	if (EVALS.has(name) ||	if (false ||
M7 pi each outward form is seen	pi/extension.ts	if (!chain.every(readsText))	if (false)
M7 pi each outward form is seen	pi/extension.ts	if (found.some(runsText) ||	if (false ||
M7 pi a read is no outward action	pi/extension.ts	if (READERS.has(name))	if (false)
M5 pi	skills/bouncer/scripts/bouncer-sessions	        kind = os.environ.get("BOUNCER_BARTENDER_KIND") or ("pi" if runtime() == "pi" else "claude")	        kind = os.environ.get("BOUNCER_BARTENDER_KIND") or "claude"
M5 cli	skills/bouncer/scripts/bouncer-sessions	            args += ["--permission-mode", "auto", "-n", title]	            args += ["-n", title]
M5 desktop	skills/bouncer/SKILL.md	`clear_session`, `archive_session`	`archive_session`
M6 pi	skills/bouncer/scripts/bouncer_config.py	    return os.environ.get("PI_SESSION_ID" if runtime() == "pi" else "CLAUDE_CODE_SESSION_ID", "")	    return os.environ.get("CLAUDE_CODE_SESSION_ID", "")
M6 cli	skills/bouncer/scripts/bouncer-preflight	    if owner and owner != me:	    if False:
M6 desktop	skills/bouncer/scripts/bouncer-preflight	    if owner and owner != me:	    if False:
M7 desktop	skills/bouncer/scripts/wait-guard	    if background: return False	    return False
M7 cli	skills/bouncer/scripts/wait-guard	    if background: return False	    return False
M7 pi	pi/extension.ts	if (out?.permissionDecision === "deny")	if (out?.permissionDecision === "never")
M7 pi bouncer gate	pi/extension.ts			if (asks.length && (!ctx.hasUI			if (false && (!ctx.hasUI
M7 pi bouncer gate	pi/extension.ts			if (head.code === 0) a.branch = head.stdout.trim();			a.branch = "";
M7 pi bouncer gate	pi/extension.ts				const head = await exec(["gh", "pr", "view", a.pr, ...(a.repo ? ["-R", a.repo] : []),				const head = await exec(["gh", "pr", "view", a.pr,
M7 pi bouncer gate at start	pi/extension.ts		if (!gated && !starts) return;		if (!gated) { if (starts) await start(ctx.cwd, "", ctx.sessionManager.getSessionId()); return; }
M4 pi a note whose turn never started stays	pi/extension.ts		b.sent = notes.upto;		await take(); b.sent = notes.upto;
M7 pi gate after a reload	pi/extension.ts	global[LOADED] = undefined;	
M7 pi Bartender after a reload	pi/extension.ts	global[LOADED] = undefined;	
M7 pi Pi keeps only the second copy	pi/extension.ts	const copy = Symbol();	const copy = Symbol(); global[LOADED] ??= copy;
M7 pi gate after a crash	pi/extension.ts	if (key && ownerOf(key) === id && !heldElsewhere(key)) await start(ctx.cwd, lane, id);	
M7 pi a second Pi on the session	pi/extension.ts	return pid !== process.pid;	return false;
M7 pi gate in a resumed chat	pi/extension.ts	if (!started) return;	return;
M7 pi a grant covers no other target	pi/extension.ts	if (!a.pr || !folder) continue;	if (!a.pr) continue;
M7 pi each outward form is seen	pi/extension.ts	return branches.some(	return false && branches.some(
M7 pi each outward form is seen	pi/extension.ts				joined = true;				break;
M7 pi a grant covers no other target	pi/extension.ts	creates ? headOption(rest)	creates ? headOption(rest) ?? rest[1]
M7 pi a grant for an issue covers no other issue	pi/extension.ts	(w => ISSUE.test(w)).length === 1	(w => ISSUE.test(w)).length
M7 pi a grant covers no other target	pi/extension.ts	popd|pushd|set-default|ssh	popd|pushd|ssh
M4 pi the next question replaces the first	pi/extension.ts	asked.get(ticket) !== old)) return;	true)) return;
M4 pi an answer after the next question	pi/extension.ts	!b.unseen.has(line)	true
M2 pi after an abort	pi/extension.ts		on("agent_settled", async () => { corrected = false; });		on("agent_settled", async () => {});
EOF
)
while IFS=$'\t' read -r check file text fault; do
	if [ $# -gt 0 ] && ! printf '%s\n' "$@" | grep -qxF "$check"; then continue; fi
	rm -rf "$tmp/p"; rsync -a --exclude __pycache__ "$P/" "$tmp/p/"
	if ! python3 - "$tmp/p/$file" "$text" "$fault" <<'PY'
import sys
path, text, fault = sys.argv[1:]
s = open(path).read()
if s.count(text) != 1: sys.exit(1)
open(path, "w").write(s.replace(text, fault))
PY
	then echo "FAIL $check: the text is not once in $file"; fail=1; continue; fi
	out=$(bash "$tmp/p/skills/bouncer/scripts/tests/conformance.sh" "$tmp/p" 2>&1)
	if grep -q "^FAIL $check\b" <<<"$out"; then echo "ok   $check: the planted fault fails it"
	else echo "FAIL $check: the planted fault passed"; fail=1; fi
done <<<"$faults"
exit $fail
