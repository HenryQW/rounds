---
title: AI Quota
description: "How much each of your AI accounts has left and when it resets, read from your own magpie gateway."
---

AI Quota is a page of the Rounds window. It shows each of your AI accounts, how much of each limit is left, and when the limit resets. It needs magpie, a gateway that holds your AI accounts and that you run yourself. Without magpie, the page shows only Connect….

![The AI Quota page: a list of accounts, by service, with the percent left of each limit and the time of its reset](/screenshots/ai-quota-light.png)

## Connect it

1. Make the keys, as below. The refresh key is optional.
2. Right-click the pill, choose Settings…, and open AI Quota in the sidebar.
3. Click Connect…. Type the address of magpie and paste the keys.

Rounds tests each key before it saves it, and refuses a key in the wrong field. To change a key later, click Connection in the toolbar. An empty key field keeps the saved key. For another server, paste the keys of that server.

The address is a server and a port, for example `https://magpie.example`. An `http` address works only with `localhost` or an IP address of a private network or of Tailscale (100.64.0.0/10), not with a host name.

## Make the keys

The read-only key can only read. Make it on the computer that runs magpie:

```sh
magpie gateway-key add Rounds --read-only
```

Refresh needs a key with full access, which could also use AI models. Rounds never sends a request to a model. We recommend a small spending limit, for example $1. magpie does not require it, and it estimates the cost. A key with a limit sees the accounts only with quotas on.

In this order, the key has its limit before it gets full access:

```sh
magpie gateway-key add "Rounds Refresh" --read-only
magpie gateway-key list
magpie gateway-key limit <id> total --cost 1
magpie gateway-key quotas <id> on
magpie gateway-key access <id> full
```

`add` prints each key one time. For `<id>`, use the ID that `list` shows for Rounds Refresh.

## What it shows

- The accounts by service: Claude, Codex, Copilot and Grok first, then each other service. The limits and their names come from magpie.
- A limit that magpie did not read since its reset has no value.
- An account with less than 20% left of a limit that stops it is low.
- If magpie does not answer or refuses the key, the page says so and keeps the last values.

Rounds reads the page when you open it, then each minute while it shows. It asks magpie for its last reading, so a read by Rounds makes no request to an AI provider.

## Refresh

Refresh makes magpie ask the AI providers again. It starts only when you start it:

- All accounts: the Refresh button in the toolbar, or ⌘R.
- One service: the button at the end of its heading.
- One account: Refresh Account in its "…" menu. With ⌥⌘R, you refresh the selected account or service.

It can take a minute, and the old values stay until then. One refresh works at a time. The line under the title then says when the values were updated, and which accounts were not updated or not asked. Move the pointer to the line to see all names. magpie does not ask again when it just read an account, and the line says so.

If the refresh key cannot see an account, Rounds uses the read-only key for it. magpie then reads each value that it finds old, also of other accounts. That is one minute for an account in use, and longer for an idle one.

If magpie cannot tell an account from the others of its service, you can only refresh the service.

## Hide an account

1. Move the pointer to the account and click "…", or right-click the account.
2. Choose Hide Account. You can also select the account and press ⌘⌫.

This changes only the page on this Mac. magpie still uses the account. The heading of each service says how many of its accounts are hidden. To get an account back, click Show Hidden at the top of the page (it has the number of hidden accounts), then Unhide in its row.

If magpie gives an account no fixed ID, for example an account of a remote magpie, you cannot hide it.

## Privacy

Rounds sends the keys to the address that you typed, and no session data. When you refresh one account, the request to your magpie also has the user of that account, which can be an email address. The keys stay in your Keychain. Rounds uses the refresh key only when you refresh, and one time to test it. The values stay in memory only. For a hidden account, Rounds keeps only a hash on this Mac, with no name or email.
