# Lapa FAQ

Plain-language answers about what Lapa is, what has been built, and how it works. For the short technical version, see `README.md`.

## The basics

### What is Lapa?

A Mac app for writing in your Obsidian vault as an outline, the way Roam and Logseq work. Every line is a bullet (a "block"), and blocks can sit inside other blocks.

It opens the same markdown files Obsidian uses. There is no second copy of your notes, no database, nothing to import or export.

### Why does it exist?

You like Obsidian's files and structure but prefer to write in an outliner. Logseq's new version stores notes in a database instead of plain files, so it no longer fits. Lapa gives you the Logseq way of writing on top of normal Obsidian files.

### What does it take from Obsidian, and what from Logseq?

| From Obsidian | From Logseq |
|---|---|
| Your folders and subfolders, as they are | Outline-first writing |
| Page properties (the YAML block at the top of a note) | Block properties |
| `[[wikilinks]]` | Block references |
| Daily notes and templates | Tags with a table and a board |
| Callouts, quotes, headings, bold, italics | The journal as one long scroll |

### Is it a real Mac app?

Yes. It is written in Swift using Apple's own toolkit, so it starts fast and scrolls fast. It is not a web page inside a window. It is Mac only; there is no iPhone version.

### Where does it live?

- The project (code): `~/Developer/Lapa`
- The app you launch: `~/Developer/Lapa/Lapa.app`
- Your notes: still in your vault, untouched in place

## Your notes and safety

### Can I still open my notes in Obsidian?

Yes. The files are ordinary markdown. You can use both apps on the same vault.

### Will my notes look different in Obsidian?

Mostly no. Three things look a bit raw there, and that is expected:

- Block properties show as plain text lines like `status:: active`.
- Query blocks show as the text `{{query ...}}` instead of a list of results.
- Notes written as outlines are all bullets.

Block references and `^ids` are standard Obsidian and work normally there.

### Does it change notes I only look at?

No. A note you open and do not edit stays exactly the same, byte for byte. When you do edit, only the lines you touched change. The YAML block at the top is kept exactly as it was unless you edit a property.

### How does saving work?

It saves by itself about half a second after you stop typing. There is no save button.

### What if I edit the same note in Obsidian at the same time?

Lapa checks the file on disk every second or two. If the note changed elsewhere and you have not typed anything, it just reloads. If you both changed it, it asks which version to keep: yours or the one on disk.

### Is there an undo?

Yes, Cmd+Z and Shift+Cmd+Z, like any Mac app.

## Writing

### How do I write and arrange blocks?

| Key | What it does |
|---|---|
| Enter | New block |
| Tab | Move the block one level in |
| Shift+Tab | Move the block one level out |
| Ctrl+Cmd+Up / Down | Move the block up or down (its children come along) |
| Option+Cmd+Left / Right | Collapse or expand a block's children |
| Cmd+. | Zoom in: show only this block and its children |
| Cmd+, | Zoom out |

Collapsed blocks are remembered per note. That memory is kept by the app, not written into the file.

### Does markdown formatting show properly?

Yes. Bold, italics, strikethrough, highlight, inline code, headings, links, quotes, callouts and dividers are drawn as the finished thing, and the symbols (`**`, `#`, `>`) are hidden. They reappear on the line your cursor is on, so you can edit them.

Quotes get a grey bar on the left. Callouts get a coloured box with a label; the colour follows the type (orange for warning, red for danger, green for tip or success, purple for question).

The font is iA Writer Quattro unless you pick another one in Settings.

### What can I type to get help while writing?

Four triggers open a small pick-list under the cursor:

| Type | You get |
|---|---|
| `[[` | A list of notes to link to |
| `#` | A list of tags |
| `((` | A search across blocks, to reference one |
| `/` | A menu of commands |

### What are the slash commands?

| Command | What it does |
|---|---|
| `/todo` `/done` | Task checkbox, open or finished |
| `/idea` `/question` `/reminder` | Your `[I]`, `[?]` and `[*]` markers |
| `/today` `/tomorrow` `/yesterday` | A link to that day's note |
| `/time` | The current time |
| `/link` `/ref` `/tag` | Start a note link, block reference or tag |
| `/query` | A live list of matching blocks |
| `/h1` `/h2` `/h3` | Headings |
| `/callout` `/quote` `/code` `/divider` | Only offered on an empty line |

## The Logseq features

### What are page properties?

The settings at the top of a note: Date, Category, Related and so on. Lapa shows them as a tidy panel above the note, and you can edit them there. They are saved in the same YAML block Obsidian reads.

