# Design language

How Automation should feel, and the ideas behind each screen. Specific rules (sizes, controls, colours, labels) are in `docs/requirements.md` with their IDs. When a new screen or control is not covered there, decide it from this file.

## Character

A quiet switch. One line at the foot of the session window of Rounds says if Automation is started and what the last pass did; the toolbar of the Rounds window has the same state on every page, and the page Automation says when the next pass runs. It asks before it starts, because a pass approves and merges real pull requests. After that it speaks with an alert only when a command fails. The Rounds window holds every list and every settings page behind one sidebar, as Mail or Reminders do, and what a service needs is on the page of that service. My PRs and Activity are one list view with one look (D77): small section labels that fold, and airy rows with a state mark, a title, the state in words, one grey line and a time. Colour is only where it names who acts. The two pages differ only where their questions differ: My PRs has sections by who acts, and Activity by urgency and then by day.

## Principles

1. **Native first.** System controls, fonts, colours and materials with their default look. Custom drawing only where the data needs it, and then with system colours, fonts and hit areas, so it reads as part of the system.
2. **Minimal.** Every element earns its place. Hierarchy comes from layout and grouping, not from decoration: no custom backgrounds, borders, gradients or shadows for emphasis. A crowded toolbar is a signal to remove or demote actions.
3. **Not flashy.** Normal is quiet: no colour and no motion. Motion explains a change and never decorates. Reduce Motion turns it off.
4. **Colour is information.** The Rounds roles (D15), never mixed:
   - State, on a small mark or a short label only: orange needs the user, blue runs, green is ready or done, red is a failure, yellow waits (for CI, a reviewer or GitHub), grey has nothing to do. Merged is GitHub purple.
   - One state has one colour, one symbol and the same words on My PRs and on Activity, dry runs included (D77). A state that holds now has a filled mark on the two pages, and a draft, a grey reason ("No checks") and what is over have a plain one.
   - Colour may sit on state marks, the words of a state and the reason chips of the session window, never on surfaces (rows, headers, sidebar) or for decoration. Each colour must name a role; when it tells the user nothing, it stays grey. Grey is quiet: no fill.
   - Small coloured text uses the role colour made darker in the light appearance, so it stays readable; marks use the plain system colour.
   - Interaction: the system accent marks the selection; hover is a grey fill (primary at 8 %). The two never look alike.
   - Actions (menu items, buttons) have no colour.
   - Identity (D60): a base branch and its label in Settings show one of the Finder tag colours (red, orange, yellow, green, blue, purple, grey), from the name, so one name has one colour at each launch. The colour identifies the branch or label. It appears on the branch name or the tag dot. The tokens of the field Base branches have the system colour.
   Colour is never the only cue; a shape or text goes with it.

   A sign has one meaning on each page of Rounds (D85):

   | Sign | Colour | Meaning |
   |---|---|---|
   | `exclamationmark.triangle.fill` | red | Something failed: a command, a read, a save or a value that is not valid |
   | `exclamationmark.circle.fill` | orange | The user must act, and nothing failed |
   | `info.circle` | grey | Only information |
   | `person.fill.xmark` | orange | Not signed in |
   | `checkmark` | green | Done, or ready to merge |
   | `arrow.triangle.merge` | purple | Merged. As an icon with no colour, it names the action (Merge…, Merged, Auto Merge) |
   | `arrow.triangle.pull` | green | An open PR, as on GitHub |
   | `eye.slash` | green or none | Dark Screens |
   | `magnifyingglass` | grey | Not looked at: the search on GitHub leaves the PR out |
   | `hourglass` | yellow | Waits, and the user cannot end it |
   | `forward.fill` | grey | Skipped, no notice, no message, no sound |

   A line of text with one of the first three signs is `NoteLine` or `ErrorLine` in `RoundsUI`.
5. **Overview first, details on demand.** The main view gives the shape at a glance; a selection shows details; a double-click goes one level deeper.
6. **Stable.** The window never resizes itself, controls do not jump, numbers keep their column.
7. **Honest data.** Missing data says so and is never a zero. An estimate says "About". Old data says when it is from.
8. **Reachable without a mouse.** Every command has a menu item and, if frequent, a shortcut. Every hover or drag action also has a menu item or an accessibility action.

