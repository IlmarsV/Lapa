<img src="docs/logo.png" width="120" alt="The Lapa icon: a green leaf with an indented outline cut out of it">

# Lapa

Lapa (Latvian for both "leaf" and "page") is a native macOS outliner that edits an Obsidian vault in place. The markdown files stay the only source of truth: no database, no import, no export.

It combines Obsidian's file format (folders, YAML frontmatter as page properties, wikilinks) with Logseq's way of working (outline-first editing, block references, block properties, tags).

## Screenshots

Taken with the made-up notes in `demo-vault`.

A daily note, with the meeting note created that day open beside it in the side panel. New notes are linked from the day they were made, under "Todays notes":

![A daily note with a meeting note in the side panel](docs/screenshots/side-panel.png)

### Customise folder selection according to your set-up

Lapa does not assume any folder names. In Settings, Folders, each folder is either read from Obsidian's own settings ("From Obsidian"), guessed from its name ("Found by name"), or picked by you with Choose. A folder that is not set switches off the feature that needs it.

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

The toolbar has a sidebar toggle, back and forward, Today, a calendar, Quick capture, New note, a template menu, Bookmark, Properties, Side panel, a More menu (Collapse all, Expand all, Attach, Random note, Open in Obsidian) and Settings. A button whose folder is not set (daily notes, templates, attachments) is left out.

Bookmark adds the open note to Obsidian's bookmarks or removes it. Bookmarked notes are listed in a "Bookmarks" group at the top of the sidebar, read from `.obsidian/bookmarks.json`, so the list is the same in both apps. This is the only file Lapa changes in `.obsidian`. Bookmarks of headings, blocks, folders and searches are kept but not listed.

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

- **Journal:** the daily notes in one scroll, with "On this day" from past years under the newest. It starts closed; click its arrow to open it.
- **Tasks:** open tasks and the idea, question and reminder markers across the vault. Tick the box beside an open task to finish it in its note (or beside a done one to reopen it).
- **Agenda:** dated blocks in date order, with a calendar to open any day's journal.
- **Base:** an Obsidian `.base` file, listed in the sidebar with a "base" mark, opens as a table with a tab per view: filters, formulas, columns, sorting, grouping and summaries are read from the file. Cards, kanban, list and feed views are shown as tables. Read-only; double-click a row to open the note. `![[Name.base#View]]` in a note lists that view's notes under the line.
- **Tag page:** the blocks carrying a tag plus the lines linking to a page of the same name, grouped by note and collapsible; when the blocks have fields, also a table and a board grouped by a field. Dragging a card to another column rewrites that field in the note.
