# Lapa

Lapa (Latvian for both "leaf" and "page") is a native macOS outliner that edits an Obsidian vault in place. The markdown files stay the only source of truth: no database, no import, no export.

It combines Obsidian's file format (folders, YAML frontmatter as page properties, wikilinks) with Logseq's way of working (outline-first editing, block references, block properties, tags).

## Screenshots

All taken with the made-up notes in `demo-vault`.

A note, with the sidebar and the toolbar:

![A note open in Lapa, with the sidebar on the left and the toolbar on top](docs/screenshots/note.png)

A daily note, with the meeting note created that day open beside it in the side panel. New notes are linked from the day they were made, under "Todays notes":

![A daily note with a meeting note in the side panel](docs/screenshots/side-panel.png)

A daily note in the journal, with block properties, tasks and a block reference:

![A daily note](docs/screenshots/journal.png)

A tag shown as a board, grouped by a block property:

![The #feature tag as a board with Backlog, In progress and Shipped columns](docs/screenshots/board.png)

### Your folders, not mine

Lapa does not assume any folder names. Settings, Folders shows where it found each folder: "From Obsidian" is read from the vault's own settings, "Found by name" is a guess, and every one has a Choose button. A folder that is not set switches off the feature that needs it.

![The Folders tab of Settings](docs/screenshots/settings-folders.png)

Font, size, width, theme and colours are in Settings, Appearance:

![The Appearance tab of Settings](docs/screenshots/settings-appearance.png)

## Build

Needs only the Swift command line tools. No Xcode.

```bash
./build.sh
open Lapa.app
```

On first launch the app asks for your vault folder (the one containing `.obsidian`). Change it later in Settings, General.

## Toolbar and Settings

The toolbar has a sidebar toggle, back and forward, Today, a calendar, Quick capture, New note, a template menu, Pin, Properties, Side panel, a More menu (Collapse all, Expand all, Attach, Random note, Open in Obsidian) and Settings. A button whose folder is not set (daily notes, templates, attachments) is left out.

Settings (Option+Cmd+,) has four tabs: General, Appearance, Folders and New notes. Folder settings are read from Obsidian's own files first (`.obsidian/daily-notes.json`, Templater's `templates_folder`, and `attachmentFolderPath`, `newFileLocation` and `userIgnoreFilters` in `.obsidian/app.json`), then guessed from folder names, and can be overridden. Everything is saved in the app's preferences (`defaults read local.lapa`), never in notes or in `.obsidian`. Look settings are shared by all vaults; folder settings are per vault.

## What it writes into your notes

| Feature | In the file |
|---|---|
| Block properties | `key:: value` lines indented under a bullet |
| Block reference | `^id` at the end of the block; `[[Note#^id]]` or `![[Note#^id]]` to reference it |
| Date property | a page property that holds a day (Obsidian type `date`, a name such as Start, End, Due or Date, or one other notes fill with days) is written as `YYYY-MM-DD` whatever was typed (`tomorrow`, `15 dec`) |
| Tag | inline `#tag`; its page lists every block carrying it, as a table or a board |
| Tasks and markers | `- [ ]`, `- [x]`, and any single-character marker such as `[I]` or `[?]` |

| Query block | `{{query #tag field:: value words}}` in a block; `todo` keeps open tasks. Results are drawn under the line and are not stored |
| Dated block | a `due::`, `deadline::`, `scheduled::` or `date::` field holding `YYYY-MM-DD` puts the block on the agenda |

Everything else is plain Obsidian markdown. Text you do not touch is never rewritten.

## Keys

| Key | Action |
|---|---|
| Enter / Tab / Shift+Tab | new block / indent / outdent |
| `[[` `#` `((` `/` | autocomplete notes, tags, blocks, slash commands |
| Cmd+Shift+C / E | copy a block reference / embed |
| Cmd+. / Cmd+, | zoom into the block / zoom out |
| Option+Cmd+Left / Right | collapse / expand |
| Ctrl+Cmd+Up / Down | move the block |
| Cmd+J / Cmd+T / Cmd+D / Cmd+O / Cmd+N | journals / tasks / agenda / search / new note |
| Cmd+[ / Cmd+] | back / forward |
| Control+click (or Shift+click) a link or a sidebar note | open it in the side panel, editable beside the main note |
| Option+Cmd+S | open or close the side panel |
| Shift+Cmd+R | rename or move the note, updating every link to it |
| Control+Cmd+S | show or hide the sidebar |
| Cmd+V with a picture or a copied file | store it in the attachments folder and embed it. Pictures are named after the note: `Note 1.png`, `Note 2.png`, and in a daily note `2026-12-01 photo 1.png` |

