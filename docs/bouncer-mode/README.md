# Bouncer mode

Bouncer mode runs as the `bouncer` Claude Code plugin ([`plugins/bouncer`](../../plugins/bouncer/README.md)) in Claude desktop and in the Claude Code CLI. Claude desktop stores sessions and task state. Rounds reads the session titles and parent links to group each Bartender under its Bouncer. See [specification section 2.1](../spec.md#21-desktop-session-files-read-only). In the CLI, the plugin keeps each Bartender as a record in its data folder and as an interactive Claude Code session in a Herdr pane ([Claude Code CLI](../../plugins/bouncer/README.md#claude-code-cli)).

Pi is the third runtime of the same plugin since 2026-12-09 ([Pi](../../plugins/bouncer/README.md#pi), [decision log](decisions.md)). The earlier Pi Bouncer experiment, which was dropped on 2026-12-07, had its own scripts and a timer; its design, [the Pi Bouncer claim loop](pi-loop.md), and its [test report](pi-loop-test.md) stay for reference only.

The [archive](archive/README.md) holds the Rounds-hosted design. The [decision log](decisions.md) records the owner’s decisions.

| File | What it held |
|---|---|
| [overview.md](archive/overview.md) | Scope, components and build order |
| [CONTEXT.md](archive/CONTEXT.md) | Terms for roles, storage and execution |
| [bouncer-mockups.html](archive/bouncer-mockups.html) | Window and pill layouts |
| [Decision records](archive/README.md#decision-records) | Repository visibility and action approval |
| [Slice index](archive/slices/README.md) | Four implementation briefs and a walkthrough |
| [Research and reviews](archive/README.md#research-and-reviews) | The earlier plan, design reviews and test findings |
