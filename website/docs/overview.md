---
title: Why Rounds
description: "Why Rounds exists: you run many AI coding agents at the same time, and an agent that waits for you does nothing. Also what the name means."
---

You run many AI coding agents at the same time: Claude Code in one window, Codex in another, pi on models from many vendors in a terminal or in herdr, and Orca bots. The agents work in parallel. Your attention does not. An agent that waits for your answer does nothing until you see it, and a finished result is of no use until you read it.

By [Amdahl's law](https://en.wikipedia.org/wiki/Amdahl%27s_law) (Gene Amdahl, 1967), the part of a job that cannot run in parallel limits the total speed-up. With many agents, that part is you. More agents cannot finish work faster than you can answer them, so your attention is the scarcest resource. Rounds helps you spend each glance where your judgment changes the result.

To find what needs you, you look through each window in turn. That costs focus, and an agent that waits for an hour while you look at the wrong window costs that hour.

Rounds puts every session in one list and gives you one number: what needs you now. A small pill at the screen edge shows that number. While the pill is clear or blue, stay on your work. When it turns orange, red or green, something needs you, and one click shows what.

## What Rounds does not do

Rounds reads the state of your sessions, and it does not change a session. A double-click on a row, or Return, opens the session in its own app: Claude, Codex, the pi terminal, the herdr pane or Orca.

Some parts do more than read. Each is off until you start it or turn it on:

- [House Rules](/house-rules) approves and merges pull requests on GitHub, and can send a notice or a review to an Orca bot.
- [Keep Awake](/how-it-works#keep-the-mac-awake) stops the sleep of the Mac, and can make small mouse moves.
- [Dark Screens](/how-it-works#keep-the-screens-dark) makes the screens of the Mac black when you connect with Screen Sharing or choose Darken Screens. They stay black until you light them up.

The [Bouncer plugin](/bouncer) is a separate install. It runs in Claude Code or Pi, not in Rounds.

## The name

Rounds is a round of drinks: one for each session. The four filter tiles have bar names: Last Call, On Tap, Served and Aged. When nothing needs you, Rounds asks: "Another round?"

## Open source

Rounds is free and open source under the [MIT license](https://github.com/HenryQW/rounds/blob/main/LICENSE). The source code is on [GitHub](https://github.com/HenryQW/rounds). The Claude, Codex, pi, herdr and Orca icons belong to their owners. Rounds shows them only to name each agent.

## Next

- [How it works](/how-it-works): from the state of each agent to the number on the pill.
- [Glossary](/glossary): the words that Rounds uses.
- [Install](/install) Rounds and set up the hooks.
- [Keys](/keys): the keyboard shortcuts of the session window.
