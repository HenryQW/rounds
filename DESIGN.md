---
version: alpha
name: Rounds
description: "A native macOS utility in Linear's restraint: system materials and controls, hairlines over fills, colour only where it carries a state, and one brand colour, Rounds blue (#0A6BDB). Orange means a session needs the user, blue means it runs. A drinking pun on the name lives in the tile names and the Another round? banner, never in states or actions."

colors:
  rounds-blue: "#0A6BDB"
  rounds-blue-hairline: "#0A6BDB at 45%"
  icon-top: "#2A86F0"
  icon-bottom: "#0A5CC4"
  attention: "systemOrange"
  attention-ink: "#2B1A00"
  running: "systemBlue"
  waits: "systemYellow"
  waits-ink: "#000000"
  ready: "systemGreen"
  failed: "systemRed"
  failed-ink: "#330505"
  muted: "systemGray"
  quiet: "secondaryLabelColor, darker (lighter in dark) to 4.5:1"
  selection: "controlAccentColor"
  hover: "primary at 8%"
  tile-fill: "primary at 3%"
  tile-selected: "controlBackgroundColor"
  tile-selected-hairline: "primary at 30%"
  hairline: "separatorColor"
  author-link-light: "#1D4ED8"
  author-link-dark: "#8FB3FF"

typography:
  row-title: { font: SF Pro, style: body, weight: medium }
  row-subtitle: { font: SF Pro, style: caption, color: secondary }
  row-time: { font: SF Mono, style: caption2, color: secondary }
  section-label: { font: SF Pro, style: caption, weight: semibold, tracking: "+0.4pt", color: secondary }
  tile-count: { font: SF Pro, size: 15pt, weight: semibold, tracking: "-0.2pt", digits: monospaced }
  tile-total: { font: SF Pro, size: 11pt, weight: medium, color: secondary }
  tile-name: { font: SF Pro, style: caption, color: secondary }
  pill-count: { font: SF Pro, size: 14pt, weight: semibold, tracking: "-0.2pt", digits: monospaced }
  page-title: { font: SF Pro, size: 20pt, weight: semibold, tracking: "-0.4pt" }
  page-summary: { font: SF Pro, style: callout, color: secondary }
  keycap: { font: SF Pro, size: 11pt }

rounded:
  xs: 4pt
  sm: 6pt
  md: 8pt
  pill: 12pt
  capsule: full

spacing:
  xxs: 4pt
  xs: 8pt
  sm: 12pt
  md: 16pt
  lg: 24pt
  edge-bars: 16pt
  edge-rows: 40pt
  edge-titles: 82pt

components:
  pill-idle: { size: 28x100pt, shape: "square on the screen side, 12pt round inside", fill: clear glass, hairline: "primary at 25%, 1pt" }
  pill-running: { fill: "{colors.rounds-blue}", hairline: "black at 30%, 0.5pt", content: "the working rows' tumbler in white (11x14pt, 1.5pt outline) over the running count; it fills and empties, and two white fizz bubbles rise behind it" }
  pill-awake: { mark: "cup.and.saucer.fill, 9pt medium, 6pt from the bottom, in the ink of the tab (primary on windowBackgroundColor, opaque, when there is no count)", content: "the time left under it (42m, 2h), 9pt medium, only for a timed session", motion: "none of its own; in the middle of the visible pill while it peeks" }
  pill-dark: { mark: "eye.slash.fill, 9pt medium, 6pt from the top, in the ink of the tab (as pill-awake when there is no count)", motion: "none of its own; in the middle of the visible pill while it peeks" }
  pill-ready: { fill: "{colors.ready}", ink: "#062910", content: "a still wine glass over the Your Turn count", motion: "none" }
  pill-attention: { fill: "{colors.attention}", ink: "{colors.attention-ink}", content: "a cocktail shaker over the count", motion: "peek 12pt, ring and the shaker shakes every 2s" }
  pill-failed: { fill: "{colors.failed}", ink: "{colors.failed-ink}", content: "a broken glass over the count", motion: "peek 12pt, red ring; the glass is whole, shakes and breaks every 2s" }
  tile: { height: 44pt, rounded: "{rounded.md}", fill: "{colors.tile-fill}", hairline: "{colors.hairline} 0.5pt", content: "state-coloured symbol, count, tile name" }
  tile-selected: { fill: "{colors.tile-selected}", hairline: "{colors.tile-selected-hairline}", clear-mark: "secondary xmark.circle.fill in the upper trailing corner. Click anywhere on the tile to clear the status filter." }
  agent-toggle: { height: 28pt, rounded: "{rounded.capsule}", hairline: "{colors.hairline} 0.5pt", content: "agent icon 20pt and count" }
  another-round-banner: { place: "the empty Last Call list (ContentUnavailableView)", icon: "🍹 at 40pt", title: "Another round? in {colors.rounds-blue}", buttons: "one per agent that is on: 20pt agent icon and name, 32pt high, {rounded.md}, {colors.rounds-blue-hairline}, grey hover fill" }
  row: { insets: "8pt by 4pt", rounded: "{rounded.sm}", content: "status dot, agent icon 18pt, title and subtitle, a glass (12 by 14pt) that fills when working, time, and under it the ticket mark and the PR mark" }
  hover-card: { width: 280pt, rounded: "{rounded.md}", fill: windowBackgroundColor, hairline: "{colors.hairline} 0.5pt", content: "up to 3 items: identifier and service, title (2 lines), state, person and update time; grey hover fill per item" }
  row-hover: { fill: "{colors.hover}" }
  row-selected: { fill: "{colors.selection}", text: white }
  settings-integration-row: { logo-tile: "28pt, logo 18pt, corner 7pt, {colors.hairline} 0.5pt, no fill or shadow", content: "two lines 2pt apart: the name, one callout line in secondary, or a wrapping orange explanation when action is needed", end: "right-aligned, centred: a status menu (7pt state dot and borderless menu), a native button, a repair or update button with a secondary removal menu, or the dot and word only", width: "full, no label column (Agents and Tickets pages)" }
  keycap: { padding: "6 by 2pt", min-width: 20pt, rounded: "{rounded.xs}", hairline: "{colors.hairline} 0.5pt" }
  settings-sidebar: { width: 230pt, rows: "seven, one for each subject, with no section titles; the pages of a row are tabs in the toolbar" }
