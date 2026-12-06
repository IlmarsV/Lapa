# Lapa

Native macOS outliner (Swift, AppKit, TextKit 1) that edits an Obsidian vault in place. Read `README.md` first for the feature list and file format. The test flags and the source layout are in `DEVELOPMENT.md`, which is kept on the build Mac and not in git.

## Rules

- The markdown file is the only source of truth. The editor's text is the file's body; frontmatter is kept byte for byte beside it. Never add a database or a hidden sidecar for note content.
- An edit may only change the lines it is about. A note that is opened and not edited must stay byte-identical.
- Never run or test against a real vault. Use `./scripts/make-test-vault.sh` and `--vault test-vault`.
- Put text rules in `Editing.swift` as pure functions and add a check to `runSelfTest()` for each one.
- Settings live in `Settings` (UserDefaults). Never write a setting into a note or into `.obsidian`. The one file the app writes there is `bookmarks.json`, because bookmarks are shared with Obsidian; it is edited as text so nothing else in it moves. Also and never hard-code one vault's folder names: resolve folders through `Settings.folder(_:)`.
- A feature whose folder is not set hides itself instead of failing.
- After any change: `./build.sh`, then `--selftest`, then a `--snapshot` of the affected view, and for anything that writes, a scripted typing hook plus a `diff` of the note.

## Build quirks on this toolchain

- `build.sh` calls `swiftc` directly and picks the newest SDK the installed compiler can use. SwiftPM and Xcode are not required and may not work.
- It builds into `Lapa.build.app` and swaps on success, so a failed build leaves the working app alone.

## TextKit lessons already paid for

- Hidden characters use the `.null` glyph property in `shouldGenerateGlyphs`. Null glyphs at the very start of a paragraph are attached to the previous line fragment, which makes the paragraph lay out as a continuation line. So: never hide leading indentation with null glyphs (zoom uses tab stops instead), and measure a line from its first shown character.
- Because of the same attachment, the paragraph spacing after a line is never asked for when the next line starts with hidden marks (a heading, a divider). Extra room under a line (query results) is therefore added to its fragment height in `shouldSetLineFragmentRect`, not through `paragraphSpacing`.
- A collapsed block hides its nested lines by nulling their glyphs but keeping their line breaks, then giving those lines zero height in `shouldSetLineFragmentRect`. A line counts as hidden when its line break carries `.olFolded`.
- Attribute-only changes need an explicit `invalidateGlyphs` + `invalidateLayout` (see `refreshGlyphs`).
- Reload a table before resizing its window, or it lays out against stale rows.
- Dialogs block the scripted tests. Keep the logic behind a dialog in a function a test hook can call.
