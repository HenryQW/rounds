// The plugin's Pi runtime: what hooks/hooks.json, monitors/monitors.json and hooks/register.tsx do in Claude Code, for a
// Pi session. The skill and the scripts are the same files; only these events differ. See references/pi.md.
//   Bartender (BOUNCER_BARTENDER=1, set by bouncer-sessions): its turn ends at agent_before_settle, which gives
//     bouncer-report --stop the Stop event of Claude Code (one correction, then one note); tool_call runs wait-guard and
//     refuses the outward commands that only the Bouncer runs.
//   Bouncer (the session that runs bouncer-start): it holds its key, runs bouncer-watch (no timer wakes the model), and
//     gives each batch of turn-end notes to the model as one turn with its bouncer-note digest, or drops it when the
//     digest needs nothing. The due ledger items go with the next turn when they change.
import { spawn } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { askLine, BOUNCER, queueLines, questionItem, synced, type Report } from "../hooks/pool.ts";

export const SCRIPTS = join(dirname(fileURLToPath(import.meta.url)), "..", "skills", "bouncer", "scripts");
// One copy a process: Pi loads this file from an installed package and from `-e <plugin>` (bouncer-sessions) alike.
const LOADED = Symbol.for("rounds.bouncer.pi");

export type Ran = { code: number; stdout: string; stderr: string };
export type Run = (argv: string[], options?: { stdin?: string; env?: NodeJS.ProcessEnv; cwd?: string }) => Promise<Ran>;

export const run: Run = (argv, options = {}) => new Promise(resolve => {
	const child = spawn(argv[0]!, argv.slice(1), { cwd: options.cwd, env: options.env ?? process.env, stdio: ["pipe", "pipe", "pipe"] });
	let stdout = "", stderr = "";
	child.stdout.on("data", d => { stdout += d; });
	child.stderr.on("data", d => { stderr += d; });
	child.on("error", e => resolve({ code: 127, stdout, stderr: String(e) }));
	child.on("close", code => resolve({ code: code ?? 1, stdout, stderr }));
	child.stdin.end(options.stdin ?? "");
});

// shortcut: Scan direct commands and substitutions. Use a full parser if aliases, scripts, or eval must be inspected.
function* shellCommands(source: string, cursor = { index: 0 }, end?: string): Generator<string[]> {
	let words: string[] = [], word = "", inWord = false, quote = "";
	const finishWord = () => { if (inWord) words.push(word); inWord = false; word = ""; };
	while (cursor.index < source.length) {
		const char = source[cursor.index++]!;
		if (quote === "'") { if (char === quote) quote = ""; else word += char; }
		else if (char === "\\" && cursor.index < source.length) {
			const escaped = source[cursor.index++]!;
			if (escaped === "\n") continue;
			if (quote && !'"`$\\'.includes(escaped)) word += "\\";
			word += escaped; inWord = true;
		} else if (!quote && char === end) break;
		else if (char === "`" || (char === "$" && source[cursor.index] === "(")) {
			if (char === "$") cursor.index++;
			yield* shellCommands(source, cursor, char === "$" ? ")" : "`");
			word += "$"; inWord = true;
		} else if (quote) { if (char === quote) quote = ""; else word += char; }
		else if (char === "'" || char === '"') { quote = char; inWord = true; }
		else if (char === "#" && !inWord) { const nl = source.indexOf("\n", cursor.index); cursor.index = nl < 0 ? source.length : nl; }
		else if (char === "(") { finishWord(); if (words.length) yield words; words = []; yield* shellCommands(source, cursor, ")"); }
		else if (";&|\n)".includes(char)) { finishWord(); if (words.length) yield words; words = []; }
		else if (/\s/.test(char)) finishWord();
		else { word += char; inWord = true; }
	}
	finishWord();
	if (words.length) yield words;
}

