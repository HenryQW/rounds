---
title: House Rules
description: "A part of Rounds that approves teammates' pull requests and merges your own on a timer. It is off until you turn it on."
---

House Rules does the pull request chores that need no thought. On a timer, it approves teammates' pull requests that pass your rules, and it merges your own pull requests when they are ready. It also lists your open pull requests, with the one thing that each waits for.

House Rules is off by default. While it is off, it runs nothing.

## Turn it on

1. Install the [GitHub CLI](https://cli.github.com) and sign in with `gh auth login`.
2. In Rounds Settings, the House Rules section has the Schedule page. Turn on House Rules there. The pages Auto Approve and Auto Merge come into the section, and the foot of the session window shows the state of House Rules: Stopped.
3. Set the two rules on the Auto Approve and Auto Merge pages. Each rule has its own switch.
4. Open the session window. In the House Rules line at its foot, open the More menu (the button with three dots) and click Dry Run. Activity opens, and its first section shows what a pass would do. A dry run writes nothing to GitHub.
5. Click Start… in the same line. House Rules says what the first pass does with your rules: the authors whose pull requests it approves, the base branches that it merges into, and the interval. Click Start. A pass runs at once, and then each time the interval ends (10 minutes at first). Dry Run First shows the same pass with no writes, and starts nothing.

Stop turns the timer off, and asks nothing. The state (Running or Stopped) with Start and Stop is also at the top of the Pull Requests window and on the Schedule page of Settings. To take House Rules away, turn the setting off.

## What you see

- **Last Call:** your pull requests that need you (failing CI, conflicts, requested changes) are rows of Last Call, and the pill counts them. A click opens one on GitHub.
- **The Pull Requests window:** three pages.
  - **My PRs:** your open pull requests, in sections by what they wait for.
  - **Activity:** each pass and each action, with its reason. A dry run, one pass with no writes, is its first section.
  - **Merged:** your merges by week and by repository.

## Linear, GitHub and notices

House Rules uses the set-up that Rounds has for each service. While House Rules is on, the pages of Rounds Settings have its rows:

- **Tickets, Linear:** a pull request row shows the Linear keys of its title, branch and body. With a connected Linear key, the keys open in the workspace of that key. Without a key, type the workspace in the group under the Linear row. Team keys limits the keys to your teams.
- **Tickets, GitHub:** the GitHub row shows the `gh` sign-in. A `gh` problem has the same words there and in House Rules: "gh not found" or "gh not signed in".
- **Notifications:** the group Pull requests has the switch Notify about changes.

The settings are in `~/.config/auto-git/config.json`. House Rules uses your `gh` login, and works on your pull requests and the repositories that you name in its settings. The organization rules of Rounds do not apply to it.
