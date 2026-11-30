# Lapa

Lapa (Latvian for both "leaf" and "page") is a native macOS outliner that edits an Obsidian vault in place. The markdown files stay the only source of truth: no database, no import, no export.

It combines Obsidian's file format (folders, YAML frontmatter as page properties, wikilinks) with Logseq's way of working (outline-first editing, block references, block properties, supertags).

## Build

Needs only the Swift command line tools. No Xcode.

```bash
./build.sh
open Lapa.app
```

On first launch the app asks for your vault folder (the one containing `.obsidian`). Change it later in Settings, General.

## Toolbar and Settings

The toolbar has back and forward, Today, a calendar, New note, a template menu, Quick capture, Attach, Collapse all and Expand all, Pin, Properties, Side panel, Random note, Open in Obsidian and Settings. A button whose folder is not set (daily notes, templates, attachments) is left out.

Settings (Option+Cmd+,) has four tabs: General, Appearance, Folders and New notes. Folder settings are read from Obsidian's own files first (`.obsidian/daily-notes.json`, Templater's `templates_folder`, and `attachmentFolderPath`, `newFileLocation` and `userIgnoreFilters` in `.obsidian/app.json`), then guessed from folder names, and can be overridden. Everything is saved in the app's preferences (`defaults read local.lapa`), never in notes or in `.obsidian`. Look settings are shared by all vaults; folder settings are per vault.

## What it writes into your notes

| Feature | In the file |
|---|---|
| Block properties | `key:: value` lines indented under a bullet |
| Block reference | `^id` at the end of the block; `[[Note#^id]]` or `![[Note#^id]]` to reference it |
| Supertag | inline `#tag`; a note with `supertag: name` in its frontmatter defines it, and its top-level bullets are the fields. `extends: parent` inherits |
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

## Views

- **Journal:** the daily notes in one scroll, with "On this day" from past years under the newest.
- **Tasks:** open tasks and the idea, question and reminder markers across the vault.
- **Agenda:** dated blocks in date order, with a calendar to open any day's journal.
- **Tag page:** every block carrying a tag, as a table or as a board grouped by a field. Dragging a card to another column rewrites that field in the note.

## Trying changes safely

Never test against a real vault. Make a throwaway one and drive the app from the command line:

```bash
./scripts/make-test-vault.sh
B=Lapa.app/Contents/MacOS/Lapa
$B --selftest                                             # pure editing rules
$B --vault test-vault --open "Test note" --snapshot page.png
$B --vault test-vault --open "tasks:" --snapshot tasks.png
```

More flags for the newer parts: `--settings 0..3` opens a Settings tab (the snapshot is then of that window), `--set key=value` overrides a setting for one run without saving it (`--set theme=dark --set font="Avenir Next"`), `--side "Note"` opens the side panel, `--popover calendar|capture`, `--capture-test "text" [--mark "?"]`, `--attach-test /path/file`, `--fold-all`, `--pin-test "Note"`. Collapsed blocks and pins are remembered per file path, so remake the test vault state with `defaults delete local.lapa` keys if a typing test starts from an odd place.

`--snapshot` renders the window to a PNG and exits, so a change can be checked without clicking. The scripted typing hooks (`--edit-test`, `--tag-test`, `--complete-test`, `--command-test`, `--structure-test`) type into the opened note and save, so a `diff` shows exactly which lines changed.

## Layout

- `Sources/Editing.swift`: pure text rules (Enter, Tab, move, fields, block ids, frontmatter) and the self-test. No UI.
- `Sources/Views.swift`: the editor: styling, live preview, collapse, zoom, autocomplete, drawing.
- `Sources/main.swift`: vault scan and index, pages, journal, tag and task views, window and menus.
- `Sources/Settings.swift`: the settings store, what is read from Obsidian, and the Settings window.
- `Sources/Toolbar.swift`: the toolbar and what its buttons do (capture, calendar, attach, side panel, pins).
