# Bouncer mode

Bouncer mode runs as the `bouncer` Claude Code plugin ([`plugins/bouncer`](../../plugins/bouncer/README.md)) in Claude desktop. Claude desktop stores sessions and task state. Rounds reads the session titles and parent links to group each Bartender under its Bouncer. See [specification section 2.1](../spec.md#21-desktop-session-files-read-only).

An experimental Pi Bouncer runs beside it in a Herdr pane and claims GitHub issues. See [the Pi Bouncer claim loop](pi-loop.md). The [test report](pi-loop-test.md) gives the results of its first live test.

The [archive](archive/README.md) holds the Rounds-hosted design. The [decision log](decisions.md) records the owner’s decisions.

| File | What it held |
|---|---|
| [overview.md](archive/overview.md) | Scope, components and build order |
| [CONTEXT.md](archive/CONTEXT.md) | Terms for roles, storage and execution |
| [bouncer-mockups.html](archive/bouncer-mockups.html) | Window and pill layouts |
| [Decision records](archive/README.md#decision-records) | Repository visibility and action approval |
| [Slice index](archive/slices/README.md) | Four implementation briefs and a walkthrough |
| [Research and reviews](archive/README.md#research-and-reviews) | The earlier plan, design reviews and test findings |
