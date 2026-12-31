---
title: House Rules
description: "A part of Rounds that approves teammates' pull requests, or asks a bot to review them, and merges your own on a timer. It is off until you turn it on."
---

House Rules does the pull request chores that need no thought. On a timer, it approves teammates' pull requests that pass your rules or asks a bot to review them, and it merges your own pull requests when they are ready. It also lists your open pull requests, with what each waits for.

House Rules is off by default. While it is off, it runs nothing. It works only while Rounds is open.

| Part | What it does |
| --- | --- |
| Auto Review | Approves teammates' pull requests, or asks one of your Orca bots to review them. |
| Auto Merge | Merges your own pull requests that are approved and green. |
| Workflow | Tells an Orca bot when House Rules merges a pull request of yours, when a merge fails, or when a pull request is blocked. |

## Turn it on

1. Install the [GitHub CLI](https://cli.github.com) and sign in with `gh auth login`.
2. Right-click the pill and choose Settings…. In the sidebar, the House Rules section has the Schedule page. Turn on House Rules there. The pages Auto Review, Auto Merge and Workflow come into the section, the section Pull requests comes into the sidebar, and the foot of the session window shows the state of House Rules: Stopped.
3. Set the two rules on the Auto Review and Auto Merge pages. Each rule has its own switch. Auto Review is on at first, but it does nothing until you add an author. Auto Merge is off at first. The pages Auto Review, Auto Merge and Workflow start with a chart of what the rule does with your settings.
4. Open the session window. In the House Rules line at its foot, open the More menu (the button with three dots) and click Dry Run. Activity opens, and its first section shows what a pass would do. A dry run writes nothing to GitHub.
5. Click Start… in the same line. House Rules says what the first pass does with your rules: the authors whose pull requests it approves, the base branches that it merges into, and the interval. Click Start. A pass runs at once, and then each time the interval ends (10 minutes at first). Dry Run First shows the same pass with no writes, and starts nothing.

Stop turns the timer off, and asks nothing. The state (Running or Stopped) with Start and Stop is also at the top of the sidebar of the Rounds window, on every page. To take House Rules away, turn the setting off.

![The Auto Review page: a chart from the pull requests that House Rules looks at, through each check, to the bot that reviews them](/screenshots/auto-review-light.png)

## What you see

- **Last Call:** your pull requests that need you (for example failing CI, conflicts, requested changes or open review threads) are rows of Last Call, and the pill counts them. A double-click, or Return, opens one on GitHub. A notice or a review that did not reach your bot shows there too.

<img src="/screenshots/last-call-light.png" width="420" alt="The session window on Last Call: sessions that need you, and pull requests with the reason that each one waits">

- **The Rounds window:** three pages in the section Pull requests, above the settings pages.
  - **My PRs:** your open pull requests, in sections by what they wait for. From a row you can rerun failed jobs, update the branch, merge or close. Merge… is your own decision: it does not look at the base branches and labels of Auto Merge.
  - **Activity:** the last 7 days. First comes what failed, then the reviews that wait for CI, what is new since you looked, and what each day did. Send Again gives a failed review 5 new tries. The line with the skipped pull requests opens to the reasons, and the line with the passes opens to each pass. Press Space on a pull request to see its history. A dry run, one pass with no writes, is the first section.
  - **Merged:** your merges by week and by repository.

![The Activity page: reviews that wait for CI, merged pull requests and a failed pass, by day](/screenshots/activity-light.png)

## Linear, GitHub and notices

House Rules uses the set-up that Rounds has for each service. While House Rules is on, the settings pages of Rounds have its rows:

- **Tickets, Linear:** a pull request row shows the Linear keys of its title, branch and body. With a connected Linear key, the keys open in the workspace of that key. Without a key, type the workspace in the group under the Linear row. Team keys limits the keys to your teams.
- **Tickets, GitHub:** the GitHub row shows the `gh` sign-in. A `gh` problem has the same words there and in House Rules: "gh not found" or "gh not signed in".
- **Notifications:** the group Pull requests has the switch Notify about changes.

House Rules uses your `gh` login, and works on your pull requests and the repositories that you name in its settings. The organization rules of Rounds do not apply to it.

## Where the rules are

Rounds keeps the rules in its own settings, key `houseRules` in the domain `com.henryqw.rounds`. The value has the same sections as the JSON file of Auto Git (`approve`, `merge` and `events`). If you used Auto Git, Rounds imports `~/.config/auto-git/config.json` one time, when its settings have no rules. After that, Rounds does not read the file again, and it does not delete it. The key `houseRulesImported` records the import, so if you delete `houseRules`, the rules are empty and the file is not imported again. A delete of the whole `com.henryqw.rounds` domain also deletes that key: then Rounds imports the file again. If the file is not valid, Settings shows `Cannot read <path>: <reason>` and Rounds imports nothing. A JSON `null` value also makes the file not valid, because a settings value cannot be empty.

You can change the rules without Settings. Read them into a JSON file, edit the file, then write it back. Rounds reads the rules at each check, so a change applies with no restart:

```sh
# Read the rules as JSON
defaults export com.henryqw.rounds - | plutil -extract houseRules json -o - -
# Write the rules from a JSON file (this replaces all the rules).
# If plutil cannot convert the file (bad syntax, a null value), it writes nothing.
rules=$(plutil -convert xml1 -o - rules.json) && defaults write com.henryqw.rounds houseRules "$rules"
```

Do not use `defaults import com.henryqw.rounds`: it replaces every Rounds setting, not only the rules. A change in Settings saves to the same key.

## A label for one base branch

To merge into one base branch only after a label is on the pull request, type the label in the Label column of the Base branches table, in the row of that branch, in the Auto Merge page of Settings. An empty field means no label. Settings writes the base branches to the `merge` section of the rules as `branches`, one entry for each branch in the order of the table, with `label` only when the branch has one:

```json
"merge": {
  "branches": [
    {"base": "dev"},
    {"base": "staging", "label": "merge-now"}
  ]
}
```

Each label is in the entry of its branch, so a label for a branch that Auto Merge does not merge into cannot exist. When you remove a branch from Base branches, its label goes too: if you add the branch again, it has no label. The note under Base branches names the bases that merge without you and the label that each other base needs. A pull request into `staging` waits with the reason "label merge-now missing for staging" until it has the label. A pull request into `dev` merges without it. With the Required label setting set too (the label of every pull request), a pull request into `staging` needs both labels.

Older versions kept the same rules as `bases` and `require_label_by_base`. Rounds changes rules in that form to `branches` when it reads them, and saves the result one time. When Rounds reads the rules, it also makes them as strict as they say, and saves the result one time. Base names compare trimmed and without case, so `staging` and `Staging` are one base, and their entries become one entry. If one of the entries has a label, the base needs that label. A base with two different labels does not merge. A label whose base is not a base branch goes, because Auto Merge does not merge into that base. An empty label means no label. Each removal writes a warning to the system log (subsystem `com.henryqw.rounds`, category `house-rules`). A pass does not fail because of these rules.

## Limit Auto Review to some repositories

On the Auto Review page, Repositories is a list of `owner/name`, or `owner/*` for each repository of the owner. Upper and lower case are the same. With an empty list, Auto Review looks at every repository. With entries, a pull request in another repository gets no approval and no review by a bot. Activity and Dry Run show it with the reason "Repository not in the list". The Owners list still applies: a pull request must pass both lists.

In the rules, the list is `repos` in the `approve` section:

```json
"approve": {
  "repos": ["acme/api", "acme-labs/*"]
}
```

## Let a bot review in place of the approval

On the Auto Review page, set When a PR passes the rules. With Approve It, House Rules approves the pull requests that pass your rules. With Ask a Bot to Review It, pick one of your Orca bots in the row Bot. House Rules then approves nothing: it asks the bot to review each of these pull requests, one time for each head commit and base branch. For the authors in the list Authors on request, it asks the bot only when someone asks you by name for a review on GitHub, one time for each request. An author in both lists counts in both ways.

- Until you pick a bot, House Rules approves nothing and asks nobody.
- The list Skip paths becomes Risk paths. A match does not stop the pull request. The bot gets the matching files as reasons, 20 at most.
- The other rules still apply: owners, repositories, drafts, CI, excluded base branches and skip keywords.
- House Rules never asks for your own pull requests.
- The bot reviews with your GitHub login. When it requests changes and the last line of its review is `<!-- previewer -->`, House Rules asks it again after a new commit. A change request without that last line is yours, and House Rules leaves the pull request to you.
- While Orca is not running, the reviews wait.
- You can set or change the bot during a pass. The approvals that are left in that pass do not go out, and the bot gets these pull requests in the next pass.

House Rules deletes sent notices after 90 days. So a pull request that stays open at one commit for longer can be asked one more time.

An older version of Rounds does not know the reviewer and approves the pull requests again. Turn Auto Review off before you go back to one.

## Tell an Orca bot

On the Workflow page, click Add Owner…, then pick an owner of repositories and one of your Orca bots. The bot gets a notice when House Rules merges a pull request of that owner or cannot merge it, and when your pull request has a merge conflict or failing CI. Each owner has a switch and Send Test. While Orca is not running, House Rules keeps the notices and sends them when Orca opens.

## Pause Staging

When `staging` is one of the base branches of Auto Merge, the Auto Merge page has Pause Staging. It stops only the merges into `staging`, until you click Resume Staging.

## Run a command after an event

House Rules can run a program of yours when it merges one of your pull requests (`merged`), when one of your open pull requests has a merge conflict or failing CI, or is blocked from Auto Merge (`blocked`), and when a merge fails (`merge_failed`). The reviewer of Auto Review gets its event (`review`) through the same command. Use it to send the event to a chat, a mail or an agent. For an Orca bot, use the Workflow page. For another program, Settings has no row: add a section `events` to the rules (see [Where the rules are](#where-the-rules-are)).

```json
"events": {
  "command": ["/usr/local/bin/notify-agent", "send", "--to", "{recipient}",
              "--subject", "{kind}: {repo}#{number}", "--body-file", "-"],
  "routes": [
    {"repo": "acme/widgets", "recipient": "widgets-team"}
  ]
}
```

- `command`: the program and its arguments. The first item is an absolute path. House Rules runs the program with no shell. In any argument, it replaces `{recipient}`, `{kind}`, `{repo}` and `{number}`.
- `routes`: the first route that matches the pull request gives the recipient. `repo` is `owner/name`, or `owner/*` for each repository of the owner. Add `"base": "<branch>"` to match only pull requests into that branch. A pull request with no matching route sends nothing. A `review` does not use the routes: it goes to the reviewer.

The program gets the event as JSON on stdin:

```json
{
  "schema_version": 1,
  "kind": "blocked",
  "recipient": "widgets-team",
  "repo": "acme/widgets",
  "number": 42,
  "title": "ABC-1234 Add the export button",
  "url": "https://github.com/acme/widgets/pull/42",
  "base": "dev",
  "head_branch": "abc-1234-export-button",
  "head_sha": "4b825dc642cb6eb9a060e54bf8d69288fbee4904",
  "merge_commit_sha": null,
  "merge_method": "squash",
  "author": "alice",
  "approvers": ["bob"],
  "reasons": ["CI failing"],
  "error": null,
  "ticket": "ABC-1234",
  "at": "2026-12-14T09:30:00Z"
}
```

For a `review`, `merge_method` is `null` and `reasons` has what Skip paths found.

House Rules sends one event for each change of state of a pull request. A pull request that stays blocked at the same commit for the same reasons sends nothing more, and CI that is still running sends nothing. A merge conflict or failing CI sends `blocked` for each of your open pull requests, also when Auto Merge is off or the pull request has no approval. The other reasons, for example unresolved review threads, send it only when Auto Merge is on and the pull request has the approval, a base of Auto Merge and the required label. A draft sends nothing. A pull request that waits only for the label of its base (`label` in `branches`) sends nothing, and that label is never one of the `reasons`. An event is sent when the program exits with status 0. Else House Rules tries it again after the next passes, 5 times at most. A program that runs longer than 30 seconds is stopped. Each try writes a line to `~/Library/Logs/auto-git.log`. A dry run sends nothing.
