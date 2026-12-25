// The Pi side of tests/conformance.sh: it loads pi/extension.ts with a stand-in for Pi's ExtensionAPI and the real
// scripts, plays one event, and prints what the extension did as one JSON line. Run: node pi-driver.ts <plugin> <case> [...]
//   runtime                          the runtime that the extension's process gives each command
//   settle <session> <answer>...     Bartender turns: agent_before_settle with each answer; a run that does not continue
//                                    settles (agent_settled); ABORT is a run that Esc ends; prints the corrections
//   tool <session> <command>         a Bartender's bash call: blocked or not
//   outward <command>...             the outward actions of each command, one JSON line each
//   bouncer <seconds> <shell>        the Bouncer: bouncer-start, then <shell> (it adds notes), then <seconds> of quiet; prints each wake
//   gate <command>                   the Bouncer, with no interface: is its bash call blocked ($PI_DRIVER_FRESH: no
//                                    bouncer-start before it, so the command itself may start the Bouncer)
//   play <step>...                   a chat over more than one load of the extension; prints the answer of each bash, owner and
//                                    watches step. open=<session>,<reason>: Pi loads the extension, then session_start;
//                                    copy: Pi loads it from a second place; drop=<session>,<reason>: Pi loads it from two
//                                    places and keeps only the second copy, then session_start;
//                                    close=<reason>: session_shutdown; crash: Pi ends with no event; bash=<command>: blocked or
//                                    not; owner: the session that holds the key; owner=<session>: that session takes it;
//                                    watches: how many bouncer-watch run; ran=<session>: that session file has its
//                                    bouncer-start; second=<step> <step>...: another Pi process plays these steps
//   unread                           a script that ends and does not read its input: its exit code
// PI_DRIVER_TURN=<script>;<text>;<shell>: the user starts a turn while the first call of <script> with <text> runs; the
// turn runs <shell>, then settles.
// A wake of the Bouncer starts its turn (before_agent_start, then agent_settled), unless $PI_DRIVER_NO_START: Esc
// cleared the queued message before its turn started.
import { spawn, spawnSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [plugin, kind, ...args] = process.argv.slice(2);
const handlers = new Map<string, ((event: unknown, ctx: unknown) => unknown)[]>();
const wakes: { content: string; triggerTurn?: boolean; at: number }[] = [];
type Entry = { type: "custom"; customType: string; data?: unknown };
const chats = new Map<string, Entry[]>();   // what Pi keeps in each session file
const entriesOf = (id: string) => { if (!chats.has(id)) chats.set(id, []); return chats.get(id)!; };
let current = process.env.PI_SESSION_ID ?? "";
const pi = {
	appendEntry: (customType: string, data?: unknown) => { entriesOf(current).push({ type: "custom", customType, data }); },
	on: (name: string, handler: (event: unknown, ctx: unknown) => unknown) => handlers.set(name, [...(handlers.get(name) ?? []), handler]),
	sendMessage: (message: { content: string; customType?: string; details?: unknown }, options: { triggerTurn?: boolean }) => {
		wakes.push({ content: message.content, triggerTurn: options?.triggerTurn, at: Date.now() });
		if (!options?.triggerTurn) return;
		turns = turns.then(async () => {
			if (!process.env.PI_DRIVER_NO_START) await emit("before_agent_start", { type: "before_agent_start", messageType: "custom", message }, ctx(process.env.PI_SESSION_ID!));
			await emit("agent_settled", { type: "agent_settled", aborted: Boolean(process.env.PI_DRIVER_NO_START) }, ctx(process.env.PI_SESSION_ID!));
		});
	},
};
let turns = Promise.resolve();
const emit = async (name: string, event: unknown, ctx: unknown) => {
	let last: unknown;
	for (const h of handlers.get(name) ?? []) last = (await h(event, ctx)) ?? last;
	return last;
};
const ctx = (id: string) => ({ cwd: process.cwd(), isIdle: () => !busy, hasUI: false, sessionManager: { getSessionId: () => id, getEntries: () => entriesOf(id) } });
const { default: load, outwardActions, run } = await import(join(plugin!, "pi", "extension.ts"));
const [, turnScript, turnText, turnShell] = /^([^;]*);([^;]*);(.*)$/s.exec(process.env.PI_DRIVER_TURN ?? "") ?? [];
let busy = false, turned = false;
const withTurn: typeof run = async (argv, options) => {
	const starts = Boolean(turnScript) && !turned && argv.some(a => a.endsWith(turnScript!)) && (argv.join(" ") + (options?.stdin ?? "")).includes(turnText!);
	if (starts) turned = busy = true;
	const ran = await run(argv, options);
	if (starts) setTimeout(async () => {
		await new Promise(r => spawn("/bin/bash", ["-c", turnShell!], { stdio: "inherit" }).on("close", r));
		busy = false;
		await emit("agent_settled", { type: "agent_settled", aborted: false }, ctx(process.env.PI_SESSION_ID!));
	}, 1000);
	return ran;
};
if (kind !== "play") load(pi as never, withTurn);
const ownerFile = () => join(spawnSync(join(plugin!, "skills/bouncer/scripts/bouncer-data"), ["--repo"], { encoding: "utf8" }).stdout.trim(), "bouncer");

if (kind === "runtime") {
	console.log(JSON.stringify({ runtime: spawnSync(join(plugin!, "skills/bouncer/scripts/bouncer-sessions"), ["runtime"], { encoding: "utf8" }).stdout.trim() }));
} else if (kind === "settle") {
	const [id, ...answers] = args;
	const corrections: string[] = [];
	for (const answer of answers) {
		if (answer === "ABORT") { await emit("agent_settled", { type: "agent_settled", aborted: true }, ctx(id!)); continue; }
		const out = await emit("agent_before_settle", { type: "agent_before_settle", entries: [], continue: false, outcome: "completed",
			context: { contextMessages: [{ role: "user", content: "x" }, { role: "assistant", content: [{ type: "text", text: answer }] }] } }, ctx(id!)) as { continue?: boolean; entries?: { content: string }[] } | undefined;
		if (out?.continue) corrections.push(out.entries!.at(-1)!.content);
		else await emit("agent_settled", { type: "agent_settled", aborted: false }, ctx(id!));
	}
	console.log(JSON.stringify({ corrections }));
} else if (kind === "tool") {
	const [id, command] = args;
	const out = await emit("tool_call", { toolName: "bash", input: { command } }, ctx(id!)) as { block?: boolean; reason?: string } | undefined;
	console.log(JSON.stringify({ blocked: Boolean(out?.block), reason: out?.reason ?? "" }));
} else if (kind === "outward") {
	for (const command of args) console.log(JSON.stringify({ command, actions: outwardActions(command).map((a: { action: string }) => a.action).join(",") }));
} else if (kind === "play") {
	const answers: unknown[] = [];
	let watches = 0;
	const again = () => load(pi as never, undefined, () => { watches++; return { kill: () => { watches--; } }; });
	for (const step of args) {
		const [, name, value] = /^(\w+)=?(.*)$/s.exec(step)!;
		if (name === "open" || name === "drop") {
			const [id, reason] = value!.split(",");
			current = id!;
			handlers.clear();
			again();
			if (name === "drop") { handlers.clear(); again(); }
			await emit("session_start", { type: "session_start", reason }, ctx(current));
		} else if (name === "copy") again();
		else if (name === "close") await emit("session_shutdown", { type: "session_shutdown", reason: value }, ctx(current));
		else if (name === "crash") { delete (globalThis as Record<symbol, unknown>)[Symbol.for("rounds.bouncer.pi")]; watches = 0; writeFileSync(`${ownerFile()}.pid`, String(spawnSync("/usr/bin/true").pid)); }   // that process ended
		else if (name === "ran") entriesOf(value!).push({ type: "custom", customType: "bouncer-start", data: { lane: "" } });
		else if (name === "second") answers.push(spawnSync(process.execPath, [...process.execArgv, process.argv[1]!, plugin!, "play", ...value!.split(" ")], { encoding: "utf8" }).stdout.trim());
		else if (name === "bash") answers.push(Boolean((await emit("tool_call", { toolName: "bash", input: { command: value } }, ctx(current)) as { block?: boolean } | undefined)?.block));
		else if (name === "owner" && value) writeFileSync(ownerFile(), value);
		else if (name === "owner") answers.push(readFileSync(ownerFile(), "utf8").trim() || "free");
		else if (name === "watches") answers.push(watches);
		else throw new Error(`no step ${step}`);
	}
	console.log(answers.join(" "));
} else if (kind === "unread") {
	console.log(JSON.stringify({ code: (await run(["/usr/bin/true"], { stdin: "x".repeat(1 << 20) })).code }));
} else if (kind === "gate") {
	const id = process.env.PI_SESSION_ID!;
	if (!process.env.PI_DRIVER_FRESH) await emit("tool_call", { toolName: "bash", input: { command: join(plugin!, "skills/bouncer/scripts/bouncer-start") } }, ctx(id));
	const out = await emit("tool_call", { toolName: "bash", input: { command: args[0] } }, ctx(id)) as { block?: boolean } | undefined;
	await emit("session_shutdown", { type: "session_shutdown", reason: "quit" }, ctx(id));
	console.log(JSON.stringify({ blocked: Boolean(out?.block) }));
} else if (kind === "bouncer") {
	const [seconds, shell] = args;
	const id = process.env.PI_SESSION_ID!;
	await emit("session_start", { type: "session_start", reason: "startup" }, ctx(id));
	await emit("tool_call", { toolName: "bash", input: { command: `${join(plugin!, "skills/bouncer/scripts/bouncer-start")}` } }, ctx(id));
	await new Promise(r => setTimeout(r, 1500));   // bouncer-watch finds its key
	// Not spawnSync: the extension reads the watch's lines while the shell adds notes.
	await new Promise(r => spawn("/bin/bash", ["-c", shell!], { stdio: "inherit" }).on("close", r));
	// With $PI_DRIVER_NO_START its note stays in the list, so the shell cannot see that the wake came.
	for (let i = 0; process.env.PI_DRIVER_NO_START && !wakes.length && i < 100; i++) await new Promise(r => setTimeout(r, 200));
	await new Promise(r => setTimeout(r, Number(seconds) * 1000));
	await turns;
	const owner = spawnSync("/bin/bash", ["-c", 'cat "$(BOUNCER_LANE= "$0"/skills/bouncer/scripts/bouncer-data --repo)/bouncer"', plugin!], { encoding: "utf8" }).stdout.trim();
	await emit("session_shutdown", { type: "session_shutdown", reason: "quit" }, ctx(id));
	console.log(JSON.stringify({ owner, wakes: wakes.map(w => ({ triggerTurn: w.triggerTurn, digest: /Bouncer note digest/.test(w.content), at: new Date(w.at).toISOString(), text: w.content.slice(0, 200) })) }));
}
process.exit(0);
