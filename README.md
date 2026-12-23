<p align="center"><img src="website/public/icon.png" width="96" alt="Rounds icon"></p>

<h1 align="center">Rounds</h1>

<p align="center">Make every round count.</p>

<p align="center"><a href="https://rounds.henry.wang">Docs</a> · <a href="LICENSE">MIT License</a> · Made with <a href="https://henry.wang">Henry</a> by AI 🤖.</p>

Rounds is a native macOS app that shows the live state of your AI coding sessions from Claude Code, Codex, pi (any model), herdr and Orca bots in one list. A pill at the screen edge shows how many sessions run and turns orange when one needs you. Hover over the pill to open the session window, then press Return to go to a session.

Your agents work in parallel, but your attention does not. By [Amdahl's law](https://en.wikipedia.org/wiki/Amdahl%27s_law) (Gene Amdahl, 1967), the part of a job that cannot run in parallel limits the total speed-up. With many agents, that part is you: you read, decide and approve one session at a time. More agents cannot finish work faster than you can answer them, so your attention is the scarcest resource. Rounds helps you spend it only where your judgment changes the result: you look when a session needs you, not to check if it does.

The name is a round of drinks, one for each session. When nothing needs you, Rounds asks: "🍹 Another round?"

![The session window](website/public/screenshots/window-light.png)

## Features

- **Pill at the screen edge:** blue with the running count while sessions run, green when an agent finished and its result waits for you, and orange or red when a session needs your input or failed (it peeks out until you look). Its count is always the Last Call count.
- **One list for every agent:** Claude Code, Codex, pi sessions on any model pi runs (Claude, GPT, Gemini, DeepSeek, Qwen, local models and more) in any terminal, herdr agents, and your chats with Orca bots (off until you turn them on); grouped by project. Child sessions show under their parent, as Direct (the same folder) or Isolated (a folder of their own).
- **Tiles:** Last Call (Your Turn), On Tap (Running), Served (Quiet) and Aged (Older). Each tile filters the list.
- **Live state from hooks:** Needs input, Failed, Working, Background, Ready, Finished, Stopped and Offline, with the tool or question as detail. Working rows show a small glass that fills and empties.
- **Marks:** Star, Mark as Done and Hide, with Undo.
- **House Rules (off by default):** approves teammates' pull requests and merges your own on a timer, with the `gh` CLI. Your pull requests that need you are rows of Last Call, and the pill counts them. Turn it on in Settings, on the Schedule page of the House Rules section. See [House Rules](https://rounds.henry.wang/house-rules).
- **Keyboard first:** a global shortcut, ↑ ↓ and Return, and ⌘1 to ⌘5 for the tiles.

## Requirements

- macOS 27 or later.
- To build from source: Xcode Command Line Tools (`xcode-select --install`). Xcode is not needed.
- At least one agent: Claude Code in the Claude desktop app (the Code tab), Codex, pi, herdr, or Orca. Rounds does not read Claude Code sessions started in a terminal, except inside herdr.

## Install

Paste this line in Terminal. It downloads Rounds, checks its signature, installs it in `/Applications` and opens it:

```sh
curl -fsSL https://rounds.henry.wang/install.sh | sh
```

Homebrew and the disk image are for special cases: see [Other ways to install](https://rounds.henry.wang/install#other-ways-to-install).

To build from source:

```sh
git clone https://github.com/HenryQW/rounds.git
cd rounds
scripts/bundle.sh --install
open /Applications/Rounds.app
```

Then open Settings (right-click the pill) > Agents and click Install… in the Claude Code, Codex and pi rows. Each install shows what it writes before it writes, and keeps a backup of the file it changes. An agent without its hooks or extension is off.

## Development

| Task | Command |
|---|---|
| Run the tests | `scripts/test.sh --no-parallel` |
| Check Swift module boundaries | `scripts/check-architecture.sh` |
| Build, sign and install the app | `scripts/bundle.sh --install` |
| Make the disk image | `scripts/dmg.sh` |
| Make a release | Push a tag `v<VERSION>`; see `website/docs/release.md` |
| Render the app icon | `swift scripts/make-icon.swift` |
| Take the README picture (demo data) | `scripts/screenshots.sh` |
| Run the docs site | `cd website && pnpm install && pnpm dev` |

See the [architecture map](docs/architecture.md) for module boundaries and state owners. The design is in [DESIGN.md](DESIGN.md), the terms in [GLOSSARY.md](GLOSSARY.md), and the behavior in [docs/spec.md](docs/spec.md).

## Privacy

House Rules, when you turn it on, calls `gh` with your own login for your pull requests and for the repositories in its settings; the organization rules below do not apply to it. Rounds reads local session files, the state its hooks and pi extension write, and herdr's local socket. When you turn on Orca, it also runs Orca's own command to read your bot chats, and no data of these chats leaves your Mac. It checks for updates. Ticket lookups and remote alerts need an organization rule and permission for each destination. Unknown or conflicting projects stay local. Linear and GitHub lookups send branch names, pull request links and issue IDs. Telegram and Bark alerts send the session state, title, detail and folder name. **Report a Bug** in Settings opens a GitHub issue page with the versions filled in, and you choose whether to send it.

## License

[MIT](LICENSE) © 2026 Henry Wang. The Claude, Codex, pi, herdr and Orca icons belong to their owners. Rounds shows them only to name each agent.
