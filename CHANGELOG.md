# Changelog

The release notes of each version: the release page and Sparkle's update window show its section. Write one short
line for each change a user can see, in words a user knows, grouped under Breaking changes, Features and Fixes. Put
the commits of one feature on one line. Leave out commits that undo each other, fixes to work that was not released,
and changes only to code, tests, docs or the build.

## Unreleased

### Features

- The sidebar of the Rounds window has seven rows, one for each subject, and the pages of a subject are tabs.
- House Rules has the name Automation. Its state and its Start or Stop button are in the toolbar of the Rounds window, on every page.
- The Auto Review page shows its rule as five steps, from who to what happens then, and each step has its settings. You add a name when you type it in a field, and you remove it with the cross on it or with Delete.
- The Auto Merge page shows its rule in the same way, as four steps. When you remove a base branch, the page says that its label goes too, and it warns you when that branch comes back without its label.
- The Workflow page shows its rule in the same way, as two steps: which events give a notice, and which bot gets it. You change the bot and the events of an owner on its line.
- Team keys on the Tickets page are names in the same kind of field.
- The Notifications page is one rule in three steps: when, at once and away. Each session state shows one time, with its sound and its message.
- The AI Quota page has a card for each service, green bars, and an icon at each limit that is low, empty or not read.
- You can hide an account from the AI Quota page on this Mac, and show it again. magpie does not change.
- Keep Awake and Dark Screens say their state at the top of the page, with the button that changes it. Keep Awake also says which of your apps run.
- Each card on the Organizations page says which services its projects may send to.
- Refresh on the AI Quota page makes magpie ask the AI providers again, for all accounts, one service or one account, and says which ones have new values. It needs a second magpie key. Without it, the page still reads the last values of magpie, but Refresh is off.
- All pages have one layout: the same left edge, the same width of up to 960 points, the same gaps, and the controls on one edge. The title of My PRs, Activity and Merged is at the top of the page, as on the other pages.
- The History page shows its three numbers in one line with the period, the time of each state above the chart, and the state of each long wait with its colour.
- The bars of the Merged page are purple, the colour that means merged on the other pages.
- An icon or a colour means the same on each page. A failure is a red triangle, and what you must do is orange, also "gh not signed in" and "gh not found". A pull request that is ready to merge has a green check, because the merge sign means merged.
- The Notifications page shows At once and Away in green only when a sound can play or a message can go out, and says why not. That includes a service that no organization allows, and organization rules that another Rounds holds or that cannot be read.
- On Auto Review and Auto Merge, the step that checks a pull request is "Only if", and the menus of a rule that is off are paler.

### Fixes

- Auto Review and Auto Merge work again with many open pull requests. Each pass stopped with "Resource limits for this query exceeded". Your list of open pull requests also has no limit of 100 now.
- A long account name on the AI Quota page stays on one line and does not touch the first value.
- A negative balance on the AI Quota page has its minus first: -$2.76, or ≈-$2.76 for an estimate.
- A reset on the AI Quota page that is not today shows its day: "resets Sat 7:00 PM". A long heading or reset does not touch the next column.
- The spinner and the account name in the toolbar of My PRs and Merged have space at the edge.
- A Git worktree of a project in Keep local now stays local, also when the folder of the worktree is in an organization. A worktree of a submodule now always stays local, because Rounds cannot check its main folder. So does a worktree of a bare repository or of a repository with a separate Git folder, unless that Git folder is named `.git`.
- On the Organizations page, the card of an organization with no project says that nothing leaves this Mac.

## 0.2.0

### Breaking changes

- Ticket and pull request states and Telegram or Bark alerts stop until you add an organization in Settings, on the Organizations page, put each project in it and allow each destination.
- The Quit button is gone from the session window. Right-click the pill to quit.
- A build from source without the release certificate can no longer read or save the Linear key or the Telegram and Bark values.

### Features

- House Rules (off by default): on a timer, it approves teammates' pull requests or asks an Orca bot to review them, and merges your own, by rules that you set. My PRs, Activity and Merged show what it did, and your pull requests that need you come into Last Call. If you used Auto Git, Rounds imports its rules one time.
- Orca (off by default): your chats with the bots, the Items that need you and the running workers, also from other Macs that you paired with Orca.
- AI Quota: how much each of your AI accounts has left and when it resets, from your magpie gateway.
- Bouncer mode: a plugin for the Claude desktop app, the Claude Code CLI and Pi. You talk to one session, and it gives each ticket to a session of its own.
- Keep Awake: keep the Mac and its displays awake for a time, or while an app runs.
- Dark Screens (off by default): black screens for people near this Mac while you control it with Screen Sharing. It does not lock the Mac, except when a display cannot be made black.
- Organizations: choose for each project which services can get its data.
- One Rounds window holds the settings, the history and the new pages.

### Fixes

- A Telegram or Bark alert no longer sends the first prompt of an unnamed pi session as its title.
- A failed save to Keychain is shown, and the values of a Telegram or Bark channel stay.
- A session that waits for you stays in Needs input while its other tools run.
- Pointing at the pill no longer takes the keyboard focus.
- Removing the hooks keeps the other hooks in the same group.
- A settings file that is a symbolic link stays a link when Rounds writes the hooks.
- The Codex hooks install finds a `[features]` header that has spaces or a comment.
- A session with a very long line in its transcript shows its last state again.
- A state change is no longer lost when Rounds trims its state file.
- Report a Bug no longer freezes when herdr does not answer.

## 0.1.5

### Features

- A history page in Settings that shows how long agents waited for you.
- A mark on sessions that a scheduled task started.
- A "Why This State" view on a row that shows why the row has its state. You can save a report when the state is wrong.
- The hover card lists every item, scrolls a long list, and shows each item's state symbol.
- A click on a mark with several items opens the hover card.
- Pi `acp_delegate` runs show as subagents.

### Fixes

- A herdr turn keeps its time after you open it.
- Hover hints show after 0.5 s.
- The hover card stays on the screen when its size is not ready.
- A Claude session that ended before Claude Code started no longer shows as unreadable.
- A herdr check stops waiting for an answer after 5 s.

## 0.1.4

### Features

- Push notifications to Telegram and Bark when you are away from your Mac.
- Sounds on your Mac when a session needs you, fails or is ready.
- A beta update channel, and automatic install of updates.
- Install with one command.

### Fixes

- A click on a herdr session opens the terminal tab that runs herdr, also after rootshell restarts.
- A session that only passes on a question from a side session no longer waits for you.