const wrapperOptions = new Map<string, readonly string[]>([
	["env", ["-u", "--unset", "-C", "--chdir"]], ["command", []], ["exec", ["-a"]],
	["sudo", ["-C", "-D", "-g", "-h", "-p", "-R", "-T", "-u", "--close-from", "--chdir", "--group", "--host", "--prompt", "--chroot", "--command-timeout", "--user"]],
]);
const gitOptions = ["-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"];
const ghOptions = ["-R", "--repo"];
// What other people read or what changes shared state: only the Bouncer runs it, under the ticket's grant (SKILL.md
// "The Bouncer routes ticket work to Bartenders"). A Bartender keeps every read (gh pr view, gh pr checks, gh run).
const GH_WRITES: Record<string, readonly string[]> = {
	pr: ["create", "merge", "close", "comment", "review", "edit", "ready", "reopen"],
	issue: ["create", "comment", "close", "edit", "reopen", "delete", "transfer", "lock"],
	release: ["create", "delete", "edit", "upload"], repo: ["create", "delete", "edit", "rename", "archive"],
};
function skipOptions(words: string[], index: number, withValue: readonly string[]): number {
	while (words[index]?.startsWith("-")) {
		const option = words[index++]!;
		if (option === "--") break;
		if (withValue.includes(option)) index++;
	}
	return index;
}

/** The grant action (bouncer-grants) of each outward command in a bash command: push, pr, merge, comment, close, status,
 *  or message for any other write, with the words of that command and, for `gh pr <verb> <number or URL>`, that PR.
 *  Empty: the command only reads. */
export type Outward = { action: string; text: string; words: string[]; pr?: string; repo?: string };
export function outwardActions(command: string): Outward[] {
	const out: Outward[] = [];
	commands: for (const words of shellCommands(command)) {
		let index = 0, name = "";
		while (index < words.length) {
			const word = words[index++]!;
			if (/^[A-Za-z_]\w*=/.test(word)) continue;
			name = basename(word);
			const options = wrapperOptions.get(name);
			if (!options) break;
			const next = skipOptions(words, index, options);
			if (name === "command" && words.slice(index, next).some(w => /^-[p]*[vV]/.test(w))) continue commands;
			index = next;
		}
		if (name === "git" && words[skipOptions(words, index, gitOptions)] === "push") out.push({ action: "push", text: "git push", words });
		if (name === "gh") {
			// The first command group after gh, whatever options come before it: an unknown option cannot hide a write.
			const found = words.findIndex((w, i) => i >= index && (w in GH_WRITES || w === "api"));
			const group = found < 0 ? skipOptions(words, index, ghOptions) : found;
			const verb = words[skipOptions(words, group + 1, ghOptions)] ?? "";
			// gh api writes with a field, an input, or a method other than GET (-X POST, -XPOST, --method=POST).
			const api = words[group] === "api" && words.slice(group + 1).some((w, i, rest) => /^(-f|-F|--field|--raw-field|--input)(=|$)/.test(w)
				|| /^(-X|--method)$/.test(w) && !/^GET$/i.test(rest[i + 1] ?? "") || /^(-X|--method=)(?!GET$).+/i.test(w));
			if (GH_WRITES[words[group] ?? ""]?.includes(verb) || api) {
				const action = api ? "message" : words[group] === "pr" && verb === "create" ? "pr" : verb === "merge" ? "merge"
					: verb === "comment" || verb === "review" ? "comment" : verb === "close" ? "close" : verb === "edit" ? "status" : "message";
				const pr = words[group] === "pr" ? words.slice(group + 2).find(w => /^(\d+|https?:\/\/\S+\/pull\/\d+)$/.test(w)) : undefined;
				const repo = words.map((w, i) => ghOptions.includes(words[i - 1] ?? "") ? w : /^(?:--repo=|-R)(.+)$/.exec(w)?.[1]).find(Boolean);
				out.push({ action, text: `gh ${words[group]}${api ? "" : ` ${verb}`}`, words, ...(pr ? { pr } : {}), ...(repo ? { repo } : {}) });
			}
		}
	}
	return out;
}

/** Why a Bartender may not run this bash command, or undefined. */
export function bartenderRefusal(command: string): string | undefined {
	const first = outwardActions(command)[0];
	if (!first) return undefined;
	return first.action === "push" ? "Bartenders cannot run git push: the Bouncer pushes."
		: `Bartenders cannot run ${first.text}: draft it in the ticket record; the Bouncer runs it.`;
}

