---
title: Bouncer Mode
description: "A plugin for Claude Code and Pi: you talk to one session, and it gives each ticket to a session of its own, in its own worktree."
---

In Bouncer mode you talk to one session, the Bouncer. It gives each ticket to a Bartender: a session of its own, in its own worktree. The Bartender reports to the Bouncer, and the Bouncer brings you the questions and the results. The [Glossary](/glossary#bouncer-mode-roles) has the roles.

The plugin is a separate install. Rounds works without it, and it works without Rounds.

## Install

In Claude Code, run these two commands:

```text
/plugin marketplace add HenryQW/rounds
/plugin install bouncer@rounds
```

Then open a new session yourself in the main checkout of your repository, and run `/bouncer:bouncer`.

## Where it runs

| Where | A Bartender is | It needs |
| --- | --- | --- |
| Claude desktop app, Code tab | A linked Code session | Nothing more |
| Claude Code CLI | An interactive Claude Code session in a Herdr pane | [Herdr](https://herdr.dev), and the plugin installed at the user scope |
| Pi | A Pi session in a Herdr pane | Herdr, and the package from a checkout: `pi install <checkout>/plugins/bouncer`. Start it with `/skill:bouncer`. |

Each Bartender is a full session, so it uses the limits of the plan or account that it runs on.

## In Rounds

Rounds shows a Bartender of the Claude desktop app as a subagent under its Bouncer. A Bartender in the CLI or in Pi shows as a herdr agent, not under its Bouncer.

The options, the limits and the files of the plugin are in its [README](https://github.com/HenryQW/rounds/blob/main/plugins/bouncer/README.md).