---

## Overview

Rounds is a background utility, so its design gets out of the way. It uses native SwiftUI and AppKit parts with default styling first: the glass toolbar, the search field, the sidebar, grouped forms and system colours, which follow the light and dark appearance. On top of that it takes Linear's restraint: hairlines in place of grey fills, one place for colour, tight tracking on numbers and titles, and a 4 pt spacing scale.

## Colors

Colour is information. Orange means a session needs the user, blue means it runs, green means a result is ready (the pill turns green, still, while only unseen results wait: Ready, Finished, Stopped), red means a failure, yellow means a wait that the user cannot end: a pull request waits (for CI, a reviewer or GitHub), or an AI account is empty until its reset. Grey means nothing to do. A session has no yellow, because it does not have that state. The accent blue is never a state: it is the selection, the focus or a switch that is on. The blue of a running session is a separate colour, and only a session has it. A bar is green only when its length is an amount that is left. Each other bar is grey, or purple for merged pull requests. The Served tile is the one exception: its symbol is green, for drinks served. The PR mark takes GitHub's colours on its symbol only: green open, purple merged, grey closed (not red, which means a failure). The ticket mark is grey: its shape gives the ticket's state (a circle, a half-filled circle, a check, a cross), as orange and blue already mean session states. Hover is a grey fill and selection is the system accent, and the two never look alike.

## Typography

System fonts only (SF Pro, SF Mono). Counts and titles take a small negative tracking; section labels take +0.4 pt, as taxonomy rather than titles. Times, PR numbers and ticket identifiers are monospaced, so columns do not jump. The rows of My PRs and Activity use the same types: `row-title` on two lines at most, the state in words in callout, one `row-subtitle` line, `row-time`, and a `section-label` over each section. Their grey text is `quiet`, because the system secondary colour is only 3.9:1 on white. Tile names are drinking puns (Last Call, On Tap, Served, Aged); their plain names (Your Turn, Running, Quiet, Older) are in the hints and VoiceOver. Copy follows ASD-STE100 Simplified Technical English, with no em or en dashes.

## Layout