/** True when a bash command runs bouncer-start: as its command word, or as the script of an interpreter. */
export function startsBouncer(command: string): boolean {
	for (const words of shellCommands(command)) {
		const rest = words.filter(w => !/^[A-Za-z_]\w*=/.test(w));
		const name = basename(rest[0] ?? "");
		if (name === "bouncer-start") return true;
		if (["python3", "python", "bash", "sh", "env", "exec", "command"].includes(name) && basename(rest.slice(1).find(w => !w.startsWith("-")) ?? "") === "bouncer-start") return true;
	}
	return false;
}

/** The outward actions of a Bouncer's bash command that no grant covers. A grant line (`<TICKET> | <actions> | <words>`)
 *  covers an action when the action is in its list and the outward command itself names the ticket: a word of it (the
 *  branch is the key in lower case), or the head branch of the PR that it names (`branches`: PR to head branch). */
export function ungranted(command: string, grants: string, branches: Readonly<Record<string, string>> = {}): string[] {
	const lines = grants.split("\n").map(l => l.split("|").map(x => x.trim())).filter(l => l.length >= 2 && l[0]);
	const names = (ticket: string, words: string[]) =>
		new RegExp(`(^|[^A-Za-z0-9-])${ticket.replace(/[^\w-]/g, "\\$&")}($|[^A-Za-z0-9-])`, "i").test(words.join(" "));
	return outwardActions(command).filter(a => !lines.some(([ticket, actions]) =>
		actions!.split(/[\s,]+/).includes(a.action) && names(ticket!, [...a.words, ...(a.pr && branches[a.pr] ? [branches[a.pr]!] : [])]))).map(a => a.text);
}

type Message = { role?: string; content?: unknown };
/** The text of the last assistant message: what Claude Code's Stop event calls last_assistant_message. */
export function lastAnswer(messages: readonly Message[]): string {
	for (let i = messages.length - 1; i >= 0; i--) {
		const m = messages[i]!;
		if (m.role !== "assistant") continue;
		const parts = typeof m.content === "string" ? [{ type: "text", text: m.content }] : Array.isArray(m.content) ? m.content : [];
		return parts.filter((p: { type?: string }) => p?.type === "text").map((p: { text?: string }) => p.text ?? "").join("").trim();
	}
	return "";
}

const read = (path: string) => { try { return readFileSync(path, "utf8"); } catch { return ""; } };
const NOTE = "Bouncer note digest (`bouncer-note` ran on this turn-end note; do not run it again):";
const DUE = "Bouncer ledger due (`bouncer-ledger due`, read at the last turn end; act on each item now, and do not run it again this turn):";
const WATCH = /^bouncer-watch: \d+ notes? waits?\b/;