## Surfaces

- Liquid Glass is for what floats: toolbar items, sidebars, popovers, panels. System glass only, so Reduce Transparency and Increase Contrast work.
- Content is never glass: lists, tables, documents and charts sit on the window background.
- No glass on glass.
- Toolbar: items grouped by function and frequency; one primary action is prominent; secondary actions go in a "more" menu. Do not put a text button next to an icon button.
- Hierarchy by lift, not by shadow. A window has at most three levels: the window background, a lifted box, and a hover fill. A box that groups content is one small step of the primary colour (4 %) with a separator hairline (`lifted()`); a group of rows on a page has the same step with no hairline (`card()`); hover is the primary colour at 8 % (`hoverFill`). The system draws the shadows of what floats (popovers, menus, sheets); the app draws none.
- No pure black and no pure white surface. System backgrounds only: they carry the tint of the appearance.
- One spacing scale on a 4 pt base: 4, 8, 12, 16, 24 (`Space`), with 8 pt for most insets and gaps. The insets of a page and its cards are the exception (below). 32 is not a gap: it is the inset of a row from the edge of its fill, so its mark is at 40 pt. System default spacing inside controls.
- One radius scale for custom shapes: 4 for a chip, 6 for a row or a hover fill, 8 for a box, 12 for a card (`Radius`). No pill shapes, except the tag of a label (D60), which looks like a Finder tag; the tabs of a page are the tab control of the system in the toolbar (D90).
- A row of My PRs and of Activity is the same view: a state mark, up to two lines of title, the state in words, one grey line, and the time at the trailing edge. Chips are only in the session window, which is dense. The sizes are in LST-2.
- Pages are airy and aligned: 28 pt round the page, 24 pt between cards, 20 pt inside a card, 16 pt above and below each row (12 pt in a list), and 24 pt under the page heading. A header over a card has 32 pt over it and 12 pt under it. A help line is 8 pt under its field, and the next field is 16 pt under it. A state tile is 28 pt, and the text starts at 40 pt.
- These distances are in one place (`PageLayout` in `RoundsUI`), and a page has no distance of its own. `SettingsPageForm` gives them to a page of cards, and `PageTop` with `pageColumn()` to a list. `PageLayoutTests` draws each page of the sidebar and measures them (D87, D90).
- Air never hides a fact and never makes a page scroll that fits in the default window. When it does, take the air from between the cards first.
- An icon or a colour is on a line only when it says a state, a kind or an action, and a word is beside it. No boxes for decoration. Content comes first, and the toolbar and the sidebar stay quiet.
- A page starts at the left edge of its area, in each window size. Every page has the same width: its cards, or the rows of its list, grow with the window to 960 pt. The title of a page is at the top of its content (`PageHeading`), never in the toolbar. The tabs of a page are in the toolbar.
- A page that has a state now (Keep Awake, Dark Screens, Organizations) says it first: a 28 pt mark, the state in words, one grey line, and the control that changes it at the right (`CardHeading`). A function that is off has a grey symbol with no fill. A note, also the one under a card, is a grey info mark and a sentence, and the orange mark is for what needs the user (`NoteLine`).
- An explanation is 560 pt wide at most. The name of a row is at the left edge of the card content, and its control ends at the right edge, in each card. The control is in the middle of the name and its explanation. A check box is at the left of its name, because the name is a part of it, and a switch is at the right edge. There are two exceptions to the edges. In the steps of a rule the fields start in the column of the step. A row with a field that grows (the Linear rows of Tickets) has its name in a column of 240 pt (`labelColumn()`), so the fields start on one edge. A field for a number is 48 pt wide (`numberField()`).

## Rule steps

The Auto Review, Auto Merge and Workflow pages are each the rule itself: its settings, in steps (SET-14, D78; SET-15, D79; SET-10, D80). The Notifications page of Rounds uses the same steps for its rule: When, At once, Away. "When" is the word for what starts a rule. A step that checks a PR is "Only if". The steps are the one place where colour fills a line. It fills a tile here and on the mark of a state that holds now in My PRs and Activity. The background stays that of a settings row.

