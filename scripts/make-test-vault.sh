#!/bin/bash
# Creates a small throwaway vault at ./test-vault for trying changes safely.
set -euo pipefail
cd "$(dirname "$0")/.."
V="test-vault"
rm -rf "$V"
mkdir -p "$V/.obsidian" "$V/3. Daily Notes" "$V/5. Notes/Projects" "$V/2. Resources/Templates"
printf '{"types":{"Ate clean":"checkbox","Category":"multitext","End date":"date"}}' > "$V/.obsidian/types.json"
printf '{\n  "items": [\n    {\n      "type": "file",\n      "ctime": 1764000000000,\n      "path": "5. Notes/Projects/Test note.md",\n      "title": "My test note"\n    },\n    {\n      "type": "search",\n      "ctime": 1764000000001,\n      "query": "tag:#meeting"\n    },\n    {\n      "type": "group",\n      "ctime": 1764000000002,\n      "items": [\n        {\n          "type": "file",\n          "ctime": 1764000000003,\n          "path": "5. Notes/Projects/Website relaunch.md"\n        }\n      ],\n      "title": "Projects"\n    }\n  ]\n}' > "$V/.obsidian/bookmarks.json"
printf '{"folder":"3. Daily Notes/","template":"2. Resources/Templates/Daily template.md"}' > "$V/.obsidian/daily-notes.json"
printf -- '---\nSleep:\nAte clean:\n---\n### Daily Log\n___\n\n### Tasks\n___\n\n### Todays notes\n' > "$V/2. Resources/Templates/Daily template.md"
printf -- '---\nDate: {{date}}\nCategory:\n  - "[[Meeting]]"\n---\n# {{title}}\n- Attendees\n- Notes\n' > "$V/2. Resources/Templates/Meeting template.md"
printf -- '---\nStart:\nEnd date:\nStatus:\nCategory:\n  - "[[Project]]"\n---\n# {{title}}\n- Goal\n' > "$V/2. Resources/Templates/Project template.md"
printf -- '---\nStart:\nEnd date:\nStatus:\nCategory:\n  - "[[Project]]"\n---\n# Website relaunch\n- Goal\n' > "$V/5. Notes/Projects/Website relaunch.md"
printf -- '---\nSleep: 7\nAte clean: true\n---\n### Daily Log\n___\n- wrote some notes\n\t- see [[Test note]]\n\n### Tasks\n___\n- [ ] call the bank\n- [I] build a habit tracker\n- [?] what does Acme pay per seat\n- [x] already done\n' > "$V/3. Daily Notes/2026-01-15.md"
cat > "$V/5. Notes/Projects/Test note.md" <<'NOTE'
---
Date: 2026-01-15
Category:
  - "[[Personal growth]]"
Mood: 7
Ate clean: true
---
A paragraph with **bold**, *italic*, ==highlight==, `code` and a link to [[Other note]].

- Renewal call with Acme Corp #meeting ^call1
  status:: Waiting on client
  due:: 2026-02-01
- A parent block
	- a child
		- [ ] a task to do
		- [x] a finished task

> [!note] Title
> A callout with some contents.

> a plain quote

### A heading
- last block
NOTE
printf -- '- links to [[Test note]] and references [[Test note#^call1]]\n' > "$V/5. Notes/Other note.md"
SOON=$(date -v+3d +%F); LATER=$(date -v+20d +%F); PAST=$(date -v-9d +%F)
printf -- '- from a year earlier\n- second line that year\n' > "$V/3. Daily Notes/2025-01-15.md"
printf -- '- from two years earlier\n' > "$V/3. Daily Notes/2024-01-15.md"
cat > "$V/5. Notes/Pipeline.md" <<NOTE
- QBR with Globex #meeting
  status:: Done
  due:: $PAST
- Kickoff with Initech #meeting
  status:: Open
  due:: $SOON
- Pricing review with Umbrella #meeting
  status:: Waiting
  due:: $LATER
- [ ] send the contract 📅 $SOON
- Offsite planning #event
  owner:: [[Other note]]
NOTE
cat > "$V/5. Notes/Queries.md" <<'NOTE'
- Open meetings {{query #meeting status:: Open}}
- Everything tagged event {{query #event}}
- Open tasks mentioning the bank {{query todo bank}}
- Nothing matches this {{query #meeting status:: Nope}}
- a normal block after the queries
NOTE
# Obsidian bases: deals with a grouped, summed table and a second view, plus a note that embeds one.
mkdir -p "$V/1. Bases" "$V/5. Notes/Deals"
deal() { printf -- '---\nCategory:\n  - "[[Deals]]"\nCompany: %s\nValue: %s\nStage: %s\nProposed: %s\nClosed: %s\n---\n- notes about the deal\n' "$2" "$3" "$4" "$5" "$6" > "$V/5. Notes/Deals/$1.md"; }
deal "Acme renewal" "Acme Corp" 500 Draft "$PAST" ""
deal "Globex expansion" "Globex" 1200 Sent "$PAST" ""
deal "Initech seats" "Initech" 80 Draft "" ""
deal "Umbrella upsell" "Umbrella" 300 Won 2026-01-10 2026-02-01
deal "Deal template" "" "" "" "" ""
cat > "$V/1. Bases/Deals.base" <<'BASE'
filters:
  and:
    - Category.contains(link("Deals"))
    - not:
        - file.name.contains("template")
formulas:
  days_open: if(Proposed, (today() - Proposed).days, "")
properties:
  Value:
    displayName: Value ($/mo)
  formula.days_open:
    displayName: Days open
views:
  - type: table
    name: Open
    filters:
      and:
        - Closed.isEmpty()
    groupBy:
      property: Stage
      direction: ASC
    order:
      - file.name
      - Company
      - Value
      - Proposed
      - formula.days_open
    sort:
      - property: Value
        direction: DESC
    summaries:
      Value: Sum
    columnSize:
      file.name: 260
  - type: cards
    name: Closed
    filters:
      and:
        - '!note["Closed"].isEmpty()'
    order:
      - file.name
      - Company
      - Closed
BASE
printf -- '- Open deals ![[Deals.base#Open]]\n- the closed ones: [[Deals.base#Closed]]\n- a normal block after the base\n' > "$V/5. Notes/Deal review.md"
printf '{"attachmentFolderPath":"2. Resources/Attachments"}' > "$V/.obsidian/app.json"
# A query right before a heading and before a divider: its results must not be drawn over the lines above.
printf -- '### Daily Log\n___\n- wrote a line about the bank\n{{query bank}}\n### Meeting Log\n___\n- item {{query bank}}\n___\n- after\n' > "$V/5. Notes/Query before heading.md"
echo "Created $PWD/$V"
printf -- '---\nSleep: 5\n---\n### Daily Log\n___\n- slept badly, #sleep was about 4 hours\n- worked on [[Sleep]] routine with [[Other note]]\n\t- no screens after ten\n' > "$V/3. Daily Notes/2026-01-16.md"
printf -- '---\nSleep: 8\n---\n### Daily Log\n___\n- best [[Sleep]] in weeks\n- [[Sleep]] tracker says 8 hours\n' > "$V/3. Daily Notes/2026-01-17.md"