### What are block properties?

Small labelled facts attached to one block instead of the whole page. In the file they are lines like this, tucked under the bullet:

```markdown
- Call Acme about renewal
  status:: waiting
  due:: 2026-12-04
```

In the app they are shown as neat label-and-value rows under the block, like in Logseq.

### What is a block reference?

A way to point at one specific block from somewhere else, so you do not have to copy the text.

- Type `((`, search, and pick the block. Or put the cursor on a block and press Shift+Cmd+C to copy a reference to it (Shift+Cmd+E copies an embed).
- The app adds a short id to the end of the original block (`^a1b2c3`) and inserts `[[Note#^a1b2c3]]` where you are.
- The reference shows the original block's text. If the original changes, the reference follows.
- A small number next to a block tells you how many places reference it. Click it to see them.

### What is a tag page?

Click a tag and you get everything said about it in one place: the blocks tagged `#sleep` and the lines that link to `[[Sleep]]`, grouped by note like linked references. Click a note's bullet to collapse or expand it.

When the tagged blocks carry fields (`status:: Open`), two more layouts appear:

- **Table:** one row per block, one column per field.
- **Board:** cards grouped into columns by one field, like a kanban. Drag a card to another column and the app rewrites that field in the note. There is also a "Move to" menu on each card.

### What is a query block?

A block that shows a live list of other blocks. For example:

```markdown
- {{query #meeting status:: open}}
```

You can mix a tag, a field and its value, plain words, and `todo` (only open tasks). The results are drawn under the line and are never saved into the file, so they are always current.

## Views

### What is the Journal? (Cmd+J)

Your daily notes in one continuous scroll, newest first. "Load older" shows more. If today's note does not exist yet, a button creates it from your Obsidian daily template. Under the newest day there is an "On this day" line with what you wrote on the same date in past years. It starts closed; click its arrow to open it.

### What is the Tasks view? (Cmd+T)

Every open task in the vault, plus your idea, question and reminder markers, in one list.

### What is the Agenda? (Cmd+D)

Blocks that have a date, in date order. A block lands here when it has a field such as `due::`, `deadline::`, `scheduled::` or `date::` with a date like `2026-12-04`, or a `📅 2026-12-04` mark. A small calendar on the side opens any day's journal.

### How do I find a note? (Cmd+O)

The sidebar shows all your folders and subfolders. The search box at the top filters notes as you type. Cmd+[ and Cmd+] go back and forward, like a browser.

### How do I make a new note? (Cmd+N)

Type a name and pick either a blank note (it starts with Date, Category and Related) or one of the notes in your `Templates` folder. The dialog tells you which folder it will be created in. Clicking a link to a note that does not exist offers the same dialog. An existing file is never overwritten.

### What are backlinks?

At the bottom of a note, a "Linked references" list of every other note that links to it, each with the blocks that mention it. The arrow on the heading closes or opens the whole list, and a click on a note's bullet collapses or expands that note's blocks. It catches up a few seconds after you save.

## Toolbar

### What do the buttons at the top do?

| Button | What it does |
|---|---|
| Sidebar | Shows or hides the left sidebar (Control+Cmd+S). The choice is remembered |
| Back, Forward | Like a browser (Cmd+[ and Cmd+]) |
| Today | Opens today's daily note. If it does not exist yet, it is created from your daily template (Shift+Cmd+J) |
| Calendar | A month view. Days with a daily note have a dot. Click a day to open it; an empty day asks before creating it |
| New note | Asks for a name, starting with today's date, and which template to use (Cmd+N) |
| Templates | "New note from" a template, shown with the folder it will be filed in. "Insert into this note" drops a template's body where your cursor is |
| Quick capture | One line straight into today's daily note under Tasks, as a task, idea, question or reminder (Option+Cmd+N) |
| Pin | Keeps this note in a "Pinned" group at the top of the sidebar |
| Properties | Shows or hides the properties panel above notes. In the panel, click a value or a name to change it, "+ Add property" to add one (it lists the property names your other notes already use first, then offers what you typed as a new one), and × to remove one. A date property takes typed days ("tomorrow", "next friday", "15 dec") and has a small calendar to pick from |
| Side panel | Opens this note in a second pane on the right, so you can go elsewhere in the main one (Option+Cmd+S). Control+click (or Shift+click) any link, or a note in the sidebar, to open it there. Both panes can be edited at any time |
| More (the circle with three dots) | Collapse all and Expand all fold or unfold every block. Attach a file copies it into your attachments folder and embeds it where your cursor is. Random note opens a note at random (not daily notes or templates). Open in Obsidian opens the same note there, useful for editing Bases |
| Settings | The gear (Option+Cmd+,) |