The session window has three left edges: 16 pt for the filter bar, the section icon, the chevron and the bottom bar; 40 pt for the section name and the row dot under it; 82 pt for the row title, where child rows start. Hover and selection fills start 8 pt from the window edge. My PRs and Activity have the same steps from the edge of a page: fills start at 32 pt, the chevron is at 48 pt, the section name and the row mark at 72 pt and the row title at 106 pt (48, 64 and 98 pt in a list narrower than 480 pt). Each page of the Rounds window has one layout (`PageLayout`, D87, D90). The title is at the top of the page content, 20 pt semibold, with one grey line under it; the toolbar has no title, only the state of Automation with its button at the leading edge, the tabs of the page in the middle, and the controls of the page at the other side. The page is at the left edge, its cards start 28 pt from it, and a card grows with the window to 960 pt. The content of a card starts 20 pt from its left edge, and each control at the right ends 20 pt from its right edge, in the middle of the name and its explanation. A check box is at the left of its name, and a switch is at the right edge. A row has 16 pt above and below it, and a row of a list 12 pt, because a list has many rows. Cards are 24 pt apart; a group with a header has 32 pt over the header and 12 pt under it; 24 pt are between the heading of the page and its first card. A help line is 8 pt under its field and the next field is 16 pt under the help line, so a help line is always nearer to its own field. Two steps of a rule are 24 pt apart. `PageLayoutTests` measures this on each page of the sidebar. AI Quota has a card for each service. A spinner of AI Quota is at the place of the control or the age that it stands for, so nothing moves. The mark of an account that is off has no fill and no border. A card is a table: a 28 pt state mark and 12 pt, 112 pt for the account, 96 pt for each limit, then the age and a 20 pt slot for the menu of the row. Its bars are green, because green means that there is quota, and the length says how much. Every other gap comes from 4, 8, 12, 16, 24 or 32 pt. Child disclosure targets are 24 by 24 pt without shifting their symbols or titles. Waiting and failed reasons can use two lines; at narrow widths, times and links move below the text. The footer has Settings; Quit is in the pill menu. Hover previews the drawer without focus; a click or shortcut activates it. The window fits its rows in one step, with no height animation; slides move only the origin.

### Tabs in the toolbar

The tabs are the tab control of the system (`NSSegmentedControl` with the role `tabs`), and the toolbar gives the Liquid Glass. We draw no glass. Each tab is as wide as its words. SwiftUI has the same control as `.pickerStyle(.tabs)`, but it makes all tabs as wide as the widest one, and then the buttons of AI Quota go to the overflow menu.

The tabs are in the middle of the window when there is room, else directly after the state of Automation. When the window gets narrower, things give way in this order: the search field becomes a button, the word "Automation" goes (the toolbar over the page has less than 720 pt), the tabs become a pop-up menu (less than 640 pt), and last the other items go to the overflow menu. The state word with Start… or Stop and the tabs or their menu always show. `PageTabsTests` measures the longest state beside the tabs of each page, so a longer name of a state or a tab fails the test before it takes the tabs away.

Known limit: with the sidebar closed and a window of about 660 to 780 pt, the tabs of My PRs and Activity are a menu while the search field is open again. macOS has no way to keep a toolbar search small in SwiftUI.

## Elevation

Flat. Depth comes from the system's glass toolbar and from hairlines (0.5 pt separator). No drop shadows and no gradients, except in the app icon.

## Motion

Only live work moves, and it moves like a round of drinks. A working row shows a small glass that fills to 80 %, stays full and empties to 10 %, 2.4 to 3.2 s a pour at 20 frames a second, each glass with its own speed and start. The running pill has the same tumbler, in white over the count, and it pours like the rows while fizz rises behind it. The attention pill shakes a cocktail shaker as it peeks 12 pt out every 2 s with an orange ring; the count stays still. While a failure waits the pill is red, and its glass shakes and breaks at each peek. A Failed row shows the broken glass, still. With Reduce Motion, the drawer and pill take their final frames immediately; the state symbols and counts stay visible and still.

## Do and Don't

- **Do** use a native control before a custom one.
- **Do** show a state with colour on a small mark or a short label, not a filled card.
- **Do** give each name in a field of names a visible cross (`xmark`, secondary colour) that removes it with one click.
- **Do** keep puns to the tile names, the banner and the motion.
- **Do** put views of the same data (charts, breakdowns by project or agent) behind a segmented control, one view at a time: the page stays short, so the user scrolls less.
- **Don't** add a second brand colour, a gradient or a shadow.
- **Don't** let hover and selection look alike.
- **Don't** put a pun on a state or an action: status words must read at a glance.
- **Don't** let a nice-to-have fact pull the eye from a core one: core facts (the state, what the agent asks or said, why) get the type and the space; nice-to-have facts (times, counts) are one grey caption line or stay out.

## Differences from Linear

Linear's marketing system is dark only, with one lavender accent. Rounds follows the system appearance and keeps several state colours, because in Rounds colour is information. It takes from Linear the restraint, the hairlines, the tracking and the spacing scale.
