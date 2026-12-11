---
title: Auto Git
description: "A part of Rounds that approves teammates' pull requests and merges your own on a timer. It is off until you turn it on."
---

Auto Git does the pull request chores that need no thought. On a timer, it approves teammates' pull requests that pass your rules, and it merges your own pull requests when they are ready. It also lists your open pull requests, with the one thing that each waits for.

Auto Git is off by default. While it is off, it runs nothing.

## Turn it on

1. Install the [GitHub CLI](https://cli.github.com) and sign in with `gh auth login`.
2. In Rounds Settings, on the Auto Git page, turn on Auto Git. The pages Auto Approve and Auto Merge come into Settings, and the session window gets an Auto Git row at its foot.
3. Set the rules on the Auto Approve and Auto Merge pages. Each function has its own switch.
4. Open the session window and click Dry Run in the Auto Git row. The Dry Run page shows what a pass would do, and writes nothing to GitHub.
5. Click Start in the same row. A pass runs at once, and then each time the interval ends (10 minutes at first).

Stop turns the timer off. To take Auto Git away, turn the setting off.

## What you see

- **Last Call:** your pull requests that need you (failing CI, conflicts, requested changes) are rows of Last Call, and the pill counts them. A click opens one on GitHub.
- **My PRs:** your open pull requests, in sections by what they wait for.
- **Dry Run:** one pass with no writes.
- **Activity:** each pass and each action, with its reason.
- **Merged:** your merges by week and by repository.

The settings are in `~/.config/auto-git/config.json`. Auto Git uses your `gh` login, and works on your pull requests and the repositories that you name in its settings. The organization rules of Rounds do not apply to it.
