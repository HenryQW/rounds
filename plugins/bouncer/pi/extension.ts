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
import { basename, dirname, join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { askLine, BOUNCER, queueLines, questionItem, synced, type Report } from "../hooks/pool.ts";

export const SCRIPTS = join(dirname(fileURLToPath(import.meta.url)), "..", "skills", "bouncer", "scripts");
// One copy a process: Pi loads this file from an installed package and from `-e <plugin>` (bouncer-sessions) alike.
const LOADED = Symbol.for("rounds.bouncer.pi");
// The questions.md line that the extension last wrote for each ticket. Pi reads this file again at /reload, so it is global.
const ASKED = Symbol.for("rounds.bouncer.pi.asked");

export type Ran = { code: number; stdout: string; stderr: string };
export type Run = (argv: string[], options?: { stdin?: string; env?: NodeJS.ProcessEnv; cwd?: string }) => Promise<Ran>;

export const run: Run = (argv, options = {}) => new Promise(resolve => {
	const child = spawn(argv[0]!, argv.slice(1), { cwd: options.cwd, env: options.env ?? process.env, stdio: ["pipe", "pipe", "pipe"] });
	let stdout = "", stderr = "";
	child.stdout.on("data", d => { stdout += d; });
	child.stderr.on("data", d => { stderr += d; });
	child.on("error", e => resolve({ code: 127, stdout, stderr: String(e) }));
	child.on("close", code => resolve({ code: code ?? 1, stdout, stderr }));
	child.stdin.on("error", () => { /* it ended before it read its input: close gives the result */ });
	child.stdin.end(options.stdin ?? "");
});

const SHELLS = new Set(["ash", "bash", "csh", "dash", "fish", "ksh", "sh", "su", "tcsh", "zsh"]);
// The words after these are text or the names of files, never a command.
const READERS = new Set(["ag", "echo", "egrep", "fgrep", "grep", "man", "printf", "rg", "type", "whereis", "which"]);
// These run their arguments as shell text.
const EVALS = new Set(["eval", "flock", "parallel", "sem", "ssh", "trap", "watch"]);
// These add arguments that the gate does not see, so the target of their command is not clear.
const FEEDERS = new Set(["parallel", "sem", "xargs"]);
// Git and GitHub keep the text that they read. The others pass it on: to a file, a pipe or a variable.
const KEEPERS = new Set(["gh", "git"]);
const TEXT = new Set([...READERS, ...KEEPERS, "cat", "curl", "cut", "diff", "head", "jq", "less", "pbcopy", "sort", "tail", "tee", "tr", "uniq", "wc"]);
// A command with one of these words can run text that another command of the same call wrote.
const RUNNERS = new Set([...SHELLS, ...EVALS, "at", "batch", "chmod", "crontab", "doas", "sudo", "xargs"]);
const ASSIGNMENT = /^[A-Za-z_]\w*\+?=/;
const PREFIX = /^(!|\{|builtin|command|declare|do|elif|else|exec|export|if|local|readonly|then|time|typeset|until|while)$/;

const commandAt = (words: string[]) => words.findIndex(w => !ASSIGNMENT.test(w) && !PREFIX.test(w));
/** True when a command only reads its input as text: a known reader, an assignment, or a program of another language. */
function readsText(words: string[]): boolean {
	const at = commandAt(words), name = basename(words[at] ?? "");
	if (at < 0) return ASSIGNMENT.test(words.at(-1) ?? "");
	return TEXT.has(name) || name.startsWith("bouncer-") || /^(node|python3?|ruby)$/.test(name) && [undefined, "-"].includes(words[at + 1]);
}
const runsText = (words: string[]) => /^(\.|source|\$.*)$/.test(basename(words[commandAt(words)] ?? "")) || words.some(w => RUNNERS.has(basename(w)));

// readers: the commands that get the text of a heredoc: its own, the next ones of the pipe, and those around a substitution.
type Heredoc = { end: string; tabs: boolean; raw: boolean; readers: string[][]; outer: string[][] };
// texts: the bodies that only text commands read. groups: the commands that read the output of a { }, a ( ) or a loop.
type Cursor = { index: number; heredocs: Heredoc[]; texts: string[]; groups: string[][] };
const atTop = (texts: string[] = []): Cursor => ({ index: 0, heredocs: [], texts, groups: [] });

// shortcut: The words of each simple command, substitutions and heredocs included, redirections left out. Use a full
// parser if a script file, an alias, a variable or text that a pipe gives a shell must be inspected.
// quote "<<" reads the body of a heredoc: only its substitutions run. outer: the commands that get the output.
function* shellCommands(source: string, cursor = atTop(), end?: string, quote = "", outer: string[][] = []): Generator<string[]> {
	let words: string[] = [], word = "", inWord = false, redirect = false;
	const finishWord = () => {
		if (!inWord) return;
		if (!redirect) words.push(word);
		redirect = inWord = false; word = "";
	};
	const finishCommand = () => { finishWord(); redirect = false; const done = words; words = []; return done; };
	while (cursor.index < source.length) {
		const char = source[cursor.index++]!;
		if (quote === "'") { if (char === quote) quote = ""; else word += char; }
		else if (char === "\\" && cursor.index < source.length) {
			const escaped = source[cursor.index++]!;
			if (escaped === "\n") continue;
			if (quote && !'"`$\\'.includes(escaped)) word += "\\";
			word += escaped; inWord = true;
		} else if (quote === "$'") { if (char === "'") quote = ""; else word += char; }
		else if (!quote && char === end) break;
		else if (char === "`" || (char === "$" && source[cursor.index] === "(")) {
			if (char === "$") cursor.index++;
			yield* shellCommands(source, cursor, char === "$" ? ")" : "`", "", quote === "<<" ? outer : [[...words, word], ...outer]);
			word += "$"; inWord = true;
		} else if (quote) { if (char === quote) quote = ""; else word += char; }
		else if (char === "$" && source[cursor.index] === "'") { cursor.index++; quote = "$'"; inWord = true; }
		else if (char === "'" || char === '"') { quote = char; inWord = true; }
		else if (char === "#" && !inWord) { const nl = source.indexOf("\n", cursor.index); cursor.index = nl < 0 ? source.length : nl; }
		else if (char === "<" || char === ">") {
			const heredoc = /<<(-?)[ \t]*((?:'[^'\n]*'|"[^"\n]*"|\\.|[^\s;&|<>()'"\\])+)/y;
			heredoc.lastIndex = cursor.index - 1;
			const found = heredoc.exec(source);
			if (found) {
				finishWord();
				cursor.heredocs.push({ end: found[2]!.replace(/['"\\]/g, ""), tabs: found[1] === "-", raw: /['"\\]/.test(found[2]!), readers: [words], outer });
				cursor.index = heredoc.lastIndex;
				continue;
			}
			if (/^\d+$/.test(word)) { word = ""; inWord = false; }   // 2>: a file descriptor, not a PR number
			finishWord();
			let operator = char;
			while (/[<>&|]/.test(source[cursor.index] ?? "")) operator += source[cursor.index++];
			if (operator === "<<<") words.push(operator); else redirect = true;
		} else if (char === "(") {
			const around = redirect ? [words, ...outer] : outer;   // <(...): this command reads the output
			yield finishCommand();
			yield* shellCommands(source, cursor, ")", "", around);
		} else if (";&|\n)".includes(char)) {
			const done = finishCommand();
			if (char === "|" && source[cursor.index] !== "|" && source[cursor.index - 2] !== "|") {
				for (const { readers } of cursor.heredocs) if (readers.at(-1) === done) readers.push(words);
				if (/^(\}|done|esac|fi)?$/.test(done[0] ?? "")) cursor.groups.push(words);
			}
			yield done;
			if (char === "\n") yield* heredocCommands(source, cursor);
		} else if (/\s/.test(char)) finishWord();
		else { word += char; inWord = true; }
	}
	yield finishCommand();
}

/** Moves past the heredoc bodies that start at the cursor. One with no end line (a shift such as 1<<2) is no heredoc.
 *  A body is commands, unless each command that gets it is known to read text. */
function* heredocCommands(source: string, cursor: Cursor): Generator<string[]> {
	for (const { end, tabs, raw, readers, outer } of cursor.heredocs.splice(0)) {
		for (let line = cursor.index; line < source.length;) {
			const nl = source.indexOf("\n", line), next = nl < 0 ? source.length : nl + 1;
			const text = source.slice(line, nl < 0 ? next : nl);
			if ((tabs ? text.replace(/^\t+/, "") : text) === end) {
				const body = source.slice(cursor.index, line);
				cursor.index = next;
				const chain = [...readers, ...outer], last = chain.at(-1)!;
				if (!chain.every(readsText)) { yield* shellCommands(body, atTop(cursor.texts)); break; }
				if (!KEEPERS.has(basename(last[commandAt(last)] ?? ""))) cursor.texts.push(body);
				if (!raw) yield* shellCommands(body, atTop(cursor.texts), undefined, "<<", chain);
				break;
			}
			line = next;
		}
	}
}

/** The commands of a call. The text that it writes counts too when another command of the call can run text. */
function callCommands(command: string): string[][] {
	const cursor = atTop(), found = [...shellCommands(command, cursor)];
	if (found.some(runsText) || !cursor.groups.every(readsText)) for (const text of cursor.texts) found.push(...shellCommands(text, atTop(cursor.texts)));
	return found;
}

const gitOptions = ["-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"];
const ghOptions = ["-R", "--repo"];
// What other people read or what changes shared state: only the Bouncer runs it, under the ticket's grant (SKILL.md
// "The Bouncer routes ticket work to Bartenders"). A Bartender keeps every read (gh pr view, gh pr checks, gh run view).
const GH_WRITES = new Map(Object.entries({
	pr: ["create", "new", "merge", "close", "comment", "review", "edit", "ready", "reopen", "lock", "unlock", "revert", "update-branch"],
	issue: ["create", "new", "comment", "close", "edit", "reopen", "delete", "transfer", "lock", "unlock", "pin", "unpin", "develop", "artifact create", "artifact new", "artifact edit", "artifact delete"],
	release: ["create", "new", "delete", "delete-asset", "edit", "upload"],
	repo: ["create", "new", "delete", "edit", "rename", "archive", "unarchive", "fork", "sync", "deploy-key add", "deploy-key delete", "autolink create", "autolink new", "autolink delete"],
	workflow: ["run", "enable", "disable"], run: ["rerun", "cancel", "delete"], cache: ["delete"],
	secret: ["set", "delete", "remove"], variable: ["set", "delete", "remove"], label: ["create", "edit", "delete", "clone"],
	gist: ["create", "new", "edit", "delete", "rename"], discussion: ["create", "comment", "edit"], "agent-task": ["create"], "agent-tasks": ["create"], agent: ["create"], agents: ["create"], skill: ["publish"], skills: ["publish"],
	project: ["create", "close", "copy", "delete", "edit", "link", "unlink", "mark-template", "field-create", "field-delete", "item-add", "item-archive", "item-create", "item-delete", "item-edit"],
	codespace: ["create", "delete", "edit", "rebuild", "stop", "ports visibility"], cs: ["create", "delete", "edit", "rebuild", "stop", "ports visibility"], "ssh-key": ["add", "delete"], "gpg-key": ["add", "delete"],
	search: [] as string[],
}));
// The gh api paths of a comment, a review or an issue. Each other write (a merge, a deployment, GraphQL) is in no grant.
const API_MESSAGE = /^\/?repos\/[^/]+\/[^/]+\/(issues|pulls\/(\d+\/)?(comments|reviews))(\/[^.%]*)?$/;
function skipOptions(words: string[], index: number, withValue: readonly string[]): number {
	while (words[index]?.startsWith("-")) {
		const option = words[index++]!;
		if (option === "--") break;
		if (withValue.includes(option)) index++;
	}
	return index;
}

// The only options of git push that a grant covers. Each other one can force, delete, or push more than the named branch.
const PUSH_OPTION = /^(-[uqvn46]+|--(set-upstream|quiet|verbose|dry-run|no-verify|progress|porcelain|atomic|ipv4|ipv6))$/;
// A name that the shell and Git leave as it is: no variable, no pattern, no `+` (a force).
const NAME = /^\w[\w./-]*$/;
/** The branches that `git push <args>` adds commits to, none when it names none; undefined when it does something else. */
function pushedBranches(args: string[]): string[] | undefined {
	const [remote = "origin", ...refs] = args.filter(w => !PUSH_OPTION.test(w));
	if (!/^\w[\w.-]*$/.test(remote)) return undefined;   // another option, or the URL or folder of a repository
	const branches = refs.map(ref => {
		const [from, to = from, ...more] = ref.split(":");
		return !more.length && NAME.test(from!) && NAME.test(to!) ? to!.replace(/^refs\/heads\//, "") : "HEAD";
	});
	return branches.some(b => /^(HEAD|main|master|refs\/.*)$/.test(b)) ? undefined : branches;
}

const ISSUE = /^#?\d+$|\/issues\/\d+$/;
const PR_NUMBER = /^\d+$/, PR_URL = /^https?:\/\/\S+\/pull\/\d+$/;
/** What the arguments of `gh pr <verb>` name: a PR number, a PR URL or a branch. undefined when that is not clear. */
function prTarget(args: string[]): string | undefined {
	const at = args.findIndex((w, i) => i === 0 ? !w.startsWith("-") : (PR_NUMBER.test(w) || PR_URL.test(w))
		// Not the value of an option (--subject 7).
		&& (!args[i - 1]!.startsWith("-") || /^(-s|--(approve|auto|merge|rebase|request-changes|squash))$/.test(args[i - 1]!)));
	return at < 0 ? undefined : args[at];
}

/** The branch that `gh pr create <args>` opens the PR from: only --head names it. */
const headOption = (args: string[]) => args.map((w, i) => /^(--head|-[a-z]*H)$/.test(args[i - 1] ?? "") ? w : /^--head=(.+)$/.exec(w)?.[1]).filter(Boolean).at(-1);
/** The number of the issue that the arguments of `gh issue <verb>` name first; undefined when they can name more than one. */
const issueTarget = (args: string[]) => args.filter(w => ISSUE.test(w)).length === 1 ? /(\d+)$/.exec(prTarget(args) ?? "")?.[1] : undefined;

/** The folder in which the gh of a command runs, or undefined when that, or its repository, is not clear. */
function ghFolder(command: string, cwd: string): string | undefined {
	const cd = /^\s*cd\s+(?:"([^"$`\\]+)"|'([^']+)'|(\/[\w./@+-]*))\s*(?:&&|;|\n)/.exec(command);
	if (/(^|[^\w-])(cd|chdir|env|popd|pushd|set-default|ssh)\s|\bGH_(REPO|HOST)=/.test(command.slice(cd?.[0].length ?? 0))) return undefined;
	return cd ? resolve(cwd, cd[1] ?? cd[2] ?? cd[3]!) : cwd;
}

/** The grant action (bouncer-grants) of each outward command in a bash command: push, pr, merge, comment, close, status,
 *  or message for any other write to a PR or an issue; other (a force push, a delete, a deploy, a secret) is in no
 *  grant, so the user confirms each. words: what can name the ticket, none when the target is not clear. pr: the number
 *  or URL of the PR it writes to, whose head branch names the ticket. Empty: the command only reads. */
export type Outward = { action: string; text: string; words: string[]; pr?: string; repo?: string; branch?: string };
export function outwardActions(command: string): Outward[] {
	const out: Outward[] = [];
	for (const words of callCommands(command)) {
		const here = words.indexOf("<<<");
		if (here >= 0 && !readsText(words)) out.push(...outwardActions(words[here + 1] ?? ""));
		let joined = false;
		// Each word can be the command: a shell word (then, do) or a wrapper (timeout, xargs) before it cannot hide a write.
		for (let at = 0; at < words.length; at++) {
			if (ASSIGNMENT.test(words[at]!)) continue;
			const fed = words.slice(0, at + 1).some(w => FEEDERS.has(basename(w)));
			const name = basename(words[at]!), value = words[at - 1]?.startsWith("-");   // sudo -u git: can be no command
			if (name === "command" && /^-p*[vV]/.test(words[at + 1] ?? "")) break;
			if (READERS.has(name)) { if (value) continue; break; }
			const nested = (text: string) => outwardActions(text).map(a => fed ? { action: a.action, text: a.text, words: [] } : a);
			if (EVALS.has(name) || name === "env" && words.some(w => /^(-\w*S|--split-string)/.test(w))) {
				// Once a command: the joined text holds the next wrappers. The joined words lose their quotes, so the words count too.
				if (!joined) out.push(...nested(words.slice(at + 1).join(" ")));
				joined = true;
				continue;
			}
			if (SHELLS.has(name)) {
				const option = words.findIndex((w, i) => i > at && /^-[a-z]*c[a-z]*$/.test(w));
				if (option < 0) continue;
				out.push(...nested(words[option + 1] ?? ""));
				break;
			}
			if (name === "git") {
				const next = skipOptions(words, at + 1, gitOptions), verb = words[next] ?? "", rest = words.slice(next + 1);
				if (["push", "send-pack"].includes(verb) || ["subtree", "lfs"].includes(verb) && rest.includes("push")) {
					const configured = words.slice(at, next).some(w => /^(-c|--config-env=?)?(branch|push|remote|url)\./i.test(w));
					const branches = verb !== "push" ? [] : configured ? undefined : pushedBranches(rest);
					if (!branches) out.push({ action: "other", text: "git push", words: [] });
					else if (fed || !branches.length) out.push({ action: "push", text: "git push", words: [] });
					else out.push(...branches.map(b => ({ action: "push", text: "git push", words: [b] })));
				}
				// Their options and arguments hold a command: foreach 'git push', -x 'git push'.
				else if (["bisect", "rebase", "submodule"].includes(verb)) out.push(...outwardActions(rest.join(" ")));
				else if (value) continue;
				break;
			}
			if (name === "gh") {
				// The first command group after gh, whatever options come before it: an unknown option cannot hide a write.
				const found = words.findIndex((w, i) => i > at && (GH_WRITES.has(w) || w === "api"));
				const group = found < 0 ? skipOptions(words, at + 1, ghOptions) : found, kind = words[group] ?? "";
				const next = skipOptions(words, group + 1, ghOptions), verb = words[next] ?? "", sub = words[skipOptions(words, next + 1, ghOptions)], writes = GH_WRITES.get(kind) ?? [];
				// gh api writes with a method other than GET or HEAD (-X POST, -XPOST, --method=POST), else with a field or an input.
				const args = words.slice(group + 1);
				const method = args.map((w, i) => /^(-i*X|--method)$/.test(w) ? args[i + 1] : /^(?:-i*X=?|--method=)(.+)$/.exec(w)?.[1]).filter(Boolean).at(-1);
				const api = kind === "api" && (method ? !/^(GET|HEAD)$/i.test(method) : args.some(w => /^(-i*[fF]|--(raw-)?field(=|$)|--input(=|$))/.test(w)));
				if (api || writes.includes(verb) || writes.includes(`${verb} ${sub}`)) {
					const loses = kind === "pr" && args.some(w => /^(--(admin|delete-branch)(=.*)?|-[a-z]*d.*)$/.test(w)) && ["merge", "close"].includes(verb)
						|| [verb, sub].includes("delete") || verb === "update-branch" && args.some(w => /^--rebase/.test(w)) || /^delete$/i.test(method ?? "");
					const path = api ? args.find(w => API_MESSAGE.test(w)) : undefined;
					const action = loses ? "other" : api ? (path ? "message" : "other") : !["pr", "issue"].includes(kind) ? "other"
						: kind === "pr" && ["create", "new", "revert"].includes(verb) ? "pr" : verb === "merge" ? "merge" : verb === "update-branch" ? "push"
						: verb === "comment" || verb === "review" ? "comment" : verb === "close" ? "close" : verb === "edit" ? "status" : "message";
					const text = `gh ${kind}${api ? "" : ` ${verb}`}`;
					const [, apiRepo, apiNumber] = /^\/?repos\/([^/]+\/[^/]+)\/(?:issues|pulls)\/(\d+)(?:\/|$)/.exec(path ?? "") ?? [];
					const rest = words.slice(next + 1), creates = ["create", "new"].includes(verb);
					const target = api ? apiNumber : kind === "issue" ? (creates ? undefined : issueTarget(rest)) : kind !== "pr" ? undefined : creates ? headOption(rest) : prTarget(rest);
					const pr = !fed && !creates && kind !== "issue" && target && (PR_NUMBER.test(target) || PR_URL.test(target)) ? target : undefined;
					const repo = apiRepo ?? words.map((w, i) => /^(--repo|-[a-z]*R)$/.test(words[i - 1] ?? "") ? w : /^(?:--repo=|-[a-z]*R)(.+)$/.exec(w)?.[1]).filter(Boolean).at(-1);
					const named = target && NAME.test(target) && (api || !pr) ? [target] : [];
					out.push({ action, text, words: fed ? [] : named, ...(pr ? { pr } : {}), ...(repo ? { repo } : {}) });
				} else if (value) continue;
				break;
			}
		}
	}
	return [...new Map(out.map(a => [JSON.stringify(a), a])).values()];   // the joined text and the words can give one action twice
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

/** The outward actions that no grant covers. A grant line (`<TICKET> | <actions> | <words>`) covers an action when the
 *  action is in its list and its target names the ticket: a word of the command (the branch is the key in lower case), or
 *  the head branch of the PR. */
export function ungranted(actions: readonly Outward[], grants: string): string[] {
	const lines = grants.split("\n").map(l => l.split("|").map(x => x.trim())).filter(l => l.length >= 2 && l[0]);
	const names = (ticket: string, words: string[]) =>
		new RegExp(`(^|[^A-Za-z0-9-])${ticket.replace(/[^\w-]/g, "\\$&")}($|[^A-Za-z0-9-])`, "i").test(words.join(" "));
	return actions.filter(a => !lines.some(([ticket, granted]) =>
		granted!.split(/[\s,]+/).includes(a.action) && names(ticket!, [...a.words, a.branch ?? ""]))).map(a => a.text);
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
// The entry in the session file of a chat that ran bouncer-start, with its lane. A fork copies it; the model never reads it.
const STARTED = "bouncer-start";
const WATCH = /^bouncer-watch: \d+ notes? waits?\b/;

/** Each report of a bouncer-note digest with the session that sent it. */
export function digestReports(digest: string): { from: string; report: Report }[] {
	let from = "";
	const out: { from: string; report: Report }[] = [];
	for (const line of digest.split("\n")) {
		if (/^ticket: /.test(line)) out.pop();   // bouncer-note: the report is on the ticket of another session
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
	const global = globalThis as Record<symbol, symbol | undefined>;
	// Pi can load two copies and keep only one, so not the load but the first event decides which copy works.
	const copy = Symbol();
	const on = ((name: "session_start", handler: (event: unknown, ctx: unknown) => unknown) =>
		pi.on(name, (async (event: unknown, ctx: unknown) => (global[LOADED] ??= copy) === copy ? handler(event, ctx) : undefined) as never)) as unknown as ExtensionAPI["on"];
	let stop = (_reason: string) => {};
	// Pi loads the extension again after /reload, /new, /resume and /fork, in the same process.
	pi.on("session_shutdown", async event => {
		if (global[LOADED] !== copy) return;
		global[LOADED] = undefined;
		stop(event.reason);
	});
	// Every command of this session, and each script that the extension runs, reads the runtime from here (bouncer_config).
	process.env.BOUNCER_RUNTIME = "pi";
	const script = (name: string) => join(SCRIPTS, name);

	if (process.env.BOUNCER_BARTENDER === "1") {
		let corrected = false;
		on("tool_call", async (event, ctx) => {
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
		on("agent_before_settle", async (event, ctx) => {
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
		on("agent_settled", async () => { corrected = false; });
		return;
	}

	type Bouncer = { id: string; cwd: string; lane: string; key: string; watch?: { kill(): void }; pending: boolean; unseen: Set<string>; sent?: number; due?: string; dueSent?: string; dueRead?: Promise<void> };
	let bouncer: Bouncer | undefined;
	// True in each chat that ran bouncer-start, also when it does not hold the key: the gate asks there.
	let gated = false;
	let idle = () => true;
	const asked = (globalThis as unknown as Record<symbol, Map<string, string>>)[ASKED] ??= new Map();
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
		// A turn started while the digest ran: the user answers the list as it is, and the notes go when the turn settles.
		if (!idle()) { b.pending = true; return; }
		// As the Claude Code hook does: a NEEDS_INPUT question becomes its questions.md line, and the titles follow the report.
		for (const { from, report } of digestReports(text)) {
			if (report.status === "NEEDS_INPUT" && report.question) await ask(b, report.ticket, askLine(report.ticket, from, report.question));
			await syncTitles(b, report);
		}
		if (text && silentDigest(text)) { await take(); return; }
		if (!idle()) { b.pending = true; return; }
		// The notes leave the list only when their turn starts (before_agent_start), as the Claude Code hook takes them
		// only once the prompt entered: a message that Esc drops from the queue leaves them for the next delivery.
		b.sent = notes.upto;
		await (b.dueRead ?? Promise.resolve());
		pi.sendMessage({ customType: "bouncer-note", content: text ? `${notes.text}\n\n${NOTE}\n${text}` : notes.text, display: true, details: { upto: notes.upto } },
			{ triggerTurn: true, deliverAs: "followUp" });
	};

	// As autoAsk in hooks/register.tsx: it replaces only the line that it wrote itself, and writes no line a second time.
	// unseen: a line whose note started no turn yet. One that left the list before that got the answer to the line before it.
	const ask = async (b: Bouncer, ticket: string, line: string) => {
		const old = queueLines(read(join(b.key, "questions.md"))).find(l => questionItem(l).ticket === ticket)?.replace(/ \| at: \S+\s*$/, "");
		if ((asked.get(ticket) === line && (old !== undefined || !b.unseen.has(line))) || (old !== undefined && asked.get(ticket) !== old)) return;
		const ran = await exec([script("bouncer-questions"), "add", line], { env: env(b), cwd: b.cwd });
		if (ran.code === 0) { asked.set(ticket, line); b.unseen.add(line); }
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

	const keyDir = async (cwd: string, lane: string) => {
		const data = await exec([script("bouncer-data"), "--repo"], { cwd, env: { ...process.env, ...(lane ? { BOUNCER_LANE: lane } : {}) } });
		return data.code === 0 ? data.stdout.trim() : undefined;
	};
	const ownerOf = (key: string) => read(join(key, "bouncer")).trim();
	// Two Pi processes can open one session file: the key also has the process that holds it.
	// shortcut: a new process can get the number of a dead one; the chat then needs bouncer-start again. Keep the start time too if that happens.
	const heldElsewhere = (key: string) => {
		const pid = Number(read(join(key, "bouncer.pid")));
		if (!pid) return false;
		try { process.kill(pid, 0); } catch { return false; }
		return pid !== process.pid;
	};
	const hold = (key: string, id: string) => { for (const [file, value] of [["bouncer.pid", id && String(process.pid)], ["bouncer", id]]) writeFileSync(join(key, file!), value!); };
	const start = async (cwd: string, lane: string, id: string) => {
		const key = await keyDir(cwd, lane);
		if (!key) return;
		bouncer = { id, cwd, lane, key, pending: false, unseen: new Set() };
		// One Bouncer a key: take the key only when it is free or this session's (bouncer-preflight prints the fix else).
		const owner = ownerOf(key);
		if (!owner || owner === id && !heldElsewhere(key)) hold(key, id);
		// bouncer-watch blocks on the notes file (no timer wakes the model) and prints one line a batch, or a check-back.
		const b = bouncer;
		b.watch = watchWith(cwd, env(b), line => {
			if (bouncer !== b) return;
			if (WATCH.test(line)) void deliver();
			else if (line.startsWith("bouncer-watch: ")) pi.sendMessage({ customType: "bouncer", content: line, display: true }, { triggerTurn: true, deliverAs: "followUp" });
		});
	};
	stop = reason => {
		const b = bouncer;
		bouncer = undefined;
		if (!b) return;
		b.watch?.kill();
		// After /reload the same chat goes on: it keeps its key, and session_start finds it.
		if (reason !== "reload" && ownerOf(b.key) === b.id && !heldElsewhere(b.key)) hold(b.key, "");
	};

	on("session_start", async (_event, ctx) => {
		idle = () => ctx.isIdle();
		const started = ctx.sessionManager.getEntries().filter(e => e.type === "custom" && e.customType === STARTED).at(-1) as { data?: { lane?: string } } | undefined;
		if (!started) return;
		gated = true;
		// The key is still this session's after /reload or a crash, and no other Pi has this chat: it goes on as the Bouncer. Else only bouncer-start takes it.
		const lane = started.data?.lane ?? "", id = ctx.sessionManager.getSessionId(), key = await keyDir(ctx.cwd, lane);
		if (key && ownerOf(key) === id && !heldElsewhere(key)) await start(ctx.cwd, lane, id);
	});
	// After the Bouncer's own bouncer-questions call (add, done), as the Claude Code hook does after it.
	on("tool_result", async event => {
		if (bouncer && event.toolName === "bash" && /bouncer-questions/.test(String((event.input as { command?: unknown }).command ?? ""))) await syncTitles(bouncer);
	});
	// Pi has no auto mode. The Bouncer runs an outward command (a push, a PR, a merge, a comment) with no question only
	// under the ticket's grant, which holds the user's yes; else the user confirms the exact command. No interface: refused.
	// The skill's first step is bouncer-start: from then on this session is the Bouncer of its key. One handler, so a
	// command that runs bouncer-start and an outward command together passes the gate first.
	on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash") return;
		const command = String((event.input as { command?: unknown }).command ?? "");
		const starts = !bouncer && startsBouncer(command);
		if (!gated && !starts) return;
		const cwd = bouncer?.cwd ?? ctx.cwd;
		const actions = outwardActions(command);
		if (actions.length) {
			const grants = await exec([script("bouncer-grants"), "list"], { env: bouncer ? env(bouncer) : process.env, cwd });
			// A PR named by its number or URL: its head branch names the ticket. Its repo is the one that the command names,
			// else the one of the folder where the command runs gh.
			for (const a of actions) {
				const folder = a.repo || PR_URL.test(a.pr ?? "") ? cwd : ghFolder(command, cwd);
				if (!a.pr || !folder) continue;
				const head = await exec(["gh", "pr", "view", a.pr, ...(a.repo ? ["-R", a.repo] : []), "--json", "headRefName", "-q", ".headRefName"], { cwd: folder });
				if (head.code === 0) a.branch = head.stdout.trim();
			}
			const asks = ungranted(actions, grants.stdout);
			if (asks.length && (!ctx.hasUI || !(await ctx.ui.confirm("Bouncer: no grant covers " + asks.join(", "), command))))
				return { block: true, reason: `No grant covers ${asks.join(", ")} and the user did not confirm: ${command}` };
		}
		if (!starts) return;
		const lane = /\bBOUNCER_LANE=([a-z0-9-]+)/.exec(command)?.[1] ?? "";
		gated = true;
		pi.appendEntry(STARTED, { lane });
		await start(ctx.cwd, lane, ctx.sessionManager.getSessionId());
	});
	// A note that came while a turn ran goes when the session settles; due is read once a turn, never on a render.
	on("agent_settled", async event => {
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
	on("before_agent_start", async event => {
		const b = bouncer;
		if (!b) return;
		const upto = event.messageType === "custom" && event.message.customType === "bouncer-note" ? (event.message.details as { upto?: number } | undefined)?.upto : undefined;
		if (upto !== undefined) {
			await exec([script("bouncer-sessions"), "notes", "--take", "--upto", String(upto)], { env: env(b), cwd: b.cwd });
			b.unseen.clear();
			if (b.sent === upto) b.sent = undefined;
		}
		await (b.dueRead ?? Promise.resolve());
		if (b.due === undefined || b.due === b.dueSent) return;
		b.dueSent = b.due;
		if (b.due) return { message: { customType: "bouncer-due", content: `${DUE}\n${b.due}`, display: false } };
	});
}