/** Each report of a bouncer-note digest with the session that sent it. */
export function digestReports(digest: string): { from: string; report: Report }[] {
	let from = "";
	const out: { from: string; report: Report }[] = [];
	for (const line of digest.split("\n")) {
		from = /^session: ((?:local|cli)_[\w-]+)$/.exec(line)?.[1] ?? from;
		const json = /^report: (\{.*\}) \(from /.exec(line)?.[1];
		if (json && from) try { out.push({ from, report: JSON.parse(json) }); } catch { /* not a report */ }
	}
	return out;
}

/** True when no session of a bouncer-note digest needs the Bouncer: as noteContext in hooks/register.tsx decides it. */
export function silentDigest(digest: string): boolean {
	let sessions = 0, waits = 0, mismatch = false;
	const reports: { status?: string; question?: unknown; result?: unknown }[] = [];
	for (const line of digest.split("\n")) {
		if (/^session: (?:local|cli)_[\w-]+$/.test(line)) sessions++;
		if (/^ticket: /.test(line)) mismatch = true;
		if (/^report: waiting \(/.test(line)) waits++;
		const json = /^report: (\{.*\}) \(from /.exec(line)?.[1];
		if (json) try { reports.push(JSON.parse(json)); } catch { /* not a report */ }
	}
	return sessions > 0 && !mismatch && reports.length + waits === sessions && reports.every(r => r.status === "BLOCKED" && !r.question && !r.result);
}

export type Watch = (cwd: string, env: NodeJS.ProcessEnv, onLine: (line: string) => void) => { kill(): void };
/** bouncer-watch as a child process: Claude Code's plugin monitor. */
export const watchNotes: Watch = (cwd, env, onLine) => {
	const child = spawn(join(SCRIPTS, "bouncer-watch"), [], { cwd, env, stdio: ["ignore", "pipe", "ignore"] });
	createInterface({ input: child.stdout! }).on("line", onLine);
	return { kill: () => child.kill() };
};

export default function bouncerPi(pi: ExtensionAPI, exec: Run = run, watchWith: Watch = watchNotes): void {
	const global = globalThis as Record<symbol, boolean>;
	if (global[LOADED]) return;
	global[LOADED] = true;
	// Every command of this session, and each script that the extension runs, reads the runtime from here (bouncer_config).
	process.env.BOUNCER_RUNTIME = "pi";
	const script = (name: string) => join(SCRIPTS, name);

	if (process.env.BOUNCER_BARTENDER === "1") {
		let corrected = false;
		pi.on("tool_call", async (event, ctx) => {
			if (event.toolName !== "bash") return;
			const command = String((event.input as { command?: unknown }).command ?? "");
			const refused = bartenderRefusal(command);
			if (refused) return { block: true, reason: refused };
			const hook = { hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: { command }, session_id: ctx.sessionManager.getSessionId() };
			const ran = await exec([script("wait-guard")], { stdin: JSON.stringify(hook) });
			try {
				const out = JSON.parse(ran.stdout || "{}").hookSpecificOutput;
				if (out?.permissionDecision === "deny") return { block: true, reason: String(out.permissionDecisionReason) };
			} catch { /* a check that fails allows the call, as in Claude Code */ }
		});
		// The Stop hook of hooks/hooks.json. An aborted run (Esc) ends with no note, as Esc does in Claude Code.
		pi.on("agent_before_settle", async (event, ctx) => {
			if (event.outcome === "aborted") return;
			const answer = lastAnswer(event.context.contextMessages as Message[]);
			const stop = {
				hook_event_name: event.outcome === "error" ? "StopFailure" : "Stop", session_id: ctx.sessionManager.getSessionId(),
				last_assistant_message: answer, stop_hook_active: corrected, permission_mode: "",
				...(event.outcome === "error" ? { error: "error", error_details: answer || "an error ended the turn" } : {}),
			};
			const ran = await exec([script("bouncer-report"), "--stop"], { stdin: JSON.stringify(stop) });
			let reason: string | undefined;
			try { const out = JSON.parse(ran.stdout || "{}"); if (out.decision === "block") reason = String(out.reason); } catch { /* no correction */ }
			if (!reason || corrected) { corrected = false; return; }
			corrected = true;
			return { entries: [...event.entries, { type: "custom_message", customType: "bouncer-report", content: reason, display: true }], continue: true };
		});
		// A turn that settles (also one that Esc aborts during its correction) ends the correction: the next turn gets its own.
		pi.on("agent_settled", async () => { corrected = false; });
		return;
	}

	type Bouncer = { id: string; cwd: string; lane: string; key: string; watch?: { kill(): void }; pending: boolean; sent?: number; due?: string; dueSent?: string; dueRead?: Promise<void> };
	let bouncer: Bouncer | undefined;
	let idle = () => true;
	const env = (b: Bouncer) => ({ ...process.env, PI_SESSION_ID: b.id, ...(b.lane ? { BOUNCER_LANE: b.lane } : {}) });

	// The notes that wait go as one turn with their digest; a digest that needs nothing leaves them taken, with no turn.
	const deliver = async () => {
		const b = bouncer;
		if (!b) return;
		if (!idle()) { b.pending = true; return; }
		b.pending = false;
		const listed = await exec([script("bouncer-sessions"), "notes", "--json"], { env: env(b), cwd: b.cwd });
		let notes: { upto?: number; text?: string } = {};
		try { notes = JSON.parse(listed.stdout || "{}"); } catch { return; }
		if (!notes.text || !notes.upto) return;
		// A login shell finds gh, which bouncer-accept runs, as the Claude Code hook does.
		const digest = await exec(["/bin/bash", "-lc", 'exec "$0"', script("bouncer-note")], { stdin: notes.text, env: env(b), cwd: b.cwd });
		const text = digest.code === 0 ? digest.stdout.trim() : "";
		const take = () => exec([script("bouncer-sessions"), "notes", "--take", "--upto", String(notes.upto)], { env: env(b), cwd: b.cwd });
		// As the Claude Code hook does: a NEEDS_INPUT question becomes its questions.md line, and the titles follow the report.
		for (const { from, report } of digestReports(text)) {
			const questions = read(join(b.key, "questions.md"));
			if (report.status === "NEEDS_INPUT" && report.question && !queueLines(questions).some(l => questionItem(l).ticket === report.ticket))
				await exec([script("bouncer-questions"), "add", askLine(report.ticket, from, report.question)], { env: env(b), cwd: b.cwd });
			await syncTitles(b, report);
		}
		if (text && silentDigest(text)) { await take(); return; }
		// A turn started while the digest ran: the notes stay, and go when it settles.
		if (!idle()) { b.pending = true; return; }
		// The notes leave the list only when their turn starts (before_agent_start), as the Claude Code hook takes them
		// only once the prompt entered: a message that Esc drops from the queue leaves them for the next delivery.
		b.sent = notes.upto;
		await (b.dueRead ?? Promise.resolve());
		pi.sendMessage({ customType: "bouncer-note", content: text ? `${notes.text}\n\n${NOTE}\n${text}` : notes.text, display: true, details: { upto: notes.upto } },
			{ triggerTurn: true, deliverAs: "followUp" });
	};

	// The titles match the open questions and the last report (pool.ts synced): the `!` CTA, the status code, the count.
	const syncTitles = async (b: Bouncer, report?: Report) => {
		const listed = await exec([script("bouncer-sessions"), "list"], { env: env(b), cwd: b.cwd });
		let rows: { sessionId: string; title: string }[] = [];
		try { rows = JSON.parse(listed.stdout || "[]"); } catch { return; }
		const self = await exec([script("bouncer-sessions"), "get", "self"], { env: env(b), cwd: b.cwd });
		let title = "";
		try { title = String(JSON.parse(self.stdout || "{}").title ?? ""); } catch { /* no title yet */ }
		const pool = { isOn: true, bartenders: Object.fromEntries(rows.map(r => [r.sessionId, r.title])), lane: b.lane, queue: 0, waiting: Number(BOUNCER.exec(title)?.[1] ?? 0) };
		const repo = basename(b.lane ? dirname(b.key) : b.key);
		for (const [id, next] of synced(pool, read(join(b.key, "questions.md")), report, repo, process.env.BOUNCER_STATUS_CODES || undefined))
			await exec([script("bouncer-sessions"), "title", id, next], { env: env(b), cwd: b.cwd });
	};

	const start = async (cwd: string, lane: string, id: string) => {
		const data = await exec([script("bouncer-data"), "--repo"], { cwd, env: { ...process.env, ...(lane ? { BOUNCER_LANE: lane } : {}) } });
		if (data.code !== 0) return;
		const key = data.stdout.trim();
		bouncer = { id, cwd, lane, key, pending: false };
		// One Bouncer a key: take the key only when it is free or this session's (bouncer-preflight prints the fix else).
		const owner = read(join(key, "bouncer")).trim();
		if (!owner || owner === id) writeFileSync(join(key, "bouncer"), id);
		// bouncer-watch blocks on the notes file (no timer wakes the model) and prints one line a batch, or a check-back.
		const b = bouncer;
		b.watch = watchWith(cwd, env(b), line => {
			if (bouncer !== b) return;
			if (WATCH.test(line)) void deliver();
			else if (line.startsWith("bouncer-watch: ")) pi.sendMessage({ customType: "bouncer", content: line, display: true }, { triggerTurn: true, deliverAs: "followUp" });
		});
	};
	const stop = () => {
		const b = bouncer;
		bouncer = undefined;
		if (!b) return;
		b.watch?.kill();
		if (read(join(b.key, "bouncer")).trim() === b.id) writeFileSync(join(b.key, "bouncer"), "");
	};

	pi.on("session_start", async (_event, ctx) => { idle = () => ctx.isIdle(); });
	// After the Bouncer's own bouncer-questions call (add, done), as the Claude Code hook does after it.
	pi.on("tool_result", async event => {
		if (bouncer && event.toolName === "bash" && /bouncer-questions/.test(String((event.input as { command?: unknown }).command ?? ""))) await syncTitles(bouncer);
	});
	// Pi has no auto mode. The Bouncer runs an outward command (a push, a PR, a merge, a comment) with no question only
	// under the ticket's grant, which holds the user's yes; else the user confirms the exact command. No interface: refused.
	// The skill's first step is bouncer-start: from then on this session is the Bouncer of its key. One handler, so a
	// command that runs bouncer-start and an outward command together passes the gate first.
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash") return;
		const command = String((event.input as { command?: unknown }).command ?? "");
		const starts = !bouncer && startsBouncer(command);
		if (!bouncer && !starts) return;
		const cwd = bouncer?.cwd ?? ctx.cwd;
		const actions = outwardActions(command);
		if (actions.length) {
			const grants = await exec([script("bouncer-grants"), "list"], { env: bouncer ? env(bouncer) : process.env, cwd });
			// A PR named by its number or URL: its head branch names the ticket; its repo is the one the command names.
			const branches: Record<string, string> = {};
			for (const { pr, repo } of actions) if (pr) {
				const head = await exec(["gh", "pr", "view", pr, ...(repo ? ["-R", repo] : []), "--json", "headRefName", "-q", ".headRefName"], { cwd });
				if (head.code === 0) branches[pr] = head.stdout.trim();
			}
			const asks = ungranted(command, grants.stdout, branches);
			if (asks.length && (!ctx.hasUI || !(await ctx.ui.confirm("Bouncer: no grant covers " + asks.join(", "), command))))
				return { block: true, reason: `No grant covers ${asks.join(", ")} and the user did not confirm: ${command}` };
		}
		if (starts) await start(ctx.cwd, /\bBOUNCER_LANE=([a-z0-9-]+)/.exec(command)?.[1] ?? "", ctx.sessionManager.getSessionId());
	});
	// A note that came while a turn ran goes when the session settles; due is read once a turn, never on a render.
	pi.on("agent_settled", async event => {
		const b = bouncer;
		if (!b) return;
		// A note message that never started its turn (Esc cleared the queue): its notes are still in the list. They go at
		// the next settle that Esc did not end, so a note does not start a turn just after the user stopped one.
		if (b.sent !== undefined) { b.sent = undefined; b.pending = true; }
		if (b.pending && !event.aborted) await deliver();
		// Not awaited: a turn that settled handlers ask for starts only after they return, and a due check runs gh.
		b.dueRead = exec(["/bin/bash", "-lc", 'exec "$0" due', script("bouncer-ledger")], { env: env(b), cwd: b.cwd }).then(due => {
			if (due.code === 0) b.due = [due.stdout.trim(), ...due.stderr.split("\n").filter(l => l.startsWith("unsure"))].filter(Boolean).join("\n");
		});
	});
	pi.on("before_agent_start", async event => {
		const b = bouncer;
		if (!b) return;
		const upto = event.messageType === "custom" && event.message.customType === "bouncer-note" ? (event.message.details as { upto?: number } | undefined)?.upto : undefined;
		if (upto !== undefined) {
			await exec([script("bouncer-sessions"), "notes", "--take", "--upto", String(upto)], { env: env(b), cwd: b.cwd });
			if (b.sent === upto) b.sent = undefined;
		}
		await (b.dueRead ?? Promise.resolve());
		if (b.due === undefined || b.due === b.dueSent) return;
		b.dueSent = b.due;
		if (b.due) return { message: { customType: "bouncer-due", content: `${DUE}\n${b.due}`, display: false } };
	});
	pi.on("session_shutdown", async () => stop());
}
