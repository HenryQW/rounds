<p align="center"><img src="website/public/icon.png" width="96" alt="Rounds icon"></p>

<h1 align="center">Rounds</h1>

<p align="center">Make every round count.</p>

<p align="center"><a href="https://rounds.henry.wang">Docs</a> · <a href="LICENSE">MIT License</a> · Made with <a href="https://henry.wang">Henry</a> by AI 🤖.</p>

Rounds is a native macOS app that shows the live state of your AI coding sessions from Claude Code, Codex, pi (any model), herdr and Orca bots in one list. A pill at the screen edge shows how many sessions run, and turns orange when one needs you. Point at the pill to see the list. Click it, or press ⌥⌘Space, then press Return to go to a session.

Your agents work in parallel, but your attention does not. By [Amdahl's law](https://en.wikipedia.org/wiki/Amdahl%27s_law) (Gene Amdahl, 1967), the part of a job that cannot run in parallel limits the total speed-up. With many agents, that part is you: you read, decide and approve one session at a time. More agents cannot finish work faster than you can answer them, so your attention is the scarcest resource. Rounds helps you spend it only where your judgment changes the result: you look when a session needs you, not to check if it does.

The name is a round of drinks, one for each session. When nothing needs you, Rounds asks: "🍹 Another round?"

<p align="center"><img src="website/public/screenshots/window-light.png" width="420" alt="The session window: tiles with counts, then sessions of Claude Code, Codex, pi and Orca bots by project, and the House Rules line at the foot"></p>

## Features

- **Pill at the screen edge:** blue with the number of sessions that run, green when a result waits for you, orange when a session or a pull request needs you, and red when a session failed.
- **One list for every agent:** Claude Code, Codex, pi, herdr agents and Orca bots, grouped by project, with child sessions under their parent. pi and herdr sessions show from any terminal, on any model.
- **Last Call:** the sessions that wait for you and the results you did not open. Three more tiles filter the rest: On Tap (Running), Served (Quiet) and Aged (Older).
- **Live state from hooks:** Needs input, Failed, Working, Background, Ready, Finished, Stopped and Offline. **Why This State…** on a row shows why.
- **Orca bots (off by default):** your chats with the bots, the Items that need you and the running workers, also from other Macs that you paired with Orca. See [Agents](https://rounds.henry.wang/agents#orca).
- **House Rules (off by default):** on a timer, it approves teammates' pull requests or asks an Orca bot to review them, and merges your own. Your pull requests that need you come into Last Call. It uses the `gh` CLI. See [House Rules](https://rounds.henry.wang/house-rules).
- **Tickets:** the Linear or GitHub issue of a session, and the pull requests of a Claude session, on its row. See [Tickets](https://rounds.henry.wang/tickets).
- **Notifications (off by default):** sounds on your Mac, and Telegram or Bark when you are away. See [Notifications](https://rounds.henry.wang/notifications).
- **AI Quota:** how much each of your AI accounts has left and when it resets. It needs a magpie gateway and a read-only key. See [AI Quota](https://rounds.henry.wang/ai-quota).
- **Keep Awake:** keeps the Mac and its displays awake for a time, or while an app runs.
- **Dark Screens (off by default):** black screens for people near this Mac while you control it with Screen Sharing. It does not lock the Mac, unless a display cannot be made black.
- **Bouncer mode:** a plugin for Claude Code and Pi. You talk to one session, and it gives each ticket to a session of its own. In the Claude Code CLI and in Pi, it needs herdr. See [Bouncer mode](https://rounds.henry.wang/bouncer).
- **Keyboard first:** a global shortcut, ↑ ↓ and Return, and ⌘1 to ⌘5 for the tiles.

## Requirements

- macOS 27 or later, on a Mac with Apple silicon.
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

Then open Settings (right-click the pill) > Agents and click Install… in the Claude Code, Codex and pi rows. Each install shows what it writes before it writes. The Claude Code and Codex installs keep a backup of each file they change. An agent without its hooks or extension is off.

## Development

| Task | Command |
|---|---|
| Run the tests | `scripts/test.sh --no-parallel` |
| Check Swift module boundaries | `scripts/check-architecture.sh` |
| Build, sign and install the app | `scripts/bundle.sh --install` |
| Make the disk image | `scripts/dmg.sh` |
| Make a release | Push a tag `v<VERSION>`; see `website/docs/release.md` |
| Render the app icon | `swift scripts/make-icon.swift` |
| Take the pictures (demo data) | `scripts/bundle.sh`, then `scripts/screenshots.sh` |
| Run the docs site | `cd website && pnpm install && pnpm dev` |

See the [architecture map](docs/architecture.md) for module boundaries and state owners. The design is in [DESIGN.md](DESIGN.md), the terms in [GLOSSARY.md](GLOSSARY.md), and the behavior in [docs/spec.md](docs/spec.md).

## Privacy

Rounds has no account and no analytics. It reads local session files, the state that its hooks and pi extension write, and herdr's local socket. It checks for a new version of itself. Ticket lookups and Telegram or Bark alerts send no session data until you add an organization and allow each destination. Before that, Rounds only checks your `gh` sign-in, your Linear key and your Telegram or Bark values with their services, and Send Test sends a test message. House Rules, Orca and AI Quota use the network only after you turn them on or connect them. [How it works](https://rounds.henry.wang/how-it-works#privacy) lists what each part sends.

## License

[MIT](LICENSE) © 2026 Henry Wang. The Claude, Codex, pi, herdr and Orca icons belong to their owners. Rounds shows them only to name each agent.
