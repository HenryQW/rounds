# Changelog

The release notes of each version: the release page and Sparkle's update window show its section. Write one short
line for each change a user can see, in words a user knows, grouped under Breaking changes, Features and Fixes. Put
the commits of one feature on one line. Leave out commits that undo each other, fixes to work that was not released,
and changes only to code, tests, docs or the build.

## Unreleased

### Features

- House Rules is now a part of Rounds, and is off until you turn it on in Settings, on the Schedule page of the House Rules section. It approves teammates' pull requests and merges your own on a timer, with the `gh` CLI. Your pull requests that need you are rows of Last Call, the pill counts them, and the foot of the session window has Start, Stop and Dry Run. Its settings are pages of Rounds Settings, and it uses the Linear key and the `gh` sign-in of the Tickets page.
- House Rules can run a program of yours when it merges your pull request, when an open pull request of yours has a merge conflict or failing CI, or is blocked from Auto Merge, and when a merge fails, with the event as JSON. Set it in the `events` section of its rules, the Rounds setting `houseRules`. This version moves the House Rules record to schema version 5: an older Rounds then does not open the record and shows an error, and it deletes nothing.
- House Rules Auto Merge can need a label for one base branch only: set it in the Label column of Base branches in Settings, Auto Merge (`merge.branches` in the Rounds setting `houseRules`, one entry for each base branch with its optional label). With `merge-now` for `staging`, a pull request into `staging` merges only with the label `merge-now`, and other base branches merge without it. A pull request that waits only for that label sends no `blocked` event. A label is in the entry of its branch, so a label for a branch that Auto Merge does not merge into cannot exist. Each branch and label in the table has a Finder tag colour, and a label shows as a tag.
- House Rules changes rules with `merge.bases` and `merge.require_label_by_base` to `merge.branches` when it reads them, and saves them one time. Rounds also makes each base branch rule as strict as its entries say: two entries for one base (also in another case, such as `Staging`) become one, and a label on any of them is required. A base with two different labels does not merge. A label of a base that is not a base branch goes. Each removal writes a warning to the system log, and a pass no longer fails on such a rule.
- House Rules can ask your bot for a review only when someone asks you for one on GitHub. Put the logins in the field On request, in Settings, on the Auto Review page. Activity shows the requests that wait for CI.
- Activity shows the last 7 days by day: first what failed, with Send Again for a review, then the reviews that wait for CI and what is new since you looked. Press Space on a pull request to see its history.
- In House Rules settings, the page Auto Review shows its rule as five steps, each with its settings, and the pages Auto Merge and Workflow start with a chart of what the rule does with your settings.
- House Rules keeps its rules in the Rounds settings, key `houseRules`. If you used Auto Git, Rounds imports `~/.config/auto-git/config.json` one time and then does not read it again, also after you delete the rules. To change the rules without Settings, use `defaults write com.henryqw.rounds houseRules`; Rounds reads them at each check, with no restart.
- The Bouncer plugin (0.14.0) runs Bouncer mode in the Claude Code CLI too: the same routing, questions, band and reports, with each Bartender as an interactive Claude Code session in a Herdr pane, in its own worktree. It needs Herdr. No Bartender runs as headless `claude -p`, which draws the plan limits faster. A new model or effort starts the Bartender's session again with its context, and a Bartender whose model has no auto mode in Claude Code (a Haiku model other than `claude-haiku-5-5`) asks in its pane before each action.
- Keep Awake: right-click the pill to keep the Mac and its displays awake until you stop it or for a time, or select apps in Settings, on the Keep Awake page, that keep it awake while they run. A cup on the pill shows it, with the time left. With the Accessibility permission, Rounds also makes a small mouse move every 1 to 5 minutes when there is no input.
- Dark Screens: keep the screens of this Mac black for people near it while you control it with Screen Sharing, and after you disconnect. Rounds does not lock the Mac for this, and the remote view and screenshots stay normal. If the Mac was locked when the other Mac connected, macOS locks it again at the disconnect. Turn it on in Settings, on the Dark Screens page, or right-click the pill. ⌃⌥⌘D lights the screens up again, but not while Screen Sharing is in front on this Mac. There is one exception for the lock: if a display cannot be made black, Rounds locks the Mac.
- With Orca on, Rounds also shows the chats and Items of the bots on each other Mac that you paired with Orca, with the name of that Mac. A Mac that is away changes nothing in the rows of this Mac, and the Agents page of Settings names it.
- AI Quota is a new page of the Rounds window: how much each of your AI accounts has left and when it resets, from your magpie gateway. Connect it with the address of magpie and a read-only key.

### Fixes

- A Telegram or Bark channel now says when Rounds could not save its values to Keychain.
- The Bouncer plugin (0.15.0): a Bartender that waits on its own background work ends its turn and wakes when the work ends, with no note to the Bouncer and no wait loop. If no report comes in 2 h (a restart killed the work), the Bouncer wakes and asks that Bartender. A report can have 480 characters, and a report with errors gets all of them in one correction. The new `brief_cmd` option adds the output of your own command to each Bartender brief.
- The Bouncer plugin (0.14.1) in the Claude Code CLI: after Herdr starts again, a Bartender no longer closes or renames another pane. A message that a Bartender cannot take, or Esc in its pane while a message waits, gives the Bouncer a `BLOCKED` note. A key, a token or custom headers no longer show in the arguments of `herdr`: set them in your shell profile. A model or effort change right after a message no longer drops that message. `bouncer-preflight` names a plugin install that is not at the user scope.
- The Bouncer plugin (0.14.2): a Bartender no longer asks you in its own pane. Each question comes to the Bouncer with its options and its default, and the Bouncer asks you. A Skill or Cleanup Bartender with no tracker status starts with no title error. In the Claude Code CLI, `bouncer-sessions send` works from any folder and takes the message as an argument.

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