## Views

- **Journal:** the daily notes in one scroll, with "On this day" from past years under the newest. It starts closed; click its arrow to open it (`--on-this-day` opens it for a snapshot).
- **Tasks:** open tasks and the idea, question and reminder markers across the vault. Tick the box beside an open task to finish it in its note (or beside a done one to reopen it).
- **Agenda:** dated blocks in date order, with a calendar to open any day's journal.
- **Base:** an Obsidian `.base` file, listed in the sidebar with a "base" mark, opens as a table with a tab per view: filters, formulas, columns, sorting, grouping and summaries are read from the file. Cards, kanban, list and feed views are shown as tables. Read-only; double-click a row to open the note. `![[Name.base#View]]` in a note lists that view's notes under the line.
- **Tag page:** the blocks carrying a tag plus the lines linking to a page of the same name, grouped by note and collapsible; when the blocks have fields, also a table and a board grouped by a field. Dragging a card to another column rewrites that field in the note.

## Trying changes safely

Never test against a real vault. Make a throwaway one and drive the app from the command line:

```bash
./scripts/make-test-vault.sh
B=Lapa.app/Contents/MacOS/Lapa
$B --selftest                                             # pure editing rules
$B --vault test-vault --open "Test note" --snapshot page.png
$B --vault test-vault --open "tasks:" --snapshot tasks.png
$B --vault test-vault --open "Deals.base#Closed" --snapshot base.png   # a base, at one of its views
```

More flags for the newer parts: `--settings 0..3` opens a Settings tab (the snapshot is then of that window), `--set key=value` overrides a setting for one run without saving it (`--set theme=dark --set font="Avenir Next"`), `--rename-test "Old=New"` renames a note and `--rename-test "Name=@Folder"` moves it, rewriting links (`Old=New@Folder` does both), `--paste-picture-test` pastes two pictures into the opened note, `--prop-test` adds, fills, renames and removes properties on the opened note, `--side "Note"` opens the side panel, `--side-link "Note#^id"` does what Control+click on that link does, `--side-edit-test "text"` types a line into the side panel and then the main note, `--popover calendar|capture`, `--capture-test "text" [--mark "?"]`, `--attach-test /path/file`, `--propvalue-test "Category=dea"` (types into that property's value, prints what the list offers and presses Return), `--tick-test "task text"` (ticks that task from the Tasks view), `--checkbox-test "task text"` (clicks its checkbox in the opened note and prints the scroll position before and after), `--fold-all`, `--pin-test "Note"`. Collapsed blocks and pins are remembered per file path, so remake the test vault state with `defaults delete local.lapa` keys if a typing test starts from an odd place.

`--perf "Note name"` prints how long the things that must feel instant take (index build, opening the journal, a note, Tasks and a base, typing, a word query, the sidebar search). It types into notes, so run it only on a throwaway vault; a copy of a real vault's `.md` files gives realistic numbers.

`--snapshot` renders the window to a PNG and exits, so a change can be checked without clicking. The scripted typing hooks (`--edit-test`, `--propname-test "typed"`, `--propvalue-test "Key=typed"`, `--fold-refs`, `--complete-test`, `--command-test`, `--structure-test`) type into the opened note and save, so a `diff` shows exactly which lines changed.

## Layout

- `Sources/Editing.swift`: pure text rules (Enter, Tab, move, fields, block ids, frontmatter) and the self-test. No UI.
- `Sources/Views.swift`: the editor: styling, live preview, collapse, zoom, autocomplete, drawing.
- `Sources/main.swift`: vault scan and index, pages, journal, tag and task views, window and menus.
- `Sources/Bases.swift`: Obsidian bases: the YAML subset, the filter and formula language, running a view (all pure), and the table view.
- `Sources/Settings.swift`: the settings store, what is read from Obsidian, and the Settings window.
- `Sources/Toolbar.swift`: the toolbar and what its buttons do (capture, calendar, attach, side panel, pins).