- One colour has one meaning. Blue is a start, indigo is a check, green is done, purple is merged. The outcomes are yellow (waits), grey (not looked at, skipped, no notice), orange (needs the user) and red (failed). Indigo exists only in the steps. Yellow means "waits" in the steps, in My PRs and in Activity (D77). A step has one tile for all that waits, so "no checks", a draft and another base are yellow there, and in the steps of Auto Review also "CI failing". The two pages show these in their own colour (LST-4).
- A tile is a white SF Symbol on the colour of its meaning (`RuleTile`). The glyph on yellow is black. A tile whose white glyph would have too little contrast is a darker step of the system colour. A name or a value goes with each tile, so colour is never the only cue.
- A line goes down from each tile to the next one, in the colour of the next step (`RuleArrow`). The outcomes of a step are beside it, under its settings, with one side arrow for each line of them. A rule that does not run has dashed grey lines, and grey symbols with no tile and no border. The arrows do not move.
- Three columns: the step, the name of the setting, and the field with its explanation under it. A switch is beside its name, not at the right edge, so all controls start on one line. These pages do not use the 240 pt label column. In a narrow window the names go above the fields.
- A list of short names is a token field with the system tokens, also on a page with no steps (Team keys on Tickets), where the label stays in the 240 pt column. When each name has a value of its own (the label of a base branch), the values are under the field, one line for each name. When each name has a target and more controls (the owners of Workflow), each name has its own line, with an arrow from the step in the colour of its state: green goes, yellow waits, red failed, dashed is off. The line of the step goes to the last name that is on in the colour of the step (yellow while that name waits), and then grey.
- A dot before a name is the colour of its event (Workflow) or of its session state (Notifications). The name is always there.
- A condition that has no setting is a row of its step with plain text in place of a control, so the page hides nothing of the rule. A long list of patterns is a count and Edit…, which opens the list in a sheet.
- Each name in a token field has a cross (`xmark`, secondary colour) in the empty end of its token, always in view, so the token is not wider for it. Its click area is larger than the symbol. Lines of tokens are 6 pt apart, as the tokens side by side, and the field has the same space over its first line and under its last one. A disabled field has none.
- VoiceOver reads the rows in order. Each control says its name with the name of its line, and each outcome says all its reasons.

## Type, symbols and numbers

- System text styles only, in three weights: regular, medium and semibold. No tracking: the system font tracks each text style itself. The negative tracking of the root `DESIGN.md` is for its counts and titles with a fixed size, and a Automation page has none of those. The one exception is a section label, which is taxonomy and not a title: caption, semibold, tracked 0.4 (`sectionLabel()`).
- Two levels of text to read: primary (titles, values) and secondary (subtitles, explanations, metadata, counts). Tertiary is only for placeholders and disabled text. No custom grey, with one exception: the secondary text of My PRs and Activity is the secondary colour made darker (`Color.quiet`; lighter in the dark appearance), so it reads at 4.5:1.
- Monospaced only for code, identifiers and numbers. Numbers that change use monospaced digits.
- SF Symbols for system concepts. A custom symbol only when the domain needs it, drawn to match SF Symbols.
- The app icon is layered and checked in the default, dark, clear and tinted appearances.

## Mac citizen

- Auto Merge uses a native button beside the plain staging status. A paused reason in My PRs and Activity is grey, because no person or check acts next.
- Menus: the standard App, File, Edit, View, Window and Help menus that apply. Settings is in the App menu with ⌘,. For workspace apps, route both to the sidebar Settings page after History or the bottom-left gear. Menu items enable and disable with the selection.
- Standard shortcuts work (⌘N, ⌘O, ⌘F, ⌘C, ⌘V, ⌘Z) where they apply. Undo and redo work where the user edits.
- Text uses system text components, so selection, Services and the context menu work.
- Windows resize smoothly; the layout adapts.
- Accessibility: VoiceOver names for every control; full keyboard use; usable with Reduce Motion, Reduce Transparency and Increase Contrast; longer localized strings fit.

## Voice

- Simplified Technical English, with no em or en dashes.
- Labels and hints say the action and the result, and name the real target ("Delete 3 entries", not "Delete").
- Errors say what failed and what to do next.

## Changing this file

Change it only when the language changes: a new principle, a new colour role, a new interaction. A new size, control or label is a requirement line, not a line here.
