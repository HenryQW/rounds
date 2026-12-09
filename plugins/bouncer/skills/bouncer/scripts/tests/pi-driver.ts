// The Pi side of tests/conformance.sh: it loads pi/extension.ts with a stand-in for Pi's ExtensionAPI and the real
// scripts, plays one event, and prints what the extension did as one JSON line. Run: node pi-driver.ts <plugin> <case> [...]
//   runtime                          the runtime that the extension's process gives each command
//   settle <session> <answer>...     one Bartender turn: agent_before_settle with each answer until it settles; prints the corrections
//   tool <session> <command>         a Bartender's bash call: blocked or not
//   bouncer <seconds> <shell>        the Bouncer: bouncer-start, then <shell> (it adds notes), then <seconds> of quiet; prints each wake
//   gate <command>                   the Bouncer, with no interface: is its bash call blocked
import { spawn, spawnSync } from "node:child_process";
import { join } from "node:path";

const [plugin, kind, ...args] = process.argv.slice(2);
const handlers = new Map<string, ((event: unknown, ctx: unknown) => unknown)[]>();
const wakes: { content: string; triggerTurn?: boolean; at: number }[] = [];
const pi = {
	on: (name: string, handler: (event: unknown, ctx: unknown) => unknown) => handlers.set(name, [...(handlers.get(name) ?? []), handler]),
	sendMessage: (message: { content: string }, options: { triggerTurn?: boolean }) => wakes.push({ content: message.content, triggerTurn: options?.triggerTurn, at: Date.now() }),
};
const emit = async (name: string, event: unknown, ctx: unknown) => {
	let last: unknown;
	for (const h of handlers.get(name) ?? []) last = (await h(event, ctx)) ?? last;
	return last;
};
const ctx = (id: string) => ({ cwd: process.cwd(), isIdle: () => true, hasUI: false, sessionManager: { getSessionId: () => id } });
const { default: load } = await import(join(plugin!, "pi", "extension.ts"));
load(pi as never);

if (kind === "runtime") {
	console.log(JSON.stringify({ runtime: spawnSync(join(plugin!, "skills/bouncer/scripts/bouncer-sessions"), ["runtime"], { encoding: "utf8" }).stdout.trim() }));
} else if (kind === "settle") {
	const [id, ...answers] = args;
	const corrections: string[] = [];
	for (const answer of answers) {
		const out = await emit("agent_before_settle", { type: "agent_before_settle", entries: [], continue: false, outcome: "completed",
			context: { contextMessages: [{ role: "user", content: "x" }, { role: "assistant", content: [{ type: "text", text: answer }] }] } }, ctx(id!)) as { continue?: boolean; entries?: { content: string }[] } | undefined;
		if (!out?.continue) break;
		corrections.push(out.entries!.at(-1)!.content);
	}
	console.log(JSON.stringify({ corrections }));
} else if (kind === "tool") {
	const [id, command] = args;
	const out = await emit("tool_call", { toolName: "bash", input: { command } }, ctx(id!)) as { block?: boolean; reason?: string } | undefined;
	console.log(JSON.stringify({ blocked: Boolean(out?.block), reason: out?.reason ?? "" }));
} else if (kind === "gate") {
	const id = process.env.PI_SESSION_ID!;
	await emit("tool_call", { toolName: "bash", input: { command: join(plugin!, "skills/bouncer/scripts/bouncer-start") } }, ctx(id));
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
	await new Promise(r => setTimeout(r, Number(seconds) * 1000));
	const owner = spawnSync("/bin/bash", ["-c", 'cat "$(BOUNCER_LANE= "$0"/skills/bouncer/scripts/bouncer-data --repo)/bouncer"', plugin!], { encoding: "utf8" }).stdout.trim();
	await emit("session_shutdown", { type: "session_shutdown", reason: "quit" }, ctx(id));
	console.log(JSON.stringify({ owner, wakes: wakes.map(w => ({ triggerTurn: w.triggerTurn, digest: /Bouncer note digest/.test(w.content), at: new Date(w.at).toISOString(), text: w.content.slice(0, 200) })) }));
}
process.exit(0);
