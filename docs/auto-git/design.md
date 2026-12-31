# Design language

How House Rules should feel, and the ideas behind each screen. Specific rules (sizes, controls, colours, labels) are in `docs/requirements.md` with their IDs. When a new screen or control is not covered there, decide it from this file.

## Character

A quiet switch. One line at the foot of the session window of Rounds says if House Rules is started and what the last pass did; the head of the sidebar of the Rounds window says the same, with when the next pass runs. It asks before it starts, because a pass approves and merges real pull requests. After that it speaks with an alert only when a command fails. The Rounds window holds every list and every settings page behind one sidebar, as Mail or Reminders do, and what a service needs is on the page of that service. My PRs and Activity are one list view with one look (D77): small section labels that fold, and airy rows with a state mark, a title, the state in words, one grey line and a time. Colour is only where it names who acts. The two pages differ only where their questions differ: My PRs has sections by who acts, and Activity by urgency and then by day.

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
5. **Overview first, details on demand.** The main view gives the shape at a glance; a selection shows details; a double-click goes one level deeper.
6. **Stable.** The window never resizes itself, controls do not jump, numbers keep their column.
7. **Honest data.** Missing data says so and is never a zero. An estimate says "About". Old data says when it is from.
8. **Reachable without a mouse.** Every command has a menu item and, if frequent, a shortcut. Every hover or drag action also has a menu item or an accessibility action.

## Surfaces

- Liquid Glass is for what floats: toolbar items, sidebars, popovers, panels. System glass only, so Reduce Transparency and Increase Contrast work.
- Content is never glass: lists, tables, documents and charts sit on the window background.
- No glass on glass.
- Toolbar: items grouped by function and frequency; one primary action is prominent; secondary actions go in a "more" menu. Do not put a text button next to an icon button.
- Hierarchy by lift, not by shadow. A window has at most three levels: the window background, a lifted box, and a hover fill. A box that groups content is one small step of the primary colour (4 %) with a separator hairline (`lifted()`); hover is the primary colour at 8 % (`hoverFill`). The system draws the shadows of what floats (popovers, menus, sheets); the app draws none.
- No pure black and no pure white surface. System backgrounds only: they carry the tint of the appearance.
- One spacing scale on a 4 pt base: 4, 8, 12, 16, 24 (`Space`), with 8 pt for most insets and gaps. 32 is not a gap: it is the inset of a row from the edge of its fill, so its mark is at 40 pt. System default spacing inside controls.
- One radius scale for custom shapes: 4 for a chip, 6 for a row or a hover fill, 8 for a box, 12 for a card (`Radius`). No pill shapes, except the tag of a label (D60), which looks like a Finder tag; a segmented control is the tab.
- A row of My PRs and of Activity is the same view: a state mark, up to two lines of title, the state in words, one grey line, and the time at the trailing edge. Chips are only in the session window, which is dense. The sizes are in LST-2.
- Density is compact and aligned. No boxes for decoration. Content comes first, and the toolbar and the sidebar stay quiet.

## Flow charts

The Workflow page starts with a chart of what it does (SET-13, D73). A chart and the steps of a rule (Rule steps, below) are the one place where colour fills a line. It fills a tile here and on the mark of a state that holds now in My PRs and Activity. Its background stays that of a settings row.

- One colour has one meaning. Blue is a start and the clock, indigo is a check, green is done, purple is merged. The outcomes of a check are yellow (waits), grey (skipped), orange (needs the user) and red (failed). Indigo exists only in a chart and in the steps of a rule. Yellow means "waits" in a chart, in My PRs and in Activity (D77). A chart and a step have one tile for all that waits, so "no checks", a draft and another base are yellow there, and in the steps of Auto Review also "CI failing". The two pages show these in their own colour (LST-4).
- A part is a white SF Symbol on a tile with the colour of its meaning. The glyph on yellow is black. A tile whose white glyph would have too little contrast is a darker step of the system colour. A name or a value goes with each tile, so colour is never the only cue.
- A line has the colour of the part that it goes to, and an arrowhead at its end. The arrows do not move.
- The checks are on one line, in their order. Under them are the outcome tiles, each with its reasons. An outcome comes again as a second tile where one tile would make lines cross.
- Dashed and grey is off: a check that the settings turn off, or a step that does not run. A start that is off has its own dashed line; the lines of the other starts stay blue. A rule that is off makes the whole chart dashed and shows no outcomes. The line of the clock says why, one time.
- The check tiles get a little smaller when there are many, so that each arrow keeps its head.
- When the checks do not fit across, the chart is one column, with the outcomes of each check under it.
- A click on a part opens a popover with one sentence, and Show Setting when the page has the setting. The setting that it shows has the focus ring of macOS, and no other mark. VoiceOver reads the parts in order, each check with its outcomes and their reasons.

## Rule steps

The Auto Review and Auto Merge pages have no chart: the rule is its settings, in steps (SET-14, D78; SET-15, D79). A step uses the tiles and the arrows of a chart (`FlowTile`, `FlowArrow`), with the same colours and names, so a tile means the same on each page.

- A line goes down from each tile to the next one, in the colour of the next step. The outcomes of a step are beside it, under its settings, with one side arrow for each line of them. Dashed and grey is a rule that does not run.
- Three columns: the step, the name of the setting, and the field with its explanation under it. A switch is beside its name, not at the right edge, so all controls start on one line. These pages do not use the 240 pt label column. In a narrow window the names go above the fields.
- A list of short names is a token field with the system tokens, also on a page with no steps (Team keys on Tickets), where the label stays in the 240 pt column. When each name has a value of its own (the label of a base branch), the values are under the field, one line for each name.
- A condition that has no setting is a row of its step with plain text in place of a control, so the page hides nothing of the rule. A long list of patterns is a count and Edit…, which opens the list in a sheet.
- Each name in a token field has a cross (`xmark`, secondary colour) in the empty end of its token, always in view, so the token is not wider for it. Its click area is larger than the symbol. A disabled field has none.

## Type, symbols and numbers

- System text styles only, in three weights: regular, medium and semibold. No tracking: the system font tracks each text style itself. The negative tracking of the root `DESIGN.md` is for its counts and titles with a fixed size, and a House Rules page has none of those. The one exception is a section label, which is taxonomy and not a title: caption, semibold, tracked 0.4 (`sectionLabel()`).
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
