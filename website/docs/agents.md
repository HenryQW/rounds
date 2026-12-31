---
title: Agents
description: "The tools Rounds reads: Claude Code, Codex, pi agents on any model, herdr and Orca. What each agent reports, and how to turn an agent on or off."
---

An agent is the tool that runs a session and reports its state. Rounds reads Claude Code, Codex and pi directly, the agents that herdr runs, and your chats with Orca bots. pi can run almost any model (Claude, GPT, Gemini, DeepSeek, Qwen, local models and more), so Rounds shows your sessions on all of them in one list. An agent is On or Off. The session window shows only sessions of agents that are On.

| Agent | On when | Off when |
| --- | --- | --- |
| Claude Code | Its hooks are installed. | Its hooks are not installed. |
| Codex | Its hooks are installed. | Its hooks are not installed. |
| pi | Its extension is installed. | Its extension is not installed. |
| herdr | herdr runs and Rounds is connected to it. | herdr does not run, or is not found. |
| Orca | You turn on its switch in Settings. | The switch is off (the default). |

## Claude Code

Rounds reads the session files of the Claude desktop app, and the hook state that the hooks write. Open a session from Rounds with a double-click on its row, or Return. Claude must be allowed to open links.

## Codex

Rounds reads the Codex threads on this Mac, with hooks for live state. Codex has no link for a new thread, so Another round? only opens the Codex app.

## pi

Rounds shows each pi session on this Mac, in any terminal, on any model that pi runs: Claude, GPT, Gemini, DeepSeek, Qwen, local models and more. It reads the session files in `~/.pi/agent/sessions`. For live state, Rounds installs a small pi extension, `~/.pi/agent/extensions/rounds.ts`. The extension writes the state of each session (working, a dialog that waits for you, done, failed, stopped) to a local file. It writes no prompt and no model text. pi loads the extension when a session starts, so restart a pi that already runs.

A double-click on a pi row, or Return, brings its terminal or its herdr pane to the front. A pi session shows only while pi runs it: when you close its herdr pane or terminal, or quit pi, its row goes. A forked pi session shows under the session it came from. A subagent that the `acp_delegate` tool (billion-context) starts shows under the pi session that started it, while it runs.

## herdr

Rounds shows each agent that runs in herdr (pi, Claude, droid and more), from your local herdr server, through herdr's socket. An agent with no session file shows only while it waits for you, or as a subagent when Rounds knows its parent. A double-click on an agent row, or Return, brings its pane to the front. A pi session in herdr shows once, as the herdr agent; when herdr does not run, it shows as a pi session.

Rounds works best with [Henry Pi Harness](https://pi.henry.wang). One script installs pi, herdr and the harness, so the pi agents show in Rounds with their states.

## Orca

Rounds shows your chats with the bots of the Orca app on this Mac, and of each other Mac that you paired with it. Orca must be in `/Applications` and run. A chat on another Mac shows the name of that Mac. Turn on Orca in Settings, on the Agents page. When Rounds cannot reach another Mac, that page says so, and the chats of that Mac go out of the list after 1 minute. A chat that asks you a question or a permission, a chat that failed, and a chat with an Item that needs you are in Last Call. A finished chat stays in the list, but it is not in Last Call and the pill does not count it. A worker that a chat starts shows as a subagent under that chat while it runs. The chat stays in the list for that time, also when you cleared it from the list in Orca. A worker with an Item that needs you has its own row in Last Call. A double-click, or Return, opens the chat, or the workspace of the worker, in Orca. A chat on another Mac opens in Orca on that Mac. Rounds sends no data of these chats to another service.

To turn Claude Code, Codex or pi Off, open its status menu in Settings, on the Agents page, and choose Remove Hooks or Remove Extension. If the row needs repair or an update, use its secondary actions menu to remove it. To turn Orca Off, turn off its switch.