### How do I rename or move a note?

Shift+Cmd+R, More > Rename or Move Note, or right-click the note in the sidebar. Type a new name, pick a folder, or both. Every link to the note in other notes (and in bases) is rewritten to match; aliases, headings and block ids in those links are kept. There is no undo, so rename it back if you change your mind.

### Where do pictures go?

Paste a picture (or a file copied in Finder) into a note and it is stored in your attachments folder and embedded where the cursor is. Pictures are named after the note they go into: `Trip to Riga 1.png`, `Trip to Riga 2.png`, and in a daily note `2026-12-01 photo 1.png`. Other files keep their own name.

Buttons that need a folder you have not set are not shown. With no daily notes folder there is no Today, Calendar or Quick capture, and the Journal leaves the sidebar.

### Does a new note get linked from today's daily note?

Yes, if today's daily note exists and has a "Todays notes" heading: one line, `- [[Note name]]`, is added at the end of that section. No heading, no change. You can turn this off in Settings, New notes.

## Settings

### What can I change?

| Tab | What is there |
|---|---|
| General | What opens at launch (journal, last note, a chosen note), how fast it saves, which vault |
| Appearance | Font, code font, size (also Cmd+= and Cmd+-), line spacing, text width, light or dark, accent colour, background, how strong bullets and guide lines are, and whether markdown symbols are hidden |
| Folders | Daily notes on or off with their folder and template, where new notes go, templates, attachments, hidden folders, and which folder each template files into |
| New notes | Date at the start of the name, which properties a blank note starts with, the link from today's daily note |

Changes apply straight away.

### How does it know my folders?

It reads Obsidian's own settings first and marks those "From Obsidian". If Obsidian has nothing set, it looks for a folder with an obvious name ("Found by name"). You can override any of them, and "Reset" goes back to automatic.

### Where are settings saved?

In the app's own preferences on this Mac. Nothing is written into your notes or into Obsidian's settings folder.

## Setup and changes

### How do I start it?

```bash
open ~/Developer/Lapa/Lapa.app
```

The first time, macOS may ask for permission to read your Documents folder. Say yes, otherwise it cannot see the vault.

### How does it know where my vault is?

It was told once and remembers. To point it at a different vault, open Settings, General, and press Change next to the vault folder.

### Why is it called Lapa?

Lapa is Latvian for both "leaf" and "page". The app was called Outliner while it was being built.

### How do I change something in the app?

The code is five files in `~/Developer/Lapa/Sources`:

| File | What is in it |
|---|---|
| `Editing.swift` | The typing rules: what Enter, Tab and moving a block do |
| `Views.swift` | The editor: how text looks, hiding symbols, collapse, zoom, pick-lists |
| `main.swift` | Reading the vault, journal, tasks, agenda, tag pages, menus |
| `Settings.swift` | The Settings window and what is read from Obsidian |
| `Toolbar.swift` | The toolbar buttons and what each one does |

After a change, rebuild:

```bash
~/Developer/Lapa/build.sh
```

If the build fails, your working app is left alone. You do not need Xcode. The easiest route is to open the folder in Claude Code and ask for the change; `CLAUDE.md` in the project tells it the rules.

### How do I try changes without risking my notes?

Never test on the real vault. This makes a small fake vault inside the project to play with:

```bash
~/Developer/Lapa/scripts/make-test-vault.sh
```

### Is it on GitHub?

Not yet. The project is a git repository on this Mac with its history saved. Pushing it to a private GitHub repository is waiting on you installing and signing in to the `gh` tool.

## Limits

### What has not been tested?

Everything was checked with automated typing, file comparisons and screenshots on a test vault. Real hands-on use is still thin: mouse clicks, dragging cards on the board, dialogs and menu shortcuts have not been tried by a person. Expect some rough edges in the first days, and tell Claude what you hit.

### What is not built yet?

- Editing values directly in the tag table
- Renaming a note and updating every link to it
- "Unlinked references" (mentions of a note's name that are not links yet)
- Embeds that show a block together with its children
- Pictures and tables drawn inside the editor (they show as their markdown text)
- An iPhone app

### What other ideas are on the list?

Quick capture from anywhere on the Mac, a Todoist round trip, a habit strip on the journal, viewing a note as it was on an earlier date, asking Claude from inside a note, copying a block as an email, importing meeting notes, and resurfacing old notes. None of these are started.
