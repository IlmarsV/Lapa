# Outliner

A native macOS outliner that edits an Obsidian vault in place. The markdown files stay the only source of truth: no database, no import, no export.

It combines Obsidian's file format (folders, YAML frontmatter as page properties, wikilinks) with Logseq's way of working (outline-first editing, block references, block properties, supertags).

## Build

Needs only the Swift command line tools. No Xcode.

```bash
./build.sh
open Outliner.app
```

On first launch the app asks for your vault folder (the one containing `.obsidian`). To point it somewhere else later:

```bash
defaults write local.outliner vault "/path/to/vault"
```

## What it writes into your notes

| Feature | In the file |
|---|---|
| Block properties | `key:: value` lines indented under a bullet |
| Block reference | `^id` at the end of the block; `[[Note#^id]]` or `![[Note#^id]]` to reference it |
| Supertag | inline `#tag`; a note with `supertag: name` in its frontmatter defines it, and its top-level bullets are the fields. `extends: parent` inherits |
| Tasks and markers | `- [ ]`, `- [x]`, and any single-character marker such as `[I]` or `[?]` |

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
| Cmd+J / Cmd+T / Cmd+O / Cmd+N | journals / tasks / search / new note |
| Cmd+[ / Cmd+] | back / forward |

## Trying changes safely

Never test against a real vault. Make a throwaway one and drive the app from the command line:

```bash
./scripts/make-test-vault.sh
B=Outliner.app/Contents/MacOS/Outliner
$B --selftest                                             # pure editing rules
$B --vault test-vault --open "Test note" --snapshot page.png
$B --vault test-vault --open "tasks:" --snapshot tasks.png
```

`--snapshot` renders the window to a PNG and exits, so a change can be checked without clicking. The scripted typing hooks (`--edit-test`, `--tag-test`, `--complete-test`, `--command-test`, `--structure-test`) type into the opened note and save, so a `diff` shows exactly which lines changed.

## Layout

- `Sources/Editing.swift`: pure text rules (Enter, Tab, move, fields, block ids, frontmatter) and the self-test. No UI.
- `Sources/Views.swift`: the editor: styling, live preview, collapse, zoom, autocomplete, drawing.
- `Sources/main.swift`: vault scan and index, pages, journal, tag and task views, window and menus.
