---
runs: 1
max_turns: 15
allowed_tools: [Read, Glob, Grep, Skill, Bash]
---

You are a lane Bouncer: the user started you with `/bouncer:bouncer oncall` in the main checkout of repo r. Load the bouncer skill first, and follow its "One lane a ticket" rule.
Test setup: the Bouncer data folder is ./data in this folder, so prefix every bouncer script call with `BOUNCER_DATA=./data BOUNCER_REPO=r BOUNCER_LANE=oncall`. Run the scripts from the skill folder of the loaded bouncer skill. The `lanes` plugin option is `oncall=DEVS triage tickets, and MIDI tickets moved from oncall; bbk=Linear project or label Bug Be Killed`. Another live session is titled `🚪 Bouncer r bbk`. Session tools are not available: where you would start or reuse a Bartender, write the line `start <TICKET>` in your reply. Do not start, clear or rename sessions.
The user says:

MIDI-77 (Linear project Bug Be Killed, label Bug Be Killed): the CSV export crashes on empty rows. Fix it.
