#!/bin/bash
# Creates a small throwaway vault at ./test-vault for trying changes safely.
set -euo pipefail
cd "$(dirname "$0")/.."
V="test-vault"
rm -rf "$V"
mkdir -p "$V/.obsidian" "$V/3. Daily Notes" "$V/5. Notes/Projects" "$V/2. Resources/Templates" "$V/2. Resources/Supertags"
printf '{"types":{"Ate clean":"checkbox","Category":"multitext"}}' > "$V/.obsidian/types.json"
printf '{"folder":"3. Daily Notes/","template":"2. Resources/Templates/Daily template.md"}' > "$V/.obsidian/daily-notes.json"
printf -- '---\nSleep:\nAte clean:\n---\n### Daily Log\n___\n\n### Tasks\n___\n\n### Todays notes\n' > "$V/2. Resources/Templates/Daily template.md"
printf -- '---\nDate: {{date}}\nCategory:\n  - "[[Meeting]]"\n---\n# {{title}}\n- Attendees\n- Notes\n' > "$V/2. Resources/Templates/Meeting template.md"
printf -- '---\nsupertag: meeting\nextends: event\n---\n- status:: Open\n- due\n' > "$V/2. Resources/Supertags/Supertag - meeting.md"
printf -- '---\nsupertag: event\nextends:\n---\n- owner\n' > "$V/2. Resources/Supertags/Supertag - event.md"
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
echo "Created $PWD/$V"
