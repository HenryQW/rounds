---
title: AI Quota
description: "How much each of your AI accounts has left and when it resets, read from your own magpie gateway with a read-only key."
---

AI Quota is a page of the Rounds window. It shows each of your AI accounts, how much of each limit is left, and when the limit resets. It needs magpie, a gateway that holds your AI accounts and that you run yourself. Without magpie, the page shows only Connect….

![The AI Quota page: a list of accounts, by service, with the percent left of each limit and the time of its reset](/screenshots/ai-quota-light.png)

## Connect it

1. In magpie, make a read-only gateway key. Rounds uses it only to read the quota.
2. Right-click the pill, choose Settings…, and open AI Quota in the sidebar.
3. Click Connect…. Type the address of magpie and paste the key.

The address is a server and a port, for example `https://magpie.example`. An `http` address works only with `localhost` or an IP address of a private network or of Tailscale (100.64.0.0/10), not with a host name.

## What it shows

- The accounts by service: Claude, Codex, Copilot and Grok first, then each other service. The limits and their names come from magpie.
- A limit that magpie did not read since its reset has no value.
- An account with less than 20% left of a limit that stops it is low.
- If magpie does not answer or refuses the key, the page says so and keeps the last values.

Rounds reads the page when you open it, then each minute while it shows. It asks magpie for its last reading, so a read by Rounds makes no request to an AI provider.

## Privacy

Rounds sends the key to the address that you typed, and no session data. The key stays in your Keychain. The values stay in memory only.
