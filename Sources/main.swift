import AppKit

// MARK: - Vault

final class Note {
    let url: URL
    let name: String
    let folder: String
    var modified: Date
    init(url: URL, folder: String, modified: Date = .distantPast) {
        self.url = url
        self.name = url.deletingPathExtension().lastPathComponent
        self.folder = folder
        self.modified = modified
    }
}

final class Node: NSObject {
    let name: String
    let path: String
    let note: Note?
    let isJournal: Bool
    var children: [Node]
    let reveal: String?     // for a text-search hit: the line to jump to in `note`
    var base: URL?          // an Obsidian `.base` file, shown as a table
    init(name: String, path: String, note: Note? = nil, isJournal: Bool = false, children: [Node] = [], reveal: String? = nil) {
        self.name = name
        self.path = path
        self.note = note
        self.isJournal = isJournal
        self.children = children
        self.reveal = reveal
    }
}

/// One line of one note, kept for block search and vault-wide text search.
struct LineHit {
    let note: Note
    let raw: String         // the line as written, trimmed
    let text: String        // without bullet, checkbox or block id
    let lower: NSString     // NSString: a literal search over tens of thousands of these is many times faster than String's
    let isItem: Bool
    var mark: String? = nil     // the character inside a bullet's [ ] checkbox, if it has one
}

/// A block with a date in a field such as `due::`, for the agenda.
struct DatedBlock {
    let date: String
    let field: String
    let hit: LineHit
}

protocol Reloadable: AnyObject {
    func reload()
}


struct TagInstance {
    let tag: String
    let note: Note
    let text: String                    // the block's text
    let raw: String                     // the line as written, to find it again
    let props: [String: String]
}

final class Vault {
    let root: URL
    private(set) var notes: [Note] = []
    private(set) var byName: [String: Note] = [:]
    private(set) var dailyFolder: URL?
    private(set) var checkboxKeys: Set<String> = []
    private(set) var propTypes: [String: String] = [:]
    private(set) var dailyTemplate: URL?
    private(set) var bases: [(name: String, path: String, url: URL)] = []      // Obsidian `.base` files
    private var baseRowList: [BaseRow] = []
    private var propValueCache: [String: [(text: String, link: Bool, count: Int)]] = [:]
    private var blob: [UInt8] = []                  // every indexed line, lowercased, as UTF-8 with a line break after each
    private var blobStarts: [Int] = []              // where each line starts in `blob`, plus the end

    /// Indexes (into `lines`) of the lines containing every one of the lowercase words, in order.
    /// One pass of `memmem` over the whole text: a few milliseconds for tens of thousands of lines.
    func lineMatches(_ words: [String]) -> [Int] {
        let needles = words.map { Array($0.utf8) }.filter { !$0.isEmpty && !$0.contains(10) }
        guard let first = needles.max(by: { $0.count < $1.count }), !blob.isEmpty else { return [] }
        var out: [Int] = []
        blob.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let end = raw.count
            var from = 0
            while from < end, let p = memmem(base + from, end - from, first, first.count) {
                let at = base.distance(to: UnsafeRawPointer(p))
                // The line holding this match: the last start that is not after it.
                var lo = 0, hi = blobStarts.count - 1
                while lo < hi - 1 { let mid = (lo + hi) / 2; if blobStarts[mid] <= at { lo = mid } else { hi = mid } }
                let start = blobStarts[lo], stop = blobStarts[lo + 1]
                if needles.allSatisfy({ memmem(base + start, stop - start, $0, $0.count) != nil }) { out.append(lo) }
                from = stop
            }
        }
        return out
    }
    private var linkLines: [String: [String: [String]]] = [:]       // note path -> link target -> the lines that link to it
    private var indexCache: [String: (stamp: Date, entry: NoteIndex)] = [:]     // only touched on `indexQueue`
    private let indexQueue = DispatchQueue(label: "lapa.index", qos: .userInitiated)
    var backlinks: [String: [Note]] = [:]
    var blockRefs: [String: [Note]] = [:]       // "page#^id" (lowercased page) -> notes that reference it
    var lines: [LineHit] = []
    var dated: [DatedBlock] = []
    static let dateFields: Set<String> = ["due", "deadline", "scheduled", "date", "when", "start", "end"]
    var tagInstances: [String: [TagInstance]] = [:]

    /// Blocks carrying `tag`.
    func instances(of tag: String) -> [TagInstance] { tagInstances[tag] ?? [] }

    /// A `{{query …}}` block: `#tag` picks the blocks carrying that tag, `key:: value` filters on a field,
    /// `todo` keeps open tasks, and any other words must appear in the block.
    /// Query and embedded-base results are kept until the index is rebuilt, so redrawing a note does not search the vault again.
    private var queryCache: [String: QueryResult] = [:]

    func query(_ text: String) -> QueryResult {
        if let hit = queryCache[text] { return hit }
        let result = runQuery(text)
        queryCache[text] = result
        return result
    }

    private func runQuery(_ text: String) -> QueryResult {
        let q = parseQuery(text)
        let tags = q.tags
        let openOnly = q.openOnly
        let words = q.keys.isEmpty ? q.segments[0] : []
        var found: [(Note, String, String)] = []     // note, text, raw
        if let first = tags.first {
            for item in instances(of: first) {
                let low = item.raw.lowercased()
                guard tags.dropFirst().allSatisfy({ low.contains("#" + $0) }),
                      queryMatches(q, line: low, props: item.props),
                      !openOnly || low.contains("[ ]") else { continue }
                found.append((item.note, item.text, item.raw))
            }
        } else if openOnly, !words.isEmpty {
            for i in lineMatches(words) where lines[i].mark == " " { found.append((lines[i].note, lines[i].text, lines[i].raw)) }
        } else if openOnly {
            for hit in lines where hit.mark == " " { found.append((hit.note, hit.text, hit.raw)) }
        } else if !words.isEmpty, q.keys.isEmpty {
            for i in lineMatches(words) where lines[i].isItem && !lines[i].lower.contains("{{query") {
                found.append((lines[i].note, lines[i].text, lines[i].raw))
            }
        }
        found.sort { $0.0.modified > $1.0.modified }
        return QueryResult(rows: found.prefix(12).map { QueryRow(text: $0.1, note: $0.0.name, raw: $0.2) }, total: found.count)
    }

    /// What past years' daily notes said on this same day, as markdown for the journal.
    func onThisDay(for name: String) -> String {
        guard name.count == 10, RX.isoDate.firstMatch(in: name, range: NSRange(location: 0, length: 10)) != nil else { return "" }
        let suffix = String(name.dropFirst(4))
        let past = dailyNotes(limit: 100_000).filter { $0.name.hasSuffix(suffix) && $0.name < name }
        guard !past.isEmpty else { return "" }
        var out = "### On this day\n"
        for note in past.prefix(6) {
            out += "[[\(note.name)]]\n"
            guard let text = try? String(contentsOf: note.url, encoding: .utf8) else { continue }
            var shown = 0
            for line in splitFront(text).body.components(separatedBy: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix("- ") || t.hasPrefix("* "), t.count > 4 else { continue }
                out += "\t- " + t.dropFirst(2) + "\n"
                shown += 1
                if shown == 5 { break }
            }
        }
        return out
    }

    /// Every bullet carrying the given checkbox mark, from the most recently edited notes first.
    private var taskCache: [String: [LineHit]] = [:]

    func tasks(mark: String, limit: Int) -> [LineHit] {
        let key = "\(mark)|\(limit)"
        if let hit = taskCache[key] { return hit }
        let result = findTasks(mark: mark, limit: limit)
        taskCache[key] = result
        return result
    }

    private func findTasks(mark: String, limit: Int) -> [LineHit] {
        var seen = 0
        var out: [LineHit] = []
        for hit in lines where hit.mark == mark {
            out.append(hit)
            seen += 1
            if seen >= 20000 { break }
        }
        return Array(out.sorted { $0.note.modified > $1.note.modified }.prefix(limit))
    }

    /// Notes in the templates folder, offered when creating a note.
    var templates: [Note] {
        guard let folder = Settings.shared.folder("templatesFolder").path else { return [] }
        return notes.filter { $0.folder == folder || $0.folder.hasPrefix(folder + "/") }
    }

    /// The text a new note starts with: a template with its placeholders filled in, or the blank default.
    func newNoteText(name: String, template: Note?) -> String {
        let today = isoDay(offset: 0)
        guard let template = template, var text = try? String(contentsOf: template.url, encoding: .utf8) else {
            return blankNoteText(props: Settings.shared.get("blankProps"), today: today)
        }
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        text = text.replacingOccurrences(of: "{{title}}", with: name)
        text = text.replacingOccurrences(of: "\\{\\{date(:[^}]*)?\\}\\}", with: today, options: .regularExpression)
        text = text.replacingOccurrences(of: "\\{\\{time(:[^}]*)?\\}\\}", with: time.string(from: Date()), options: .regularExpression)
        return text
    }

    /// Lines containing every word of the query, bullets first, newest notes first.
    func search(_ query: String, itemsOnly: Bool, limit: Int) -> [LineHit] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty, query.count >= 2 else { return [] }
        var out: [LineHit] = []
        for i in lineMatches(words) where !itemsOnly || lines[i].isItem {
            out.append(lines[i])
            if out.count >= 400 { break }
        }
        return Array(out.sorted { ($0.note.modified, $1.text.count) > ($1.note.modified, $0.text.count) }.prefix(limit))
    }

    /// Suggestions while typing `[[…` (notes) or `#…` (tags).
    func completions(kind: String, query: String) -> [Completion] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        func rank(_ name: String) -> Int? {
            let n = name.lowercased()
            if n.hasPrefix(q) { return 0 }
            if n.contains(" " + q) { return 1 }
            return n.contains(q) ? 2 : nil
        }
        if kind == "tag" {
            return tagInstances.keys.compactMap { name -> (Int, String)? in rank(name).map { ($0, name) } }
                .sorted { ($0.0, $0.1.count, $0.1) < ($1.0, $1.1.count, $1.1) }
                .prefix(8)
                .map { _, name in
                    let count = tagInstances[name]?.count ?? 0
                    return Completion(title: "#" + name, detail: "\(count) block\(count == 1 ? "" : "s")", insert: name)
                }
        }
        let unique = notes.filter { byName[$0.name.lowercased()] === $0 }
        let picked: [Note]
        if q.isEmpty {
            picked = Array(unique.sorted { $0.modified > $1.modified }.prefix(8))
        } else {
            picked = unique.compactMap { note -> (Int, Note)? in rank(note.name).map { ($0, note) } }
                .sorted { ($0.0, $0.1.name.count, $0.1.name) < ($1.0, $1.1.name.count, $1.1.name) }
                .prefix(8).map { $0.1 }
        }
        return picked.map { Completion(title: $0.name, detail: $0.folder.isEmpty ? "Vault root" : $0.folder, insert: $0.name) }
    }

    private var blockCache: [String: (date: Date?, blocks: [String: String])] = [:]

    static func blockKey(_ page: String, _ id: String) -> String { page.lowercased() + "#^" + id }

    /// The text of the block `^id` in `page`, read from disk and cached until the file changes.
    func blockText(page: String, id: String) -> String? {
        guard let note = byName[page.lowercased()] else { return nil }
        let date = (try? note.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let hit = blockCache[note.url.path], hit.date == date { return hit.blocks[id] }
        let blocks = (try? String(contentsOf: note.url, encoding: .utf8)).map { blockTexts(in: $0) } ?? [:]
        blockCache[note.url.path] = (date, blocks)
        return blocks[id]
    }

    init(root: URL) { self.root = root }

    /// Every folder and subfolder of the vault, with its notes. Hidden folders are skipped.
    func scan() -> [Node] {
        known = Dictionary(notes.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        dailyList = nil
        notes = []
        byName = [:]
        bases = []
        folderPaths = []
        let settings = Settings.shared
        settings.reloadObsidian()       // hidden folders are needed before the walk
        let tree = children(of: root, rel: "")
        settings.folders = folderPaths
        dailyFolder = settings.dailyFolder.map { root.appendingPathComponent($0) }
        dailyTemplate = settings.dailyTemplate.path.map { root.appendingPathComponent($0) }
        if let data = try? Data(contentsOf: root.appendingPathComponent(".obsidian/types.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let types = json["types"] as? [String: Any] {
            checkboxKeys = Set(types.compactMap { ($0.value as? String) == "checkbox" ? $0.key : nil })
            propTypes = types.compactMapValues { $0 as? String }
        }
        return tree
    }

    private var folderPaths: [String] = []
    private var known: [String: Note] = [:]         // the notes of the previous scan, by path

    private func children(of dir: URL, rel: String) -> [Node] {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        var folders: [Node] = []
        var files: [Node] = []
        for u in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let name = u.lastPathComponent
            let path = rel.isEmpty ? name : rel + "/" + name
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false {
                if name == "node_modules" || u.pathExtension == "app" || Settings.shared.isHidden(path) { continue }
                folderPaths.append(path)
                folders.append(Node(name: name, path: path, children: children(of: u, rel: path)))
            } else if u.pathExtension.lowercased() == "md" {
                let stamp = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                let note = known[u.path] ?? Note(url: u, folder: rel, modified: stamp ?? .distantPast)
                note.modified = stamp ?? note.modified
                notes.append(note)
                if byName[note.name.lowercased()] == nil { byName[note.name.lowercased()] = note }
                files.append(Node(name: note.name, path: path, note: note))
            } else if u.pathExtension.lowercased() == "base" {
                let node = Node(name: u.deletingPathExtension().lastPathComponent, path: path)
                node.base = u
                bases.append((node.name, path, u))
                files.append(node)
            }
        }
        return folders + files
    }

    /// A base by its path in the vault, or by its name as written in a link (`Name.base`).
    func base(_ spec: String) -> (name: String, path: String, url: URL)? {
        if let hit = bases.first(where: { $0.path == spec }) { return hit }
        let low = (spec.components(separatedBy: "/").last ?? spec).lowercased()
        let name = low.hasSuffix(".base") ? String(low.dropLast(5)) : low
        return bases.first { $0.name.lowercased() == name }
    }

    /// Every note as a base sees it. Built with the index, so asking costs nothing.
    func baseRows() -> [BaseRow] { baseRowList }

    /// The values other notes give this property, most used first. `link` marks a `[[wikilink]]` value.
    func propValues(_ key: String) -> [(text: String, link: Bool, count: Int)] {
        let low = key.lowercased()
        if let hit = propValueCache[low] { return hit }
        var counts: [String: (text: String, link: Bool, count: Int)] = [:]
        func add(_ v: BaseValue) {
            switch v {
            case .list(let items): items.forEach(add)
            case .link(let raw):
                let name = linkTarget(raw)
                counts["l:" + name.lowercased(), default: (name, true, 0)].count += 1
            case .str(let s):
                counts["s:" + s.lowercased(), default: (s, false, 0)].count += 1
            default: break
            }
        }
        for row in baseRowList { for p in row.props where p.key.lowercased() == low { add(p.value) } }
        let out = counts.values.sorted { ($1.count, $0.text) < ($0.count, $1.text) }
        propValueCache[low] = out
        return out
    }

    /// Every property name in use, with how many notes carry it. The spelling most notes use wins.
    func propNames() -> [(String, Int)] {
        var counts: [String: [String: Int]] = [:]
        for row in baseRowList { for p in row.props { counts[p.key.lowercased(), default: [:]][p.key, default: 0] += 1 } }
        return counts.values.map { spellings in
            (spellings.max { ($0.value, $1.key) < ($1.value, $0.key) }!.key, spellings.values.reduce(0, +))
        }
    }

    /// True when this property holds a day (Obsidian's type, its name, or what other notes put in it).
    func isDateProp(_ key: String) -> Bool {
        let type = propTypes[key] ?? propTypes.first { $0.key.lowercased() == key.lowercased() }?.value ?? ""
        return holdsDate(type: type, key: key, used: propValues(key).flatMap { Array(repeating: $0.text, count: $0.link ? 0 : $0.count) })
    }

    /// True when this property holds links in most notes that fill it (Category, Related …).
    func isLinkProp(_ key: String) -> Bool {
        let used = propValues(key)
        let links = used.reduce(0) { $0 + ($1.link ? $1.count : 0) }
        let total = used.reduce(0) { $0 + $1.count }
        return total > 0 && links * 2 > total
    }

    /// What to offer while a property's value is typed: the values already used for it, then (for a property
    /// of links) any note, then the typed words as a new link.
    func propCompletions(key: String, query: String, taken: Set<String>) -> [Completion] {
        if isDateProp(key) {        // a day: offer days, not what other notes hold
            return dateChoices(query, today: isoDay(offset: 0)).map { Completion(title: $0.title, detail: friendlyDay($0.day), insert: $0.day) }
        }
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let linky = isLinkProp(key)
        func rank(_ name: String) -> Int? {
            let n = name.lowercased()
            if q.isEmpty || n.hasPrefix(q) { return 0 }
            if n.contains(" " + q) { return 1 }
            return n.contains(q) ? 2 : nil
        }
        var out: [Completion] = []
        var seen = taken
        let used = propValues(key).compactMap { v -> (Int, Int, String, Bool)? in
            guard !taken.contains(v.text.lowercased()), let r = rank(v.text) else { return nil }
            return (r, -v.count, v.text, v.link)
        }.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.prefix(8)
        for v in used {
            seen.insert(v.2.lowercased())
            out.append(Completion(title: v.2, detail: "used in \(-v.1) note\(v.1 == -1 ? "" : "s")", insert: v.3 ? "[[" + v.2 + "]]" : v.2))
        }
        guard linky else { return out }
        if !q.isEmpty {
            for c in completions(kind: "link", query: q) where out.count < 8 && seen.insert(c.title.lowercased()).inserted {
                out.append(Completion(title: c.title, detail: c.detail, insert: "[[" + c.insert + "]]"))
            }
            let typed = query.trimmingCharacters(in: .whitespaces)
            if byName[q] == nil, !seen.contains(q) {
                out.append(Completion(title: typed, detail: "new link, no note yet", insert: "[[" + typed + "]]"))
            }
        }
        return out
    }

    /// An embedded base (`![[Name.base#View]]`) as a short live list under the line.
    func baseEmbed(_ target: String) -> QueryResult? {
        if let hit = queryCache["base:" + target] { return hit }
        let result = runBaseEmbed(target)
        if let r = result { queryCache["base:" + target] = r }
        return result
    }

    private func runBaseEmbed(_ target: String) -> QueryResult? {
        guard let parts = baseLinkParts(target), let hit = base(parts.name), let text = try? String(contentsOf: hit.url, encoding: .utf8) else { return nil }
        let file = parseBase(text)
        let index = file.views.firstIndex { $0.name.lowercased() == parts.view?.lowercased() } ?? 0
        let table = runBase(file, view: index, rows: baseRows(), now: Date())
        var rows: [QueryRow] = []
        for group in table.groups {
            for line in group.lines {
                let rest = zip(table.columns, line.cells).filter { $0.0.id != "file.name" && !$0.1.isEmpty }.prefix(3).map { $0.1 }
                let row = QueryRow(text: rest.joined(separator: "  ·  "), note: line.note, raw: "")
                row.noteFirst = true
                rows.append(row)
            }
        }
        return QueryResult(rows: Array(rows.prefix(12)), total: rows.count)
    }

    func dailyNotes(limit: Int) -> [Note] {
        if dailyList == nil {       // worked out once per scan: every journal page and the calendar ask for it
            guard let folder = dailyFolder?.standardizedFileURL.path else { return [] }
            let day = rx("^\\d{4}-\\d{2}-\\d{2}$")
            dailyList = notes
                .filter { $0.url.deletingLastPathComponent().standardizedFileURL.path == folder
                    && day.firstMatch(in: $0.name, range: NSRange(location: 0, length: ($0.name as NSString).length)) != nil }
                .sorted { $0.name > $1.name }
        }
        return Array((dailyList ?? []).prefix(limit))
    }
    private var dailyList: [Note]?

    /// The folders' modification dates. They change when a note is added, removed, renamed or moved, so an
    /// unchanged signature means the list of notes is still right and the vault need not be walked again.
    func folderSignature() -> [Date] {
        ([""] + folderPaths).map {
            let url = $0.isEmpty ? root : root.appendingPathComponent($0)
            return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
    }

    /// Everything the index knows about one note. Kept per file and reused until the file changes.
    struct NoteIndex {
        var hits: [LineHit] = []
        var dates: [DatedBlock] = []
        var links: [String] = []                    // link targets, lowercased
        var linkLines: [String: [String]] = [:]     // target -> up to 6 lines of this note that link to it
        var tags: [TagInstance] = []
        var refs: [String] = []
        var row: BaseRow
    }

    /// Reads one note into its index entry. Pure, so many notes can be read at once.
    static func indexNote(_ note: Note, text: String, root: String, stamp: Date) -> NoteIndex {
        var rel = note.url.standardizedFileURL.path
        if rel.hasPrefix(root + "/") { rel = String(rel.dropFirst(root.count + 1)) }
        var e = NoteIndex(row: baseRow(name: note.name, folder: note.folder, path: rel, text: text, mtime: stamp, ctime: stamp))
        let ns = text as NSString
        if text.contains("[[") {
            for line in text.components(separatedBy: "\n") where line.contains("[[") {
                let l = line as NSString
                var shown: String?
                var seenTargets = Set<String>()
                for m in RX.link.matches(in: line, range: NSRange(location: 0, length: l.length)) {
                    let target = linkTarget(l.substring(with: m.range(at: 1))).lowercased()
                    guard seenTargets.insert(target).inserted, (e.linkLines[target]?.count ?? 0) < 6 else { continue }
                    if shown == nil {
                        var t = line.trimmingCharacters(in: .whitespaces)
                        let info = lineInfo(t as NSString, 0)
                        if info.isItem { t = (t as NSString).substring(from: (info.marker as NSString).length) }
                        shown = t
                    }
                    e.linkLines[target, default: []].append(shown ?? "")
                }
            }
        }
        var lastItem: LineHit?
        for line in splitFront(text).body.split(separator: "\n", omittingEmptySubsequences: true) {
            let raw = line.trimmingCharacters(in: .whitespaces)
            guard raw.count > 2, !raw.hasPrefix("```"), raw != "___", raw != "---" else { continue }
            var shown = Substring(raw)
            var isItem = false
            var mark: String?
            if shown.hasPrefix("- ") || shown.hasPrefix("* ") || shown.hasPrefix("+ ") {
                isItem = true
                shown = shown.dropFirst(2)
                if shown.count > 3, shown.first == "[", shown[shown.index(shown.startIndex, offsetBy: 2)] == "]" {
                    mark = String(shown[shown.index(after: shown.startIndex)]).lowercased()
                    shown = shown.dropFirst(4)
                }
            }
            var display = String(shown)
            if display.contains("^"), let m = RX.blockId.firstMatch(in: display, range: NSRange(location: 0, length: (display as NSString).length)) {
                display = (display as NSString).substring(to: m.range.location)
            }
            guard !display.isEmpty else { continue }
            let hit = LineHit(note: note, raw: raw, text: display, lower: display.lowercased() as NSString, isItem: isItem, mark: mark)
            e.hits.append(hit)
            let rawNS = raw as NSString
            let whole = NSRange(location: 0, length: rawNS.length)
            if isItem {
                lastItem = hit
                let pin = rawNS.range(of: "📅")      // the Tasks plugin's due date
                if pin.location != NSNotFound,
                   let d = RX.isoDate.firstMatch(in: raw, range: NSRange(location: pin.location, length: rawNS.length - pin.location)) {
                    e.dates.append(DatedBlock(date: rawNS.substring(with: d.range), field: "due", hit: hit))
                }
            } else if let owner = lastItem, raw.contains("::"), let m = RX.rawProp.firstMatch(in: raw, range: whole),
                      Vault.dateFields.contains(rawNS.substring(with: m.range(at: 1)).lowercased()),
                      let d = RX.isoDate.firstMatch(in: raw, range: m.range(at: 2)) {
                e.dates.append(DatedBlock(date: rawNS.substring(with: d.range), field: rawNS.substring(with: m.range(at: 1)).lowercased(), hit: owner))
            }
        }
        var seen = Set<String>()
        for m in RX.link.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let target = linkTarget(ns.substring(with: m.range(at: 1))).lowercased()
            if seen.insert(target).inserted { e.links.append(target) }
        }
        if text.contains("#") {
            let lines = text.components(separatedBy: "\n")
            var fence = false
            for (i, line) in lines.enumerated() {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fence.toggle(); continue }
                if fence || !line.contains("#") || line.contains("{{query") { continue }   // a query is not a tagged block
                let l = line as NSString
                let found = RX.tag.matches(in: line, range: NSRange(location: 0, length: l.length))
                if found.isEmpty { continue }
                var props: [String: String] = [:]
                var j = i + 1
                while j < lines.count {
                    let pl = lines[j] as NSString
                    guard let pm = RX.propLine.firstMatch(in: lines[j], range: NSRange(location: 0, length: pl.length)) else { break }
                    props[pl.substring(with: pm.range(at: 1)).lowercased()] = pl.substring(with: pm.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    j += 1
                }
                var shown = l.substring(from: min(lineInfo(l, 0).textStart, l.length))
                if let bm = RX.blockId.firstMatch(in: shown, range: NSRange(location: 0, length: (shown as NSString).length)) {
                    shown = (shown as NSString).substring(to: bm.range.location)
                }
                var seenTags = Set<String>()
                for m in found {
                    let tag = String(l.substring(with: m.range).dropFirst()).lowercased()
                    if seenTags.insert(tag).inserted {
                        e.tags.append(TagInstance(tag: tag, note: note, text: shown,
                                                                  raw: line.trimmingCharacters(in: .whitespaces), props: props))
                    }
                }
            }
        }
        guard text.contains("#^") else { return e }
        var seenRefs = Set<String>()
        for m in RX.blockRef.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let page = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let key = Vault.blockKey(page.isEmpty ? note.name : linkTarget(page), ns.substring(with: m.range(at: 2)))
            if seenRefs.insert(key).inserted { e.refs.append(key) }
        }
            return e
    }

    /// Rebuilds the index, reading only the notes whose file changed since last time (all of them, on several
    /// cores, the first time). `done` hears whether anything changed.
    func buildBacklinks(done: @escaping (Bool) -> Void) {
        let snapshot = notes
        let rootPath = root.standardizedFileURL.path
        indexQueue.async {
            let stamps = snapshot.map { (try? $0.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast }
            var entries = [NoteIndex?](repeating: nil, count: snapshot.count)
            var todo: [Int] = []
            for (i, note) in snapshot.enumerated() {
                if let cached = self.indexCache[note.url.path], cached.stamp == stamps[i] { entries[i] = cached.entry } else { todo.append(i) }
            }
            entries.withUnsafeMutableBufferPointer { buffer in
                let slots = buffer
                DispatchQueue.concurrentPerform(iterations: todo.count) { k in
                    let i = todo[k]
                    guard let text = try? String(contentsOf: snapshot[i].url, encoding: .utf8) else { return }
                    slots[i] = Vault.indexNote(snapshot[i], text: text, root: rootPath, stamp: stamps[i])
                }
            }
            var cache: [String: (stamp: Date, entry: NoteIndex)] = [:]
            cache.reserveCapacity(snapshot.count)
            var map: [String: [Note]] = [:]
            var refs: [String: [Note]] = [:]
            var hits: [LineHit] = []
            var dates: [DatedBlock] = []
            var tags: [String: [TagInstance]] = [:]
            var rows: [BaseRow] = []
            var lines: [String: [String: [String]]] = [:]
            rows.reserveCapacity(snapshot.count)
            for (i, note) in snapshot.enumerated() {
                guard let e = entries[i] else { continue }
                cache[note.url.path] = (stamps[i], e)
                hits += e.hits
                dates += e.dates
                for target in e.links { map[target, default: []].append(note) }
                for key in e.refs { refs[key, default: []].append(note) }
                for t in e.tags { tags[t.tag, default: []].append(t) }
                rows.append(e.row)
                if !e.linkLines.isEmpty { lines[note.url.path] = e.linkLines }
            }
            // One long lowercase text of every line, for searching: a single pass over it finds a word far faster
            // than asking each line in turn.
            var blob: [UInt8] = []
            blob.reserveCapacity(hits.count * 64)
            var starts: [Int] = []
            starts.reserveCapacity(hits.count + 1)
            for hit in hits { starts.append(blob.count); blob.append(contentsOf: (hit.lower as String).utf8); blob.append(10) }
            starts.append(blob.count)
            let changed = !todo.isEmpty || cache.count != self.indexCache.count
            self.indexCache = cache
            DispatchQueue.main.async {
                for (i, note) in snapshot.enumerated() where stamps[i] != .distantPast { note.modified = stamps[i] }
                guard changed || self.lines.isEmpty else { done(false); return }
                self.backlinks = map
                self.blockRefs = refs
                self.lines = hits
                self.blob = blob
                self.blobStarts = starts
                self.dated = dates
                self.queryCache = [:]
                self.taskCache = [:]
                self.tagInstances = tags
                self.baseRowList = rows
                self.propValueCache = [:]
                self.linkLines = lines
                done(changed)
            }
        }
    }

    /// Markdown listing the lines that link to `note`, newest source first.
    /// Every note that links to `note`, with the lines that mention it nested under each.
    func references(to note: Note) -> (count: Int, text: String) {
        let key = note.name.lowercased()
        let sources = (backlinks[key] ?? []).filter { $0 !== note }.sorted { $0.name > $1.name }
        guard !sources.isEmpty else { return (0, "") }
        var out = referenceOutline(sources.prefix(Vault.mentionLimit).map { ($0.name, linkLines[$0.url.path]?[key] ?? []) })
        if sources.count > Vault.mentionLimit { out += "Showing the newest \(Vault.mentionLimit) pages.\n" }
        return (sources.count, out)
    }
    static let mentionLimit = 150

    /// Everything said about a tag: the blocks tagged `#tag` and the lines linking to a page of the same name,
    /// grouped by note like linked references.
    func tagMentions(_ tag: String) -> (tagged: Int, linked: Int, notes: Int, text: String) {
        var byNote: [String: (note: Note, lines: [String])] = [:]
        let tagged = tagInstances[tag] ?? []
        for t in tagged { byNote[t.note.url.path, default: (t.note, [])].lines.append(t.text) }
        var linked = 0
        for src in backlinks[tag] ?? [] {
            let lines = linkLines[src.url.path]?[tag] ?? []
            linked += max(1, lines.count)
            byNote[src.url.path, default: (src, [])].lines += lines
        }
        let groups = byNote.values.sorted { $0.note.name > $1.note.name }
        var out = referenceOutline(groups.prefix(Vault.mentionLimit).map { ($0.note.name, $0.lines) })
        if groups.count > Vault.mentionLimit { out += "Showing the newest \(Vault.mentionLimit) pages.\n" }
        return (tagged.count, linked, groups.count, out)
    }
}

// MARK: - Page

final class PageView: NSView, NSTextViewDelegate {
    override var isFlipped: Bool { true }

    /// The collapse arrows hang to the left of the page's own area, so a click there would miss the page and its text. Let it through.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let hit = super.hitTest(point) { return hit }
        guard !isHidden, !text.isHidden, let up = superview else { return nil }
        let local = convert(point, from: up)
        return text.frame.contains(local) ? text.hitTest(local) : nil
    }
    let note: Note
    weak var app: AppController?
    private let journal: Bool
    private let titleLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let propsView = PropsView()
    let text = OutlineTextView.make()
    private let refs = OutlineTextView.make()
    var refsText: OutlineTextView { refs }
    private var front = ""
    private var diskData = Data()
    private var modDate: Date?
    private(set) var dirty = false
    var side = false                    // shown in the side panel
    private var saveTimer: Timer?
    private var zoomPrefix = ""         // body text before the block that is zoomed into
    private var zoomSuffix = ""         // body text after it
    private let crumb = NSButton(title: "", target: nil, action: nil)
    private var isZoomed: Bool { !crumb.isHidden }
    var showsOnThisDay = false          // the newest journal day also shows past years' entries
    private let pastToggle = NSButton(title: "", target: nil, action: nil)     // "On this day": closed until its arrow is clicked
    private var pastOpen = CommandLine.arguments.contains("--on-this-day")
    private var pastCount = 0

    init(note: Note, app: AppController, journal: Bool) {
        self.note = note
        self.app = app
        self.journal = journal
        super.init(frame: .zero)
        titleLabel.font = Theme.named(bold: true, size: journal ? 20 : 22)
        titleLabel.textColor = Theme.text
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.stringValue = journal ? PageView.niceDate(note.name) : note.name
        pathLabel.font = Theme.named(bold: false, size: 12)
        pathLabel.textColor = Theme.faint
        pathLabel.stringValue = note.folder.isEmpty ? "Vault root" : note.folder
        propsView.collapsible = journal
        propsView.collapsed = journal
        propsView.checkboxKeys = app.vault.checkboxKeys
        propsView.onSet = { [weak self] prop, value in self?.set(prop, value) }
        propsView.onAdd = { [weak self] name in self?.addProperty(name) ?? false }
        propsView.onRename = { [weak self] prop, name in self?.renameProperty(prop.key, to: name) ?? false }
        propsView.onRemove = { [weak self] prop in self?.removeProperty(prop.key) }
        propsView.onResize = { [weak self] in self?.app?.relayout() }
        propsView.suggest = { [weak app] prop, query, taken in app?.vault.propCompletions(key: prop.key, query: query, taken: taken) ?? [] }
        propsView.suggestNames = { [weak app] typed, have in
            propNameChoices(typed, used: app?.vault.propNames() ?? [], have: have).map { Completion(title: $0.title, detail: $0.detail, insert: $0.insert) }
        }
        propsView.onOpenLink = { [weak app] target in app?.open(target) }
        propsView.canOpenDay = app.vault.dailyFolder != nil
        propsView.onOpenDay = { [weak app] day in
            guard let app = app, app.vault.dailyFolder != nil else { return false }
            app.openDay(day)
            return true
        }
        propsView.isLinkProp = { [weak app] prop in app?.vault.isLinkProp(prop.key) ?? false }
        propsView.isDateProp = { [weak app] prop in prop.list == nil && (app?.vault.isDateProp(prop.key) ?? false) }
        text.delegate = self
        text.gutter = 14
        text.onLink = { [weak app] target in app?.open(target) }
        text.onPasteFiles = { [weak self, weak app] urls in
            guard let self = self, let app = app else { return false }
            return !urls.filter { app.attach($0, to: self) != nil }.isEmpty
        }
        text.onPastePicture = { [weak self, weak app] data, ext in
            guard let self = self else { return false }
            return app?.attachPicture(data, ext: ext, to: self) != nil
        }
        for view in [text, refs] {
            view.pageName = note.name
            view.resolve = { [weak app] page, id in app?.vault.blockText(page: page, id: id) }
        }
        for view in [text, refs] {
            view.runQuery = { [weak app] q in
                if q.hasPrefix("base:") { return app?.vault.baseEmbed(String(q.dropFirst(5))) ?? QueryResult(rows: [], total: 0) }
                return app?.vault.query(q) ?? QueryResult(rows: [], total: 0)
            }
            view.onOpenBlock = { [weak app] note, raw in app?.open(note, revealing: raw) }
        }
        text.completions = { [weak app] kind, query in
            guard let app = app else { return [] }
            return kind == "block" ? app.blockCompletions(query) : app.vault.completions(kind: kind, query: query)
        }
        text.refCount = { [weak app] page, id in app?.vault.blockRefs[Vault.blockKey(page, id)]?.count ?? 0 }
        refs.isEditable = false
        refs.isSelectable = true
        refs.onLink = { [weak app] target in app?.open(target) }
        refs.foldsReadOnly = true
        refs.onFoldChange = { [weak app] in app?.relayout() }
        if !journal { pastOpen = !CommandLine.arguments.contains("--refs-closed") }     // linked references start open
        text.onZoomIn = { [weak self] loc in self?.zoomIn(at: loc) }
        text.onZoomOut = { [weak self] in self?.zoomOut(toParent: true) }
        text.onFoldChange = { [weak self] in self?.rememberFolds(); self?.app?.relayout() }
        crumb.isBordered = false
        crumb.font = Theme.small
        crumb.contentTintColor = Theme.muted
        crumb.alignment = .left
        crumb.lineBreakMode = .byTruncatingMiddle
        crumb.target = self
        crumb.action = #selector(crumbClicked)
        crumb.isHidden = true
        pastToggle.isBordered = false
        pastToggle.font = Theme.named(bold: true, size: 15)
        pastToggle.contentTintColor = Theme.muted
        pastToggle.alignment = .left
        pastToggle.target = self
        pastToggle.action = #selector(togglePast)
        pastToggle.isHidden = true
        [titleLabel, pathLabel, propsView, crumb, text, pastToggle, refs].forEach(addSubview)
        pathLabel.isHidden = journal
        refs.isHidden = journal
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    static func niceDate(_ name: String) -> String {
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyy-MM-dd"
        guard let date = parse.date(from: name) else { return name }
        let show = DateFormatter()
        show.locale = Locale(identifier: "en_GB")
        show.dateFormat = "EEEE, d MMMM yyyy"
        return show.string(from: date)
    }

    func load() {
        guard let data = try? Data(contentsOf: note.url) else { return }
        diskData = data
        modDate = (try? note.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let caret = text.selectedRange()
        if let string = String(data: data, encoding: .utf8) {
            let parts = splitFront(string)
            front = parts.front
            text.isEditable = true
            zoomPrefix = ""
            zoomSuffix = ""
            crumb.isHidden = true
            text.baseLevel = 0
            text.setText(parts.body)
            restoreFolds()
        } else {    // not valid UTF-8: show it, never write it
            front = ""
            text.isEditable = false
            text.setText(String(decoding: data, as: UTF8.self))
        }
        let length = (text.string as NSString).length
        text.setSelectedRange(NSRange(location: min(caret.location, length), length: 0))
        propsView.props = parseProps(front)
        dirty = false
    }

    // MARK: Zoom and collapse

    private var foldKey: String { "folds:" + note.url.path }

    private func rememberFolds() {
        var all = Set(UserDefaults.standard.stringArray(forKey: foldKey) ?? [])
        // Lines hidden by the current zoom keep their remembered state.
        let s = text.string as NSString
        var visible = Set<String>()
        var loc = 0
        while loc < s.length {
            let info = lineInfo(s, loc)
            visible.insert(s.substring(with: info.content).trimmingCharacters(in: .whitespaces))
            loc = NSMaxRange(info.range)
            if info.range.length == 0 { break }
        }
        all.subtract(visible)
        all.formUnion(text.foldedLines())
        if all.isEmpty { UserDefaults.standard.removeObject(forKey: foldKey) } else { UserDefaults.standard.set(Array(all), forKey: foldKey) }
    }

    private func restoreFolds() {
        text.restoreFolds(Set(UserDefaults.standard.stringArray(forKey: foldKey) ?? []))
    }

    /// Shows only one block and what is nested under it. The rest of the note is kept aside
    /// untouched and put back around it on every save.
    func zoomIn(at loc: Int) {
        let s = text.string as NSString
        guard text.isEditable, let b = blockRanges(s, loc) else { NSSound.beep(); return }
        let start = b.line.range.location
        guard start > 0 || b.subEnd < s.length else { return }
        zoomPrefix += s.substring(to: start)
        zoomSuffix = s.substring(from: b.subEnd) + zoomSuffix
        text.baseLevel = text.unit == "\t" ? b.line.lead.filter { $0 == "\t" }.count : 0
        text.setText(s.substring(with: NSRange(location: start, length: b.subEnd - start)))
        restoreFolds()
        text.setFold(at: 0, folded: false, notify: false)
        text.setSelectedRange(NSRange(location: NSMaxRange(lineInfo(text.string as NSString, 0).content), length: 0))
        updateCrumb()
        app?.relayout()
    }

    func zoomOut(toParent: Bool) {
        guard isZoomed else { return }
        let root = (zoomPrefix as NSString).length
        let full = zoomPrefix + text.string + zoomSuffix
        zoomPrefix = ""
        zoomSuffix = ""
        crumb.isHidden = true
        text.baseLevel = 0
        text.setText(full)
        restoreFolds()
        let s = full as NSString
        let rootInfo = lineInfo(s, root)
        var parent: Int?
        if toParent {
            var p = rootInfo.range.location
            while p > 0 {
                let prev = lineInfo(s, p - 1)
                p = prev.range.location
                if prev.isItem && prev.width < rootInfo.width { parent = p; break }
                if !prev.isBlank && prev.width == 0 && !prev.isItem { break }
            }
        }
        if let p = parent {
            zoomIn(at: p)
        } else {
            text.setSelectedRange(NSRange(location: min(NSMaxRange(rootInfo.content), s.length), length: 0))
            app?.relayout()
            text.scrollRangeToVisible(text.selectedRange())
        }
    }

    @objc private func crumbClicked() { zoomOut(toParent: false) }

    private func updateCrumb() {
        let s = zoomPrefix as NSString
        var trail: [String] = []
        var width = lineInfo(text.string as NSString, 0).width
        var p = s.length
        while p > 0 && width > 0 {
            let prev = lineInfo(s, p - 1)
            p = prev.range.location
            if prev.isItem && prev.width < width {
                let t = s.substring(with: NSRange(location: prev.textStart, length: NSMaxRange(prev.content) - prev.textStart))
                trail.insert(t.count > 32 ? String(t.prefix(31)) + "…" : t, at: 0)
                width = prev.width
            }
        }
        crumb.title = "‹  " + ([note.name] + trail).joined(separator: "  ›  ")
        crumb.isHidden = false
    }

    func loadReferences() {
        guard let app = app else { return }
        if journal {
            guard showsOnThisDay else { return }
            // The heading line becomes the arrow button; the entries under it show only when it is open.
            let past = app.vault.onThisDay(for: note.name).components(separatedBy: "\n").dropFirst()
            pastCount = past.filter { $0.hasPrefix("[[") }.count
            let text = past.joined(separator: "\n")
            if refs.string != text { refs.setText(text) }
            showPast()
            return
        }
        let found = app.vault.references(to: note)
        pastCount = found.count
        if refs.string != found.text { refs.setText(found.text) }
        showPast()
    }

    private func showPast() {
        pastToggle.isHidden = pastCount == 0
        pastToggle.title = (pastOpen ? "▾" : "▸") + (journal ? "  On this day" : "  Linked references") + " (\(pastCount))"
        refs.isHidden = pastCount == 0 || !pastOpen
    }

    @objc func togglePast() {
        pastOpen.toggle()
        showPast()
        app?.relayout()
    }

    func textDidChange(_ notification: Notification) {
        dirty = true
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Double(Settings.shared.get("autosave")) ?? 0.6, repeats: false) { [weak self] _ in self?.save() }
        app?.relayout()
    }

    private func set(_ prop: Prop, _ value: String) {
        let typed = listValues(value)
        let type = app?.vault.propTypes[prop.key] ?? ""
        if prop.list != nil || ["multitext", "tags", "aliases"].contains(type) || typed.allLinks {
            // Lists stay lists of quoted values. Where the vault fills this property with links, plain words become links.
            let linky = !typed.allLinks && (app?.vault.isLinkProp(prop.key) ?? false)
            front = setListProp(front, prop, linky ? linkified(typed.values) : typed.values)
        } else if app?.vault.isDateProp(prop.key) == true, let day = parseTypedDate(value, today: isoDay(offset: 0)) {
            front = setProp(front, prop, day)       // "tomorrow" is written as the day it means
        } else {
            front = setProp(front, prop, value)
        }
        propsView.props = parseProps(front)
        dirty = true
        save()
        app?.relayout()
    }

    private func frontChanged(_ new: String) {
        front = new
        propsView.props = parseProps(front)
        dirty = true
        save()
        app?.relayout()
    }

    func propNameTest(typed: String) -> [String] { propsView.nameTest(typed: typed) }
    func propClickTest(key: String) -> Bool { propsView.clickTest(key: key) }
    func propTest(key: String, typed: String) -> [String] { propsView.typeTest(key: key, typed: typed) }

    private func prop(_ key: String) -> Prop? { parseProps(front).first { $0.key == key } }

    @discardableResult func addProperty(_ name: String) -> Bool {
        guard text.isEditable, let new = addProp(front, key: name) else { return false }
        frontChanged(new)
        return true
    }

    @discardableResult func renameProperty(_ key: String, to name: String) -> Bool {
        guard text.isEditable, let p = prop(key), let new = renameProp(front, p, to: name) else { return false }
        frontChanged(new)
        return true
    }

    func removeProperty(_ key: String) {
        guard text.isEditable, let p = prop(key) else { return }
        frontChanged(removeProp(front, p))
    }

    func setProperty(_ key: String, to value: String) {
        if let p = prop(key) { set(p, value) }
    }

    /// Writes the note only if its content differs from what is on disk, and never
    /// silently over a version that someone else changed in the meantime.
    func save() {
        saveTimer?.invalidate()
        guard dirty, text.isEditable else { return }
        let data = Data((front + zoomPrefix + text.string + zoomSuffix).utf8)
        if data == diskData { dirty = false; return }
        if let now = try? Data(contentsOf: note.url), now != diskData {
            let alert = NSAlert()
            alert.messageText = "“\(note.name)” changed on disk"
            alert.informativeText = "Another app changed this note while you were editing it here."
            alert.addButton(withTitle: "Keep my version")
            alert.addButton(withTitle: "Use the version on disk")
            if alert.runModal() == .alertSecondButtonReturn {
                load()
                app?.relayout()
                return
            }
        }
        do {
            try data.write(to: note.url, options: .atomic)
            diskData = data
            modDate = (try? note.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            dirty = false
            app?.allPages.forEach { if $0 !== self && $0.note.url == note.url { $0.checkDisk() } }     // the same note open in the other pane
            app?.scheduleReindex()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Picks up edits made by Obsidian, scripts or anything else while the note is open.
    func checkDisk() {
        guard !dirty else { return }
        let date = (try? note.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard date != modDate, let now = try? Data(contentsOf: note.url) else { return }
        modDate = date
        if now != diskData {
            load()
            app?.relayout()
        }
    }

    func layout(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        titleLabel.frame = NSRect(x: 6, y: y, width: width - 6, height: 32)
        y += 36
        if !journal {
            pathLabel.frame = NSRect(x: 6, y: y, width: width - 6, height: 16)
            y += 26
        }
        propsView.isHidden = !journal && !Settings.shared.isOn("showProps")
        let ph = propsView.isHidden ? 0 : propsView.layout(width: width)
        propsView.frame = NSRect(x: 0, y: y, width: width, height: ph)
        if ph > 0 { y += ph + 14 }
        if isZoomed {
            crumb.frame = NSRect(x: 0, y: y, width: width, height: 22)
            y += 30
        }
        let g = text.gutter      // the collapse arrows hang to the left of the column, so the text lines up with the title
        text.frame = NSRect(x: -g, y: y, width: width + g, height: text.frame.height)
        let th = text.fittingHeight()
        text.frame = NSRect(x: -g, y: y, width: width + g, height: th)
        y += th
        if !pastToggle.isHidden {
            y += 28
            pastToggle.frame = NSRect(x: 0, y: y, width: min(width, 240), height: 24)
            y += 24
        }
        if !refs.isHidden && !refs.string.isEmpty {
            y += pastToggle.isHidden ? 36 : 8
            refs.frame = NSRect(x: 0, y: y, width: width, height: refs.frame.height)
            let rh = refs.fittingHeight()
            refs.frame = NSRect(x: 0, y: y, width: width, height: rh)
            y += rh
        } else {
            refs.frame = .zero
        }
        return y
    }
}

// MARK: - Tag page

/// Every block carrying a tag, as a table with one column per field.
final class TagView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    override var isFlipped: Bool { true }
    let tagName: String
    weak var app: AppController?
    private let title = NSTextField(labelWithString: "")
    private let info = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private let tableScroll = NSScrollView()
    private var rows: [(values: [String: String], item: TagInstance)] = []
    private let mentions = OutlineTextView.make()
    var mentionsText: OutlineTextView { mentions }
    private let mentionScroll = NSScrollView()
    private let mode = NSSegmentedControl(labels: ["Mentions", "Table", "Board"], trackingMode: .selectOne, target: nil, action: nil)
    private let fieldPicker = NSPopUpButton()
    private let boardScroll = NSScrollView()
    private let board = FlippedView()
    private var fields: [String] = []

    init(tag: String, app: AppController) {
        self.tagName = tag
        self.app = app
        super.init(frame: .zero)
        title.font = Theme.named(bold: true, size: 22)
        title.stringValue = "#" + tagName
        info.font = Theme.small
        info.textColor = Theme.muted
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.target = self
        table.doubleAction = #selector(openRow)
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true
        tableScroll.borderType = .lineBorder
        mode.selectedSegment = CommandLine.arguments.contains("--board") ? 2 : CommandLine.arguments.contains("--table") ? 1 : 0
        mentions.isEditable = false
        mentions.isSelectable = true
        mentions.foldsReadOnly = true
        mentions.onLink = { [weak app] target in app?.open(target) }
        mentions.onFoldChange = { [weak self] in self?.sizeMentions() }
        mentionScroll.documentView = mentions
        mentionScroll.hasVerticalScroller = true
        mentionScroll.drawsBackground = false
        addSubview(mentionScroll)
        mode.target = self
        mode.action = #selector(modeChanged)
        fieldPicker.target = self
        fieldPicker.action = #selector(modeChanged)
        boardScroll.documentView = board
        boardScroll.hasHorizontalScroller = true
        boardScroll.hasVerticalScroller = true
        boardScroll.drawsBackground = false
        [title, info, mode, fieldPicker, tableScroll, boardScroll].forEach(addSubview)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        guard let vault = app?.vault else { return }
        let items = vault.instances(of: tagName)
        // Show whatever properties the tagged blocks happen to have.
        var fields: [String] = []
        for item in items { for key in item.props.keys.sorted() where !fields.contains(key) { fields.append(key) } }
        fields = Array(fields.prefix(6))
        defer { self.fields = fields; rebuildBoard() }
        let found = vault.tagMentions(tagName)
        var summary = "\(found.tagged) tagged block\(found.tagged == 1 ? "" : "s")"
        if found.linked > 0 { summary += " · \(found.linked) link\(found.linked == 1 ? "" : "s") to [[\(tagName)]]" }
        summary += " · \(found.notes) note\(found.notes == 1 ? "" : "s")"
        info.stringValue = summary + "\nClick a bullet to collapse or expand a note."
        if mentions.string != found.text { mentions.setText(found.text) }
        mode.isHidden = fields.isEmpty          // a table or a board needs fields on the tagged blocks

        table.tableColumns.forEach { table.removeTableColumn($0) }
        for (id, name, width) in [("block", "Block", CGFloat(380))] + fields.map { ($0.lowercased(), $0, CGFloat(150)) } + [("page", "Page", CGFloat(220))] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = name
            column.width = width
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            table.addTableColumn(column)
        }
        rows = items.map { item in
            var values = item.props
            values["block"] = item.text
            values["page"] = item.note.name
            return (values, item)
        }.sorted { $0.item.note.name > $1.item.note.name }
        table.reloadData()
        resizeSubviews(withOldSize: bounds.size)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let w = bounds.width
        title.frame = NSRect(x: 0, y: 0, width: max(0, w - 180), height: 32)
        let ih = info.sizeThatFits(NSSize(width: w, height: 200)).height
        info.frame = NSRect(x: 0, y: 40, width: w, height: ih)
        mode.sizeToFit()
        mode.frame = NSRect(x: 0, y: 40 + ih + 12, width: mode.frame.width, height: 26)
        fieldPicker.frame = NSRect(x: mode.frame.width + 12, y: 40 + ih + 12, width: 180, height: 26)
        let top = 40 + ih + 50
        let content = NSRect(x: 0, y: top, width: w, height: max(60, bounds.height - top))
        tableScroll.frame = content
        boardScroll.frame = content
        mentionScroll.frame = mode.isHidden ? NSRect(x: 0, y: 40 + ih + 12, width: w, height: max(60, bounds.height - 40 - ih - 12)) : content
        sizeMentions()
    }

    private func sizeMentions() {
        let w = mentionScroll.contentSize.width
        mentions.frame = NSRect(x: 0, y: 0, width: w, height: mentions.frame.height)
        mentions.frame = NSRect(x: 0, y: 0, width: w, height: mentions.fittingHeight())
    }

    // MARK: Board

    @objc private func modeChanged() { rebuildBoard() }

    /// One column per value of the chosen field; dragging a card to a column rewrites that field.
    private func rebuildBoard() {
        let chosenMode = fields.isEmpty ? 0 : mode.selectedSegment      // without fields there is only the list of mentions
        let showBoard = chosenMode == 2
        mentionScroll.isHidden = chosenMode != 0
        tableScroll.isHidden = chosenMode != 1
        boardScroll.isHidden = !showBoard
        fieldPicker.isHidden = !showBoard || fields.isEmpty
        let chosen = fieldPicker.titleOfSelectedItem
        fieldPicker.removeAllItems()
        fieldPicker.addItems(withTitles: fields)
        let field = (chosen.flatMap { fields.contains($0) ? $0 : nil })
            ?? fields.first { $0.lowercased() == "status" } ?? fields.first ?? ""
        if !field.isEmpty { fieldPicker.selectItem(withTitle: field) }
        board.subviews.forEach { $0.removeFromSuperview() }
        guard showBoard else { return }
        guard !field.isEmpty else {
            let label = NSTextField(labelWithString: "A board needs a field to group by. Give a tagged block a “name:: value” line.")
            label.font = Theme.small
            label.textColor = Theme.muted
            label.frame = NSRect(x: 0, y: 8, width: 600, height: 20)
            board.addSubview(label)
            board.frame = NSRect(x: 0, y: 0, width: 620, height: 40)
            return
        }
        let key = field.lowercased()
        var order: [String] = []
        for row in rows {
            let v = row.values[key] ?? ""
            if !v.isEmpty && !order.contains(v) { order.append(v) }
        }
        order.append("")       // blocks with no value
        var x: CGFloat = 0
        var tallest: CGFloat = 0
        for value in order {
            let cards = rows.enumerated().filter { ($0.element.values[key] ?? "") == value }
            if value.isEmpty && cards.isEmpty { continue }
            let column = BoardColumn(title: value.isEmpty ? "No \(field)" : value, count: cards.count)
            column.onDrop = { [weak self] index in self?.move(index, to: value, field: field) }
            var y: CGFloat = 40
            for (index, row) in cards {
                let card = BoardCard(index: index, text: row.item.text, note: row.item.note.name)
                card.onOpen = { [weak self] in self?.app?.open(row.item.note.name, revealing: row.item.raw) }
                card.menu = moveMenu(for: index, values: order, field: field)
                card.frame = NSRect(x: 8, y: y, width: 224, height: 64)
                column.addSubview(card)
                y += 72
            }
            column.frame = NSRect(x: x, y: 0, width: 240, height: max(y + 8, 140))
            board.addSubview(column)
            tallest = max(tallest, column.frame.height)
            x += 252
        }
        board.subviews.forEach { $0.frame.size.height = tallest }
        board.frame = NSRect(x: 0, y: 0, width: max(x, 10), height: tallest)
    }

    private func moveMenu(for index: Int, values: [String], field: String) -> NSMenu {
        let menu = NSMenu(title: "Move")
        for value in values {
            let item = menu.addItem(withTitle: "Move to " + (value.isEmpty ? "No \(field)" : value), action: #selector(menuMove(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [String(index), value, field]
        }
        return menu
    }

    @objc private func menuMove(_ sender: NSMenuItem) {
        guard let parts = sender.representedObject as? [String], parts.count == 3, let index = Int(parts[0]) else { return }
        move(index, to: parts[1], field: parts[2])
    }

    private func move(_ index: Int, to value: String, field: String) {
        guard rows.indices.contains(index), (rows[index].values[field.lowercased()] ?? "") != value else { return }
        app?.setField(rows[index].item, key: field, value: value)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let field = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.font = Theme.small
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        let key = tableColumn?.identifier.rawValue ?? ""
        field.stringValue = rows[row].values[key] ?? ""
        field.textColor = key == "page" ? Theme.link : Theme.text
        return field
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = tableView.sortDescriptors.first, let key = d.key else { return }
        rows.sort {
            let a = ($0.values[key] ?? "").lowercased(), b = ($1.values[key] ?? "").lowercased()
            return d.ascending ? a < b : a > b
        }
        tableView.reloadData()
    }

    @objc private func openRow() {
        guard table.clickedRow >= 0, table.clickedRow < rows.count else { return }
        let item = rows[table.clickedRow].item
        app?.open(item.note.name, revealing: item.raw)
    }
}

// MARK: - Board pieces

final class BoardColumn: NSView {
    override var isFlipped: Bool { true }
    var onDrop: ((Int) -> Void)?
    private var highlighted = false { didSet { needsDisplay = true } }

    init(title: String, count: Int) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: "\(title)  \(count)")
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = Theme.muted
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 12, y: 10, width: 216, height: 18)
        addSubview(label)
        registerForDraggedTypes([.string])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        (highlighted ? Theme.link.withAlphaComponent(0.14) : NSColor.labelColor.withAlphaComponent(0.05)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { highlighted = true; return .move }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        guard let text = sender.draggingPasteboard.string(forType: .string), text.hasPrefix("outliner-card:"),
              let index = Int(text.dropFirst(14)) else { return false }
        onDrop?(index)
        return true
    }
}

final class BoardCard: NSView, NSDraggingSource {
    override var isFlipped: Bool { true }
    let index: Int
    var onOpen: (() -> Void)?
    private var down: NSPoint?

    init(index: Int, text: String, note: String) {
        self.index = index
        super.init(frame: .zero)
        let body = NSTextField(wrappingLabelWithString: text)
        body.font = Theme.small
        body.maximumNumberOfLines = 2
        body.lineBreakMode = .byTruncatingTail
        body.frame = NSRect(x: 10, y: 6, width: 204, height: 36)
        let source = NSTextField(labelWithString: note)
        source.font = Theme.named(bold: false, size: 11)
        source.textColor = Theme.link
        source.lineBreakMode = .byTruncatingTail
        source.frame = NSRect(x: 10, y: 44, width: 204, height: 15)
        addSubview(body)
        addSubview(source)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        path.fill()
        Theme.guide.setStroke()
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {
        down = event.locationInWindow
        if event.clickCount == 2 { onOpen?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = down, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
        down = nil
        let item = NSDraggingItem(pasteboardWriter: "outliner-card:\(index)" as NSString)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(rep)
            item.setDraggingFrame(bounds, contents: image)
        }
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .move }
}

// MARK: - Task view

/// Open tasks across the vault, plus the idea, question and reminder markers, newest notes first.
final class TaskView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    override var isFlipped: Bool { true }
    weak var app: AppController?
    private let title = NSTextField(labelWithString: "Tasks")
    private let info = NSTextField(labelWithString: "")
    private let picker = NSSegmentedControl(labels: ["Open", "Ideas", "Questions", "Reminders", "Done"], trackingMode: .selectOne, target: nil, action: nil)
    private let marks = [" ", "i", "?", "*", "x"]
    private let table = NSTableView()
    private let tableScroll = NSScrollView()
    private var rows: [LineHit] = []

    init(app: AppController) {
        self.app = app
        super.init(frame: .zero)
        title.font = Theme.named(bold: true, size: 22)
        info.font = Theme.small
        info.textColor = Theme.muted
        picker.selectedSegment = 0
        picker.target = self
        picker.action = #selector(changed)
        for (id, name, width) in [("tick", "", CGFloat(24)), ("task", "Task", CGFloat(540)), ("note", "Note", CGFloat(260))] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = name
            column.width = width
            if id == "tick" { column.minWidth = width; column.maxWidth = width }
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.target = self
        table.doubleAction = #selector(openRow)
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .lineBorder
        [title, picker, info, tableScroll].forEach(addSubview)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() { reload() }

    func reload() {
        guard let vault = app?.vault else { return }
        rows = vault.tasks(mark: mark, limit: 1500)
        let hint = canTick ? "Tick the box to \(mark == "x" ? "reopen" : "finish") a task. Double-click to open." : "Double-click to open."
        info.stringValue = rows.count == 1500 ? "Showing the 1,500 from the most recently edited notes. " + hint
                                              : "\(rows.count) found. " + hint
        table.tableColumns.first?.isHidden = !canTick
        table.reloadData()
    }

    private var mark: String { marks[max(0, picker.selectedSegment)] }
    /// Only real tasks have a box to tick: ideas, questions and reminders are not finished, they are read.
    private var canTick: Bool { mark == " " || mark == "x" }

    @objc private func ticked(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard rows.indices.contains(row), let app = app else { return }
        if app.setTask(rows[row], done: mark == " ") {
            rows.remove(at: row)
            table.removeRows(at: IndexSet(integer: row), withAnimation: .effectFade)
        } else {
            sender.state = mark == "x" ? .on : .off     // the line is no longer in the note as listed
            app.reindex()
        }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let w = bounds.width
        title.frame = NSRect(x: 0, y: 0, width: 200, height: 32)
        picker.sizeToFit()
        picker.frame = NSRect(x: 0, y: 44, width: picker.frame.width, height: 26)
        info.frame = NSRect(x: picker.frame.width + 14, y: 48, width: max(0, w - picker.frame.width - 14), height: 18)
        tableScroll.frame = NSRect(x: 0, y: 84, width: w, height: max(60, bounds.height - 84))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableColumn?.identifier.rawValue == "tick" {
            let id = NSUserInterfaceItemIdentifier("tick")
            let box = tableView.makeView(withIdentifier: id, owner: nil) as? NSButton ?? {
                let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(ticked(_:)))
                b.identifier = id
                return b
            }()
            box.state = mark == "x" ? .on : .off
            box.toolTip = mark == "x" ? "Reopen this task" : "Mark this task as done"
            return box
        }
        let id = NSUserInterfaceItemIdentifier("cell")
        let field = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.font = Theme.small
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        guard rows.indices.contains(row) else { return field }
        let isNote = tableColumn?.identifier.rawValue == "note"
        field.stringValue = isNote ? rows[row].note.name : rows[row].text
        field.textColor = isNote ? Theme.link : Theme.text
        return field
    }

    @objc private func openRow() {
        guard rows.indices.contains(table.clickedRow) else { return }
        app?.open(rows[table.clickedRow].note.name, revealing: rows[table.clickedRow].raw)
    }
}

extension TaskView: Reloadable {}

// MARK: - Agenda

/// Blocks with a date in a field such as `due::`, in date order, and a calendar to jump to any journal day.
final class AgendaView: NSView, NSTableViewDataSource, NSTableViewDelegate, Reloadable {
    override var isFlipped: Bool { true }
    weak var app: AppController?
    private let title = NSTextField(labelWithString: "Agenda")
    private let info = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "Click a day to open it")
    private let picker = NSSegmentedControl(labels: ["Upcoming", "Overdue", "All"], trackingMode: .selectOne, target: nil, action: nil)
    private let calendar = NSDatePicker()
    private let table = NSTableView()
    private let tableScroll = NSScrollView()
    private var rows: [DatedBlock] = []

    init(app: AppController) {
        self.app = app
        super.init(frame: .zero)
        title.font = Theme.named(bold: true, size: 22)
        for label in [info, hint] {
            label.font = Theme.small
            label.textColor = Theme.muted
        }
        picker.selectedSegment = 0
        picker.target = self
        picker.action = #selector(changed)
        calendar.datePickerStyle = .clockAndCalendar
        calendar.datePickerElements = .yearMonthDay
        calendar.isBordered = false
        calendar.drawsBackground = false
        calendar.dateValue = Date()
        calendar.target = self
        calendar.action = #selector(dayPicked)
        calendar.sizeToFit()
        for (id, name, width) in [("when", "When", CGFloat(230)), ("what", "What", CGFloat(360)), ("field", "Field", CGFloat(90)), ("note", "Note", CGFloat(200))] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = name
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(openRow)
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true
        tableScroll.borderType = .lineBorder
        [title, picker, info, calendar, hint, tableScroll].forEach(addSubview)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() { reload() }

    @objc private func dayPicked() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        app?.openDay(f.string(from: calendar.dateValue))
    }

    func reload() {
        guard let vault = app?.vault else { return }
        let today = isoDay(offset: 0)
        switch picker.selectedSegment {
        case 1: rows = vault.dated.filter { $0.date < today && $0.hit.mark != "x" }.sorted { $0.date > $1.date }
        case 2: rows = vault.dated.sorted { $0.date < $1.date }
        default: rows = vault.dated.filter { $0.date >= today && $0.hit.mark != "x" }.sorted { $0.date < $1.date }
        }
        info.stringValue = "\(rows.count) dated block\(rows.count == 1 ? "" : "s"). Double-click to open."
        table.reloadData()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let w = bounds.width
        let cal = calendar.frame.size
        title.frame = NSRect(x: 0, y: 0, width: 200, height: 32)
        picker.sizeToFit()
        picker.frame = NSRect(x: 0, y: 44, width: picker.frame.width, height: 26)
        info.frame = NSRect(x: 0, y: 80, width: max(0, w - cal.width - 24), height: 18)
        calendar.frame = NSRect(x: max(0, w - cal.width), y: 0, width: cal.width, height: cal.height)
        hint.alignment = .right
        hint.frame = NSRect(x: max(0, w - 240), y: cal.height + 2, width: 240, height: 18)
        let top = max(110, cal.height + 28)
        tableScroll.frame = NSRect(x: 0, y: top, width: w, height: max(60, bounds.height - top))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let field = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.font = Theme.small
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        guard rows.indices.contains(row) else { return field }
        let r = rows[row]
        switch tableColumn?.identifier.rawValue {
        case "when": field.stringValue = friendlyDay(r.date)
        case "field": field.stringValue = r.field
        case "note": field.stringValue = r.hit.note.name
        default: field.stringValue = r.hit.text
        }
        let id2 = tableColumn?.identifier.rawValue
        field.textColor = id2 == "note" ? Theme.link : id2 == "field" ? Theme.muted : Theme.text
        return field
    }

    @objc private func openRow() {
        guard rows.indices.contains(table.clickedRow) else { return }
        app?.open(rows[table.clickedRow].hit.note.name, revealing: rows[table.clickedRow].hit.raw)
    }
}

// MARK: - App

/// The note list. Control+click on a row would otherwise ask for a context menu and do nothing.
final class SidebarOutline: NSOutlineView {
    var onControlClick: ((Int) -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { menuForRow?(row(at: convert(event.locationInWindow, from: nil))) }
    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if event.modifierFlags.contains(.control), row >= 0 { onControlClick?(row); return }
        super.mouseDown(with: event)
    }
}

/// A selected sidebar row: a soft rounded patch instead of the system's strong blue bar.
final class SoftRowView: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}

/// The left sidebar. It is painted in the note's own background colour, with one hairline down its right edge.
final class SidebarView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
    }
    var search: NSView?
    var list: NSView?
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        search?.frame = NSRect(x: 12, y: 12, width: max(0, bounds.width - 24), height: 28)
        list?.frame = NSRect(x: 0, y: 50, width: bounds.width, height: max(0, bounds.height - 50))
    }
}

final class AppController: NSObject, NSApplicationDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    var vault: Vault!
    var window: NSWindow!
    let outline = SidebarOutline()
    let search = NSSearchField()
    var sidebarView: SidebarView!
    let scroll = NSScrollView()
    let doc = FlippedView()
    var pages: [PageView] = []
    var roots: [Node] = []
    var results: [Node]?
    let journalNode = Node(name: "Journals", path: "", isJournal: true)
    var history: [String] = []
    var future: [String] = []
    var current = ""
    var started = false
    var reindexTimer: Timer?
    var tagView: TagView?
    var specialView: NSView?
    let agendaNode = Node(name: "Agenda", path: "agenda:")
    let tasksNode = Node(name: "Tasks", path: "tasks:")
    var journalLimit = 10
    let olderButton = NSButton(title: "Load older days", target: nil, action: nil)
    let todayButton = NSButton(title: "Start today’s note", target: nil, action: nil)
    var split: NSSplitView!
    let sideScroll = NSScrollView()
    let sideDoc = FlippedView()
    var sidePage: PageView?
    let sideClose = NSButton(title: "Close side panel", target: nil, action: nil)
    let pinnedNode = Node(name: "Bookmarks", path: "pinned:")
    var bookmarkPaths = Set<String>()       // vault paths of the notes bookmarked in Obsidian
    var bookmarkStamp: Date?
    let vaultHeader = Node(name: "Vault", path: "header:")       // a section title above the folders, not a row to open
    var settingsWindow: SettingsWindowController?
    var popover: NSPopover?
    var toolbarItems: [String: NSToolbarItem] = [:]
    var allPages: [PageView] { pages + (sidePage.map { [$0] } ?? []) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.migrateFromOutliner()
        guard let root = locateVault() else { NSApp.terminate(nil); return }
        Settings.shared = Settings(root: root)
        Theme.apply(Settings.shared)
        vault = Vault(root: root)
        buildMenu()
        buildWindow()
        roots = vault.scan()
        folderSignature = vault.folderSignature()
        outline.reloadData()
        reindex()
        refreshToolbar()        // the toolbar was built before the scan knew which folders this vault has
        if let name = argument("--open") { open(name) } else { openAtLaunch() }
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.allPages.forEach { $0.checkDisk() }
            self?.checkBookmarks()
        }
        // A snapshot run must not take the keyboard: whatever is being typed elsewhere would land in the test note.
        if argument("--snapshot") == nil || argument("--hold") != nil { NSApp.activate(ignoringOtherApps: true) }
        started = true
        DispatchQueue.main.async { self.relayout() }
        if CommandLine.arguments.contains("--edit-test") { editTest() }
        if let name = argument("--perf") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.perfTest(note: name) } }
        if let value = argument("--move-test") {       // what dragging the first #meeting card to a column does
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if let item = self.vault.instances(of: "meeting").first { self.setField(item, key: "status", value: value) }
            }
        }
        if let name = argument("--newnote-test") {      // creates one blank and one templated note in the scratch vault
            print("templates:", vault.templates.map { $0.name })
            print("blank:", createNote(name: name + " blank", template: nil), "templated:", createNote(name: name, template: vault.templates.first))
        }
        if CommandLine.arguments.contains("--command-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.commandTest() }
        }
        if CommandLine.arguments.contains("--callout-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.calloutTest() }
        }
        if CommandLine.arguments.contains("--structure-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.structureTest() }
        }
        if CommandLine.arguments.contains("--complete-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.completeTest() }
        }
        if let text = argument("--tick-test") {         // what ticking this task's box in the Tasks view does
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let hit = self.vault.tasks(mark: " ", limit: 1500).first { $0.text == text }
                print("ticked:", hit.map { self.setTask($0, done: true) } ?? false)
            }
        }
        if let text = argument("--checkbox-test") {     // what clicking this task's checkbox in the open note does
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                guard let page = self.pages.first else { return }
                let at = (page.text.string as NSString).range(of: "] " + text)
                self.doc.scroll(NSPoint(x: 0, y: 300))
                let before = self.scroll.contentView.bounds.origin.y
                print("toggled:", at.location != NSNotFound && page.text.toggleTask(at: at.location - 1),
                      "scroll before:", before, "after:", self.scroll.contentView.bounds.origin.y)
                page.save()
            }
        }
        if CommandLine.arguments.contains("--fold-refs") {      // what a click on the first bullet of the mentions does
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                if let t = self.tagView?.mentionsText ?? self.pages.first?.refsText { t.setFold(at: 0, folded: nil); print("first note folded:", t.isFolded(at: 0)) }
            }
        }
        if let typed = argument("--propname-test") {    // clicks "Add property", types, and presses Return
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                guard let page = self.pages.first else { return }
                print("offered:", page.propNameTest(typed: typed))
            }
        }
        if let spec = argument("--propvalue-test") {    // "Key=typed": types into that property's value and presses Return
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                let parts = spec.components(separatedBy: "=")
                guard parts.count == 2, let page = self.pages.first else { return }
                print("offered:", page.propTest(key: parts[0], typed: parts[1]))
            }
        }
        if CommandLine.arguments.contains("--format-test") {     // formats words of the opened note the way the bar's buttons do
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                guard let page = self.pages.first else { return }
                let t = page.text
                self.window.makeFirstResponder(t)
                func select(_ word: String) {
                    let r = (t.string as NSString).range(of: word)
                    if r.location != NSNotFound { t.setSelectedRange(r) } else { print("not found:", word) }
                }
                select("parent"); t.formatBold(nil); t.formatItalic(nil)
                select("child"); t.formatStrike(nil)
                select("last"); t.formatHighlight(nil)
                select("heading"); t.formatLink(nil)
                select("Renewal"); t.formatCode(nil); t.formatCode(nil)          // on and off again: no change
                select("a finished"); t.formatCheckbox(nil)                      // done -> no box
                select("task to do"); t.formatCheckbox(nil)                      // to do -> done
                select("Acme"); t.formatCheckbox(nil)                            // a bullet gets a box
                select("last"); t.refreshFormatBar()
                t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0))
                t.insertText("\nplain line", replacementRange: t.selectedRange())
                t.insertNewline(nil)
                t.insertText("after it", replacementRange: t.selectedRange())
                select("last"); t.refreshFormatBar()
                print("bar shown:", FormatBar.shared.isVisible(for: t))
                if let path = self.argument("--snapshot"), let view = FormatBar.shared.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".bar.png"))
                }
                page.save()
            }
        }
        if let key = argument("--propclick-test") {     // clicks the first link or date shown in that property's value
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                print("clicked:", self.pages.first?.propClickTest(key: key) ?? false, "now showing:", self.pages.first?.note.name ?? "")
            }
        }
        if let spec = argument("--bar-test") {          // "Button=line text": selects that whole line as a triple-click does, then clicks the bar's button
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let parts = spec.components(separatedBy: "=")
                guard parts.count == 2, let page = self.pages.first else { return }
                let t = page.text
                self.window.makeFirstResponder(t)
                let s = t.string as NSString
                let r = s.range(of: parts[1])
                guard r.location != NSNotFound else { print("not found"); return }
                t.setSelectedRange(s.lineRange(for: r))
                t.refreshFormatBar()
                print("bar pressed:", FormatBar.shared.press(parts[0]))
                page.save()
            }
        }
        if let line = argument("--click-arrow") {       // a real mouse click on that line's collapse arrow, sent through the window
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                guard let t = self.pages.first?.text, let p = t.arrowPoint(lineContaining: line) else { print("no arrow for:", line); return }
                let start = (t.string as NSString).lineRange(for: (t.string as NSString).range(of: line)).location
                let was = t.isFolded(at: start)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: self.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        // What the window does with a click: find the view under the pointer and hand it the event.
                        let under = self.window.contentView?.superview?.hitTest(p) ?? self.window.contentView?.hitTest(p)
                        if type == .leftMouseDown { under?.mouseDown(with: e) } else { under?.mouseUp(with: e) }
                    }
                }
                print("hit view:", self.window.contentView?.hitTest(p).map { String(describing: type(of: $0)) } ?? "nil", "folded before:", was, "after click:", t.isFolded(at: start))
            }
        }
        if let line = argument("--fold-line") {         // collapses the line that contains this text, as its arrow does
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                guard let t = self.pages.first?.text else { return }
                let r = (t.string as NSString).range(of: line)
                guard r.location != NSNotFound else { print("not found:", line); return }
                let start = (t.string as NSString).lineRange(for: r).location
                t.setFold(at: start, folded: true)
                print("folded:", t.isFolded(at: start))
                self.relayout()
            }
        }
        if let q = argument("--search-test") {          // types into the sidebar search
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.search.stringValue = q
                self.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: self.search))
            }
        }
        if let text = argument("--capture-test") {      // what Quick capture does, without the popover
            print("captured:", capture(text, mark: argument("--mark") ?? " "))
        }
        if let name = argument("--attach-test") { print("attached:", attach(URL(fileURLWithPath: name)) ?? "nothing") }
        if let spec = argument("--rename-test") {       // "Old name=New name" or "Old name=New name@Folder/Path" (@ alone moves to the vault root)
            let sides = spec.components(separatedBy: "=")
            if sides.count == 2, let note = vault.byName[sides[0].lowercased()] {
                let to = sides[1].components(separatedBy: "@")
                let result = relocate(note, name: to[0].isEmpty ? note.name : to[0], folder: to.count > 1 ? to[1] : note.folder)
                print("relocated:", result.error ?? "ok", "files changed:", result.changed)
            }
        }
        if CommandLine.arguments.contains("--paste-picture-test") {     // what pasting a screenshot twice does
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            if let png = rep?.representation(using: .png, properties: [:]) {
                print("pasted:", attachPicture(png, ext: "png") ?? "nothing", attachPicture(png, ext: "png") ?? "nothing")
                pages.first?.save()
            }
        }
        if CommandLine.arguments.contains("--prop-test") {      // add, fill, rename and remove properties on the opened note
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let page = self.pages.first else { return }
                print("added:", page.addProperty("Status"), "again:", page.addProperty("status"))
                page.setProperty("Status", to: "Draft")
                print("renamed:", page.renameProperty("Mood", to: "Energy"))
                page.removeProperty("Ate clean")
            }
        }
        if let name = argument("--side") { DispatchQueue.main.async { self.openSide(name) } }
        if let target = argument("--side-link") {       // what Control+click on a link to this target does
            DispatchQueue.main.async { print("side link:", self.openInSide(target) ? self.sidePage?.note.name ?? "" : "not a note") }
        }
        if let typed = argument("--side-edit-test") {   // types into both panes, the side panel first
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.sideEditTest(typed) }
        }
        if let name = argument("--pin-test") { Settings.shared.pinned = [name]; rescan() }
        if let name = argument("--bookmark-test") {     // what the Bookmark button does for this note
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard let note = self.vault.byName[name.lowercased()] else { print("bookmark: no such note"); return }
                print("bookmark written:", self.toggleBookmark(note), "now:", self.pinnedNode.children.map { $0.name })
            }
        }
        if CommandLine.arguments.contains("--fold-all") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.collapseAll() } }
        if let which = argument("--popover") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { which == "calendar" ? self.showCalendar(nil) : self.showCapture(nil) } }
        if let tab = argument("--settings") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.showSettings(tab: Int(tab) ?? 0) } }
        if let path = argument("--snapshot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.snapshot(to: path) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { allPages.forEach { $0.save() } }
    func applicationDidResignActive(_ notification: Notification) { allPages.forEach { $0.save() } }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard started else { return }
        // Coming back to the app: walk the vault again only if a folder changed. Edits inside notes are picked up
        // by the index, which re-reads just the files that changed.
        if vault.folderSignature() == folderSignature { reindex() } else { rescan() }
    }

    func argument(_ flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    func locateVault() -> URL? {
        let fm = FileManager.default
        if let path = argument("--vault") { return URL(fileURLWithPath: path) }
        if let saved = UserDefaults.standard.string(forKey: "vault"), fm.fileExists(atPath: saved + "/.obsidian") {
            return URL(fileURLWithPath: saved)
        }
        var u = Bundle.main.bundleURL
        for _ in 0..<8 {
            u = u.deletingLastPathComponent()
            if fm.fileExists(atPath: u.appendingPathComponent(".obsidian").path) { return u }
        }
        let panel = NSOpenPanel()
        panel.message = "Choose your Obsidian vault folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        UserDefaults.standard.set(url.path, forKey: "vault")
        return url
    }

    // MARK: Window

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .unifiedTitleAndToolbar], backing: .buffered, defer: false)
        window.title = "Lapa"
        window.center()
        window.setFrameAutosaveName("LapaMain")

        split = NSSplitView(frame: window.contentView!.bounds)
        split.isVertical = true
        split.dividerStyle = .thin
        split.autoresizingMask = [.width, .height]

        let side = SidebarView(frame: NSRect(x: 0, y: 0, width: 260, height: 800))
        sidebarView = side
        search.placeholderString = "Search notes"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 26
        outline.style = .inset
        outline.floatsGroupRows = false
        outline.intercellSpacing = NSSize(width: 0, height: 2)
        search.focusRingType = .none
        outline.backgroundColor = .clear
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(rowClicked)
        outline.onControlClick = { [weak self] row in self?.activate(row: row, side: true) }
        outline.menuForRow = { [weak self] row in self?.sidebarMenu(row: row) }
        let listScroll = NSScrollView()
        listScroll.documentView = outline
        listScroll.hasVerticalScroller = true
        listScroll.drawsBackground = false
        side.search = search
        side.list = listScroll
        side.addSubview(search)
        side.addSubview(listScroll)

        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.background
        scroll.documentView = doc
        sideScroll.hasVerticalScroller = true
        sideScroll.drawsBackground = true
        sideScroll.backgroundColor = Theme.background
        sideScroll.documentView = sideDoc
        sideScroll.isHidden = true
        sideClose.bezelStyle = .rounded
        sideClose.controlSize = .small
        sideClose.target = self
        sideClose.action = #selector(closeSide)
        sideClose.sizeToFit()
        sideDoc.addSubview(sideClose)
        sideScroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewResized), name: NSView.frameDidChangeNotification,
                                               object: sideScroll.contentView)
        for (button, action) in [(olderButton, #selector(loadOlder)), (todayButton, #selector(startToday))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.isHidden = true
            button.sizeToFit()
            doc.addSubview(button)
        }
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewResized), name: NSView.frameDidChangeNotification,
                                               object: scroll.contentView)
        split.addArrangedSubview(side)
        split.addArrangedSubview(scroll)
        split.addArrangedSubview(sideScroll)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 2)     // the side panel keeps its width before the note does
        sideScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        side.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        side.widthAnchor.constraint(lessThanOrEqualToConstant: 420).isActive = true
        let preferred = side.widthAnchor.constraint(equalToConstant: 260)
        preferred.priority = .defaultLow
        preferred.isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        window.contentView!.addSubview(split)
        buildToolbar()
        window.makeKeyAndOrderFront(nil)
        split.setPosition(260, ofDividerAt: 0)
        side.resizeSubviews(withOldSize: side.bounds.size)
        if Settings.shared.isOn("sidebarHidden") { side.isHidden = true; split.adjustSubviews() }
    }

    func buildMenu() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [(String, Selector, String, NSEvent.ModifierFlags)]) {
            let item = NSMenuItem()
            let sub = NSMenu(title: title)
            for (name, action, key, flags) in items {
                let mi = sub.addItem(withTitle: name, action: action, keyEquivalent: key)
                mi.keyEquivalentModifierMask = flags
            }
            item.submenu = sub
            main.addItem(item)
        }
        menu("Lapa", [("Settings…", #selector(openSettings), ",", [.command, .option]),
                      ("Hide Lapa", #selector(NSApplication.hide(_:)), "h", .command),
                          ("Quit Lapa", #selector(NSApplication.terminate(_:)), "q", .command)])
        menu("Edit", [("Undo", Selector(("undo:")), "z", .command),
                      ("Redo", Selector(("redo:")), "z", [.command, .shift]),
                      ("Cut", #selector(NSText.cut(_:)), "x", .command),
                      ("Copy", #selector(NSText.copy(_:)), "c", .command),
                      ("Paste", #selector(NSText.paste(_:)), "v", .command),
                      ("Select All", #selector(NSText.selectAll(_:)), "a", .command),
                      ("Copy Block Reference", #selector(OutlineTextView.copyBlockReference(_:)), "c", [.command, .shift]),
                      ("Copy Block Embed", #selector(OutlineTextView.copyBlockEmbed(_:)), "e", [.command, .shift])])
        menu("Format", [("Bold", #selector(OutlineTextView.formatBold(_:)), "b", .command),
                        ("Italic", #selector(OutlineTextView.formatItalic(_:)), "i", .command),
                        ("Strikethrough", #selector(OutlineTextView.formatStrike(_:)), "x", [.command, .shift]),
                        ("Highlight", #selector(OutlineTextView.formatHighlight(_:)), "h", [.command, .shift]),
                        ("Code", #selector(OutlineTextView.formatCode(_:)), "e", .command),
                        ("Link to a Note", #selector(OutlineTextView.formatLink(_:)), "k", .command),
                        ("Checkbox", #selector(OutlineTextView.formatCheckbox(_:)), "\r", .command)])
        func arrow(_ key: Int) -> String { String(UnicodeScalar(UInt16(key)).map(Character.init) ?? " ") }
        menu("Block", [("Zoom In", #selector(OutlineTextView.zoomIntoBlock(_:)), ".", .command),
                       ("Zoom Out", #selector(OutlineTextView.zoomOutOfBlock(_:)), ",", .command),
                       ("Collapse", #selector(OutlineTextView.collapseBlock(_:)), arrow(NSLeftArrowFunctionKey), [.command, .option]),
                       ("Expand", #selector(OutlineTextView.expandBlock(_:)), arrow(NSRightArrowFunctionKey), [.command, .option]),
                       ("Move Up", #selector(OutlineTextView.moveBlockUp(_:)), arrow(NSUpArrowFunctionKey), [.command, .control]),
                       ("Move Down", #selector(OutlineTextView.moveBlockDown(_:)), arrow(NSDownArrowFunctionKey), [.command, .control])])
        menu("File", [("New Note…", #selector(newNoteCommand), "n", .command),
                      ("Quick Capture…", #selector(showCapture(_:)), "n", [.command, .option]),
                      ("Attach File…", #selector(attachCommand), "", []),
                      ("Rename or Move Note…", #selector(renameCommand), "r", [.command, .shift])])
        menu("View", [("Show or Hide Sidebar", #selector(toggleSidebar), "s", [.command, .control]),
                      ("Bigger Text", #selector(biggerText), "=", .command),
                      ("Smaller Text", #selector(smallerText), "-", .command),
                      ("Collapse All", #selector(collapseAll), "", []),
                      ("Expand All", #selector(expandAll), "", []),
                      ("Show or Hide Properties", #selector(toggleProps), "", []),
                      ("Side Panel", #selector(toggleSide), "s", [.command, .option]),
                      ("Add or Remove Bookmark", #selector(togglePin), "", [])])
        menu("Go", [("Today", #selector(openToday), "j", [.command, .shift]),
                    ("Random Note", #selector(openRandom), "", []),
                    ("Open in Obsidian", #selector(openInObsidian), "", []),
                    ("Journals", #selector(openJournal), "j", .command),
                    ("Tasks", #selector(openTasks), "t", .command),
                    ("Agenda", #selector(openAgenda), "d", .command),
                    ("Search Notes", #selector(focusSearch), "o", .command),
                    ("Back", #selector(goBack), "[", .command),
                    ("Forward", #selector(goForward), "]", .command)])
        NSApp.mainMenu = main
    }

    @objc func viewResized() { relayout() }

    func relayout() {
        layoutSide()
        let w = scroll.contentSize.width
        if let tv: NSView = tagView ?? specialView {
            let size = scroll.contentSize
            doc.frame = NSRect(origin: .zero, size: size)
            tv.frame = NSRect(x: 32, y: 36, width: max(200, size.width - 64), height: max(200, size.height - 60))
            return
        }
        let column = max(240, min(Theme.column, w - 80))
        let x = max(24, (w - column) / 2)
        var y: CGFloat = 44
        if !todayButton.isHidden {
            todayButton.frame = NSRect(x: x + 4, y: y, width: todayButton.frame.width, height: 28)
            y += 56
        }
        for page in pages {
            let h = page.layout(width: column)
            page.frame = NSRect(x: x, y: y, width: column, height: h)
            y += h + 56
        }
        if !olderButton.isHidden {
            olderButton.frame = NSRect(x: x + 4, y: y, width: olderButton.frame.width, height: 28)
            y += 40
        }
        doc.frame = NSRect(x: 0, y: 0, width: w, height: max(y + 80, scroll.contentSize.height))
    }

    @objc func openTasks() { open("tasks:") }
    @objc func openAgenda() { open("agenda:") }

    /// Full-pane views that are not notes: tasks, agenda.
    func showSpecial(_ key: String, title: String, record: Bool, make: () -> NSView) {
        if record && current != key { history.append(current); future = [] }
        current = key
        pages.forEach { $0.save(); $0.removeFromSuperview() }
        pages = []
        tagView?.removeFromSuperview()
        tagView = nil
        specialView?.removeFromSuperview()
        olderButton.isHidden = true
        todayButton.isHidden = true
        let view = make()
        specialView = view
        doc.addSubview(view)
        window.title = title
        window.subtitle = ""
        relayout()
        doc.scroll(.zero)
    }

    // MARK: Rename and move

    /// Renames a note, moves it to another folder, or both, and rewrites every link to it across the vault.
    /// `folder` is a path inside the vault ("" is the vault root). Returns what went wrong, or how many other files changed.
    func relocate(_ note: Note, name typed: String, folder: String) -> (error: String?, changed: Int) {
        guard let name = cleanNoteName(typed) else { return ("That name cannot be used for a note. Leave out / \\ : # ^ [ ] and |.", 0) }
        let fm = FileManager.default
        let folder = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let dir = folder.isEmpty ? vault.root : vault.root.appendingPathComponent(folder)
        let dest = dir.appendingPathComponent(name + ".md")
        let from = note.url
        if dest.standardizedFileURL.path == from.standardizedFileURL.path { return (nil, 0) }
        let caseOnly = dest.standardizedFileURL.path.lowercased() == from.standardizedFileURL.path.lowercased()
        if !caseOnly, fm.fileExists(atPath: dest.path) { return ("“\(folder.isEmpty ? name : folder + "/" + name)” already exists.", 0) }
        if name.lowercased() != note.name.lowercased(), let other = vault.byName[name.lowercased()], other !== note {
            return ("Another note is already called “\(name)” (in \(other.folder.isEmpty ? "the vault root" : other.folder)). Links by name could not tell them apart.", 0)
        }
        allPages.forEach { $0.save() }
        let bare = vault.byName[note.name.lowercased()] === note
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.moveItem(at: from, to: dest)
        } catch {
            return (error.localizedDescription, 0)
        }
        // Every other note, the moved note itself (it may link to itself), and base files.
        var changed = 0
        var failed: [String] = []
        let files = vault.notes.map { $0 === note ? dest : $0.url } + vault.bases.map { $0.url }
        for url in files {
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8), text.contains("[[") || url.pathExtension == "base" else { continue }
            var new = retargetLinks(in: text, oldName: note.name, oldFolder: note.folder, newName: name, newFolder: folder, bare: bare)
            if url.pathExtension == "base", bare, name != note.name {
                for quote in ["\"", "'"] { new = new.replacingOccurrences(of: "link(\(quote)\(note.name)\(quote))", with: "link(\(quote)\(name)\(quote))") }
            }
            guard new != text else { continue }
            do { try Data(new.utf8).write(to: url, options: .atomic); changed += 1 } catch { failed.append(url.lastPathComponent) }
        }
        // What the app remembers about the note follows it.
        let s = Settings.shared
        if s.pinned.contains(note.name) { s.pinned = s.pinned.map { $0 == note.name ? name : $0 } }
        if let url = bookmarksURL, let text = try? String(contentsOf: url, encoding: .utf8),
           let new = renameBookmark(text, from: vaultPath(from), to: vaultPath(dest)) {
            try? Data(new.utf8).write(to: url, options: .atomic)
        }
        if let folds = UserDefaults.standard.stringArray(forKey: "folds:" + from.path) {
            UserDefaults.standard.set(folds, forKey: "folds:" + dest.path)
            UserDefaults.standard.removeObject(forKey: "folds:" + from.path)
        }
        history = history.map { $0 == note.name ? name : $0 }
        future = future.map { $0 == note.name ? name : $0 }
        let wasCurrent = current == note.name
        let sideName = sidePage.map { $0.note.name == note.name ? name : $0.note.name }
        pages.forEach { $0.removeFromSuperview() }      // already saved; they are rebuilt from the files as they are now
        pages = []
        sidePage?.removeFromSuperview()
        sidePage = nil
        rescan()
        if wasCurrent { current = name }
        open(current, record: false)
        if let side = sideName { openSide(side) }
        if !failed.isEmpty { return ("The note was moved, but these files could not be updated: " + failed.joined(separator: ", "), changed) }
        return (nil, changed)
    }

    @objc func renameCommand() {
        guard let note = currentNote else { NSSound.beep(); return }
        askRelocate(note)
    }

    /// The dialog for renaming or moving a note. All the work is in `relocate`.
    func askRelocate(_ note: Note) {
        let alert = NSAlert()
        alert.messageText = "Rename or move “\(note.name)”"
        alert.informativeText = "Links to this note in other notes are updated to match."
        let field = NSTextField(string: note.name)
        let popup = NSPopUpButton()
        let folders = [""] + Settings.shared.folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for f in folders { popup.addItem(withTitle: f.isEmpty ? "Vault root" : f) }
        popup.selectItem(at: folders.firstIndex(of: note.folder) ?? 0)
        let stack = NSStackView(views: [field, popup])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 340, height: 60)
        field.widthAnchor.constraint(equalToConstant: 340).isActive = true
        popup.widthAnchor.constraint(equalToConstant: 340).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let result = relocate(note, name: field.stringValue, folder: folders[max(0, popup.indexOfSelectedItem)])
        if let problem = result.error {
            let failed = NSAlert()
            failed.messageText = "Could not rename or move the note"
            failed.informativeText = problem
            failed.runModal()
        }
    }

    /// The right-click menu of a sidebar row.
    func sidebarMenu(row: Int) -> NSMenu? {
        guard row >= 0, let n = outline.item(atRow: row) as? Node, let note = n.note else { return nil }
        let menu = NSMenu()
        let side = menu.addItem(withTitle: "Open in Side Panel", action: #selector(sidebarOpenSide(_:)), keyEquivalent: "")
        let rename = menu.addItem(withTitle: "Rename or Move…", action: #selector(sidebarRename(_:)), keyEquivalent: "")
        for item in [side, rename] { item.target = self; item.representedObject = note }
        return menu
    }

    @objc func sidebarOpenSide(_ sender: NSMenuItem) { if let note = sender.representedObject as? Note { openSide(note.name) } }
    @objc func sidebarRename(_ sender: NSMenuItem) { if let note = sender.representedObject as? Note { askRelocate(note) } }

    /// Opens a base by its path in the vault, with an optional `#View name`.
    func showBase(_ spec: String, record: Bool) {
        let parts = spec.components(separatedBy: "#")
        guard let hit = vault.base(parts[0]) else { NSSound.beep(); return }
        let view = parts.count > 1 ? parts[1] : nil
        showSpecial("base:" + spec, title: hit.name, record: record) { BaseView(app: self, url: hit.url, view: view) }
    }

    func showTag(_ tag: String, record: Bool) {
        let key = "tag:" + tag
        if record && current != key { history.append(current); future = [] }
        current = key
        pages.forEach { $0.save(); $0.removeFromSuperview() }
        pages = []
        specialView?.removeFromSuperview()
        specialView = nil
        tagView?.removeFromSuperview()
        olderButton.isHidden = true
        todayButton.isHidden = true
        let view = TagView(tag: tag, app: self)
        tagView = view
        doc.addSubview(view)
        window.title = "#" + tag
        window.subtitle = ""
        relayout()
        doc.scroll(.zero)
    }

    func open(_ name: String, revealing raw: String) {
        if sideClick, openInSide(name) {
            DispatchQueue.main.async { [weak self] in self?.sidePage?.text.reveal(text: raw) }
            return
        }
        open(name, record: true)
        DispatchQueue.main.async { [weak self] in self?.pages.first?.text.reveal(text: raw) }
    }

    func show(_ notes: [Note], journal: Bool) {
        tagView?.removeFromSuperview()
        tagView = nil
        specialView?.removeFromSuperview()
        specialView = nil
        olderButton.isHidden = !journal || vault.dailyNotes(limit: journalLimit + 1).count <= journalLimit
        todayButton.isHidden = !journal || vault.dailyFolder == nil || vault.byName[AppController.today()] != nil
        pages.forEach { $0.save(); $0.removeFromSuperview() }
        // The journal shows its newest days at once and adds the older ones right after, one per turn of the
        // run loop, so opening it never waits for ten notes to be laid out.
        showGeneration += 1
        let generation = showGeneration
        let now = journal ? Array(notes.prefix(3)) : notes
        let later = Array(notes.dropFirst(now.count))
        pages = now.map { PageView(note: $0, app: self, journal: journal) }
        if journal { pages.first?.showsOnThisDay = true }
        pages.forEach { doc.addSubview($0); $0.loadReferences() }
        relayout()
        doc.scroll(.zero)
        if !journal, let first = pages.first { window.makeFirstResponder(first.text) }
        func add(_ i: Int) {
            guard generation == showGeneration, current.isEmpty, tagView == nil, specialView == nil, i < later.count else { return }
            let page = PageView(note: later[i], app: self, journal: true)
            pages.append(page)
            doc.addSubview(page)
            page.loadReferences()
            relayout()
            DispatchQueue.main.async { add(i + 1) }
        }
        if !later.isEmpty { DispatchQueue.main.async { add(0) } }
    }
    private var showGeneration = 0

    // MARK: Navigation

    func open(_ target: String) {
        if sideClick, openInSide(target) { return }
        open(target, record: true)
    }

    /// Control+click or Shift+click opens a note in the side panel instead of the main pane.
    var sideClick: Bool {
        guard let e = NSApp.currentEvent, e.type == .leftMouseDown || e.type == .leftMouseUp else { return false }
        return !e.modifierFlags.intersection([.control, .shift]).isEmpty
    }

    /// Opens a link's note in the side panel, at the linked block if it names one. False when the target is not an existing note.
    @discardableResult func openInSide(_ target: String) -> Bool {
        guard let t = sidePanelTarget(target), vault.byName[t.name.lowercased()] != nil else { return false }
        openSide(t.name)
        if let id = t.blockId {
            DispatchQueue.main.async { [weak self] in self?.sidePage?.text.reveal(blockId: id) }
        }
        return true
    }

    func open(_ target: String, record: Bool) {
        if target.hasPrefix("http://") || target.hasPrefix("https://") {
            if let url = URL(string: target) { NSWorkspace.shared.open(url) }
            return
        }
        if target.hasPrefix("refs:") { showReferences(String(target.dropFirst(5))); return }
        if target == "tasks:" { showSpecial(target, title: "Tasks", record: record) { TaskView(app: self) }; return }
        if target == "agenda:" { showSpecial(target, title: "Agenda", record: record) { AgendaView(app: self) }; return }
        if target.hasPrefix("tag:") { showTag(String(target.dropFirst(4)).lowercased(), record: record); return }
        if target.hasPrefix("base:") { showBase(String(target.dropFirst(5)), record: record); return }
        if let link = baseLinkParts(target), let hit = vault.base(link.name) {      // [[Name.base#View]]
            showBase(hit.path + (link.view.map { "#" + $0 } ?? ""), record: record)
            return
        }
        if target.isEmpty { showJournal(record: record); return }
        let blockId = target.range(of: "#^").map { String(target[$0.upperBound...]) }
        let name = linkTarget(target).isEmpty ? current : linkTarget(target)
        guard let note = vault.byName[name.lowercased()] else {
            offerCreate(name)
            return
        }
        defer {
            if let id = blockId {
                DispatchQueue.main.async { [weak self] in self?.pages.first?.text.reveal(blockId: id) }
            }
        }
        if record && current != note.name { history.append(current); future = [] }
        current = note.name
        if CommandLine.arguments.firstIndex(of: "--vault") == nil { Settings.shared.set("lastNote", note.name) }
        window.title = note.name
        window.subtitle = ""
        show([note], journal: false)
    }

    @objc func openJournal() { showJournal(record: true) }

    func showJournal(record: Bool) {
        if record && !current.isEmpty { history.append(current); future = [] }
        current = ""
        window.title = "Journals"
        window.subtitle = ""
        show(vault.dailyNotes(limit: journalLimit), journal: true)
    }

    static func today() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    @objc func loadOlder() {
        let position = scroll.contentView.bounds.origin
        journalLimit += 10
        showJournal(record: false)
        doc.scroll(position)
    }

    /// Creates a daily note as an exact copy of the daily template, or empty when there is none. Never overwrites one.
    func createDaily(_ day: String) -> Bool {
        guard let folder = vault.dailyFolder else { return false }
        let url = folder.appendingPathComponent(day + ".md")
        do {
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if let template = vault.dailyTemplate { try FileManager.default.copyItem(at: template, to: url) }
                else { try Data("- ".utf8).write(to: url, options: .atomic) }
            }
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
        rescan()
        return true
    }

    @objc func startToday() {
        if createDaily(AppController.today()) { showJournal(record: false) }
    }

    /// Opens the journal for a day picked in the calendar, offering to create it from the template.
    func openDay(_ day: String) {
        if vault.byName[day.lowercased()] != nil { open(day); return }
        guard vault.dailyFolder != nil else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = "No daily note for \(friendlyDay(day))"
        alert.informativeText = vault.dailyTemplate == nil ? "Create it?" : "Create it from your daily template?"
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn, createDaily(day) { open(day) }
    }

    /// Where a new note is filed: the template's own folder if it has one, else the new notes folder.
    func destination(template: Note?) -> (name: String, url: URL) {
        let path = Settings.shared.folder(forTemplate: template?.name).path
        return (path.isEmpty ? "the vault root" : path, path.isEmpty ? vault.root : vault.root.appendingPathComponent(path))
    }

    /// Writes a new note, from a template or the blank default. Never overwrites an existing file.
    func createNote(name: String, template: Note?) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:")) == nil else { NSSound.beep(); return false }
        if vault.byName[clean.lowercased()] != nil { return true }
        let folder = destination(template: template).url
        let url = folder.appendingPathComponent(clean + ".md")
        do {
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(vault.newNoteText(name: clean, template: template).utf8).write(to: url, options: .atomic)
                linkFromToday(clean)
            }
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
        rescan()
        return true
    }

    /// Adds "- [[name]]" under the "Todays notes" heading of today's daily note, when that note and heading exist.
    func linkFromToday(_ name: String) {
        guard Settings.shared.isOn("linkDaily"), let today = vault.byName[AppController.today()], today.name != name else { return }
        allPages.filter { $0.note === today }.forEach { $0.save() }
        guard let text = try? String(contentsOf: today.url, encoding: .utf8), !text.contains("[[\(name)]]"),
              let changed = insertUnderHeading(text, headings: ["Todays notes", "Today's notes"], line: "- [[\(name)]]", appendIfMissing: false) else { return }
        try? Data(changed.utf8).write(to: today.url, options: .atomic)
    }

    @objc func newNoteCommand() { offerCreate("") }

    /// The New Note dialog: also shown when a link points at a note that does not exist yet.
    func offerCreate(_ name: String, template preselected: Note? = nil) {
        let templates = vault.templates.sorted { $0.name < $1.name }
        let alert = NSAlert()
        alert.messageText = name.isEmpty ? "New note" : "Create “\(name)”?"
        let start = name.isEmpty && Settings.shared.isOn("datePrefix") ? AppController.today() + " " : name
        let field = NSTextField(string: start)
        field.placeholderString = "Note name"
        let popup = NSPopUpButton()
        popup.addItems(withTitles: ["Blank note"] + templates.map { $0.name })
        if let p = preselected, let i = templates.firstIndex(where: { $0 === p }) { popup.selectItem(at: i + 1) }
        func chosen() -> Note? { popup.indexOfSelectedItem > 0 ? templates[popup.indexOfSelectedItem - 1] : nil }
        let refresh = ClosureTarget { [weak self] in
            guard let self = self else { return }
            alert.informativeText = "It will be created in “\(self.destination(template: chosen()).name)”."
        }
        popup.target = refresh
        popup.action = #selector(ClosureTarget.fire)
        refresh.fire()
        let stack = NSStackView(views: [field, popup])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 62)
        field.widthAnchor.constraint(equalToConstant: 320).isActive = true
        popup.widthAnchor.constraint(equalToConstant: 320).isActive = true
        popup.isHidden = templates.isEmpty
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        DispatchQueue.main.async { field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0) }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let final = field.stringValue.trimmingCharacters(in: .whitespaces)
        if createNote(name: final, template: chosen()) { open(final, record: true) }
    }

    @objc func goBack() {
        guard let previous = history.popLast() else { return }
        future.append(current)
        open(previous, record: false)
    }

    @objc func goForward() {
        guard let next = future.popLast() else { return }
        history.append(current)
        open(next, record: false)
    }

    @objc func focusSearch() {
        if sidebarView.isHidden { toggleSidebar() }
        window.makeFirstResponder(search)
    }

    /// Shows or hides the left sidebar. The choice is remembered.
    @objc func toggleSidebar() {
        let hide = !sidebarView.isHidden
        if hide, let r = window.firstResponder as? NSView, r.isDescendant(of: sidebarView) { window.makeFirstResponder(pages.first?.text) }
        sidebarView.isHidden = hide
        Settings.shared.set("sidebarHidden", hide ? "1" : "0")
        split.adjustSubviews()
        if !hide { split.setPosition(260, ofDividerAt: 0) }
        relayout()
        DispatchQueue.main.async { self.relayout() }
    }

    var folderSignature: [Date] = []

    func rescan() {
        defer { folderSignature = vault.folderSignature() }
        var expanded = Set<String>()
        for row in 0..<outline.numberOfRows {
            if let n = outline.item(atRow: row) as? Node, outline.isItemExpanded(n) { expanded.insert(n.path) }
        }
        roots = vault.scan()
        loadBookmarks()
        outline.reloadData()
        func restore(_ nodes: [Node]) {
            for n in nodes where n.note == nil && expanded.contains(n.path) {
                outline.expandItem(n)
                restore(n.children)
            }
        }
        if results == nil { restore(roots) }
        if results == nil && !pinnedNode.children.isEmpty { outline.expandItem(pinnedNode) }
        refreshToolbar()
        reindex()
    }

    func reindex() {
        vault.buildBacklinks { [weak self] changed in
            guard changed else { return }       // nothing in the vault changed, so nothing on screen needs redoing
            self?.allPages.forEach { $0.loadReferences(); $0.text.refreshRefs() }
            self?.tagView?.reload()
            (self?.specialView as? Reloadable)?.reload()
            self?.relayout()
        }
    }

    /// Ticks or unticks one task in its note, from a list outside the note. Changes that one character only.
    @discardableResult
    func setTask(_ hit: LineHit, done: Bool) -> Bool {
        allPages.filter { $0.note.url == hit.note.url }.forEach { $0.save() }
        guard let now = try? String(contentsOf: hit.note.url, encoding: .utf8) else { return false }
        let front = splitFront(now)
        guard let body = setTaskMark(front.body, raw: hit.raw, mark: done ? "x" : " ") else { return false }
        let changed = front.front + body
        do { try Data(changed.utf8).write(to: hit.note.url, options: .atomic) } catch { NSAlert(error: error).runModal(); return false }
        allPages.forEach { $0.checkDisk() }
        scheduleReindex()
        return true
    }

    /// Reference counts and linked references catch up a few seconds after a save.
    func scheduleReindex() {
        reindexTimer?.invalidate()
        reindexTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.reindex() }
    }

    /// Blocks matching what was typed after `((`. Choosing one gives it an id if it has none.
    func blockCompletions(_ query: String) -> [Completion] {
        vault.search(query, itemsOnly: true, limit: 8).map { hit in
            Completion(title: hit.text.count > 46 ? String(hit.text.prefix(45)) + "…" : hit.text, detail: hit.note.name, insert: "",
                       action: { [weak self] in self?.blockLink(hit) })
        }
    }

    func blockLink(_ hit: LineHit) -> String? {
        var id: String?
        if let page = pages.first(where: { $0.note === hit.note }) {
            id = page.text.ensureBlockId(lineReading: hit.raw)      // open here: edit it in the editor
        } else if let text = try? String(contentsOf: hit.note.url, encoding: .utf8),
                  let result = ensureBlockId(in: text, raw: hit.raw) {
            if result.text != text {
                do { try Data(result.text.utf8).write(to: hit.note.url, options: .atomic) } catch { return nil }
                scheduleReindex()
            }
            id = result.id
        }
        return id.map { "[[\(hit.note.name)#^\($0)]]" }
    }

    /// Writes a field on a block (used by the board when a card changes column).
    func setField(_ item: TagInstance, key: String, value: String) {
        allPages.forEach { $0.save() }
        guard let text = try? String(contentsOf: item.note.url, encoding: .utf8),
              let changed = setBlockField(in: text, raw: item.raw, key: key, value: value), changed != text else { NSSound.beep(); return }
        do { try Data(changed.utf8).write(to: item.note.url, options: .atomic) } catch { NSAlert(error: error).runModal(); return }
        reindex()
    }

    func showReferences(_ key: String) {
        let parts = key.components(separatedBy: "#^")
        guard parts.count == 2, let sources = vault.blockRefs[Vault.blockKey(parts[0], parts[1])], !sources.isEmpty else { return }
        let menu = NSMenu(title: "References")
        menu.addItem(withTitle: "Referenced in", action: nil, keyEquivalent: "")
        for note in sources.sorted(by: { $0.name > $1.name }).prefix(30) {
            let item = menu.addItem(withTitle: note.name, action: #selector(openFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = note.name
        }
        menu.popUp(positioning: nil, at: window.mouseLocationOutsideOfEventStream, in: window.contentView)
    }

    @objc func openFromMenu(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { open(name) }
    }

    // MARK: Bookmarks

    /// Obsidian's bookmarks file. Nil when the vault has no `.obsidian` folder; bookmarks then stay in this app's settings.
    var bookmarksURL: URL? {
        let dir = vault.root.appendingPathComponent(".obsidian")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return dir.appendingPathComponent("bookmarks.json")
    }

    func vaultPath(_ url: URL) -> String {
        let root = vault.root.standardizedFileURL.path, path = url.standardizedFileURL.path
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }

    func isBookmarked(_ note: Note) -> Bool {
        bookmarkPaths.contains(vaultPath(note.url)) || Settings.shared.pinned.contains(note.name)
    }

    /// Rebuilds the sidebar's Bookmarks group: Obsidian's bookmarked notes, then notes pinned here before bookmarks were shared.
    func loadBookmarks() {
        let text = bookmarksURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        bookmarkStamp = bookmarksURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        var byPath: [String: Note] = [:]
        for n in vault.notes { byPath[vaultPath(n.url)] = n }
        var nodes: [Node] = []
        bookmarkPaths = []
        for b in text.map(bookmarkedNotes) ?? [] {
            guard let note = byPath[b.path] else { continue }
            bookmarkPaths.insert(b.path)
            nodes.append(Node(name: b.title.isEmpty ? note.name : b.title, path: "pinned:" + b.path, note: note))
        }
        for name in Settings.shared.pinned {
            guard let note = vault.byName[name.lowercased()], !bookmarkPaths.contains(vaultPath(note.url)) else { continue }
            nodes.append(Node(name: note.name, path: "pinned:" + note.name, note: note))
        }
        pinnedNode.children = nodes
    }

    /// Picks up a bookmark added or removed in Obsidian while this app is open.
    func checkBookmarks() {
        let stamp = bookmarksURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        guard stamp != bookmarkStamp else { return }
        loadBookmarks()
        guard results == nil else { return }
        outline.reloadData()
        if !pinnedNode.children.isEmpty { outline.expandItem(pinnedNode) }
        refreshToolbar()
    }

    /// Bookmarks the note or removes its bookmark. Returns false when Obsidian's file could not be read or written.
    @discardableResult
    func toggleBookmark(_ note: Note) -> Bool {
        let s = Settings.shared
        let wasPinnedHere = s.pinned.contains(note.name)
        if wasPinnedHere { s.pinned = s.pinned.filter { $0 != note.name } }
        defer {
            loadBookmarks()
            outline.reloadData()
            if !pinnedNode.children.isEmpty { outline.expandItem(pinnedNode) }
            refreshToolbar()
        }
        guard let url = bookmarksURL else {
            if !wasPinnedHere { s.pinned = s.pinned + [note.name] }
            return true
        }
        let path = vaultPath(note.url)
        if wasPinnedHere && !bookmarkPaths.contains(path) { return true }     // it was only pinned here, and now is not
        let old = try? String(contentsOf: url, encoding: .utf8)
        if old == nil, FileManager.default.fileExists(atPath: url.path) { return false }
        guard let new = Lapa.toggleBookmark(old, path: path, ctime: Int(Date().timeIntervalSince1970 * 1000)) else { return false }
        do { try Data(new.utf8).write(to: url, options: .atomic) } catch { return false }
        return true
    }

    // MARK: Sidebar

    var top: [Node] {
        if let r = results { return r }
        return (vault.dailyFolder == nil ? [] : [journalNode]) + [tasksNode, agendaNode] + (pinnedNode.children.isEmpty ? [] : [pinnedNode]) + [vaultHeader] + roots
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? top.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? top[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? Node else { return false }
        return n.note == nil && n.base == nil && !n.isJournal && n !== tasksNode && n !== agendaNode && n !== vaultHeader
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { SoftRowView() }
    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { (item as? Node) === vaultHeader }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Node) !== vaultHeader }
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let n = item as? Node else { return 26 }
        return n === vaultHeader ? 30 : n.reveal != nil ? 42 : 26     // a text hit has its note's name on a second line
    }

    /// The symbol in front of a sidebar row, and whether it is one of the app's own views (drawn in the accent colour).
    func sidebarSymbol(_ n: Node) -> (name: String, accent: Bool) {
        if n.isJournal { return ("book", true) }
        if n === tasksNode { return ("checklist", true) }
        if n === agendaNode { return ("calendar", true) }
        if n === pinnedNode { return ("bookmark", false) }
        if n.base != nil { return ("tablecells", false) }
        if n.reveal != nil { return ("text.magnifyingglass", false) }
        return (n.note == nil ? "folder" : "doc.text", false)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell: NSTableCellView
        if let reused = outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            label.cell?.truncatesLastVisibleLine = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.imageScaling = .scaleProportionallyDown
            cell.addSubview(icon)
            cell.addSubview(label)
            cell.textField = label
            cell.imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                icon.widthAnchor.constraint(equalToConstant: 18),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        guard let n = item as? Node else { return cell }
        if n === vaultHeader {      // a quiet section title
            cell.imageView?.image = nil
            cell.textField?.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            cell.textField?.textColor = Theme.faint
            cell.textField?.stringValue = n.name.uppercased()
            return cell
        }
        let leaf = n.note != nil || n.base != nil
        let symbol = sidebarSymbol(n)
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        cell.imageView?.image = NSImage(systemSymbolName: symbol.name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        cell.imageView?.contentTintColor = symbol.accent ? Theme.link : leaf ? Theme.faint : Theme.muted
        cell.textField?.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        cell.textField?.textColor = leaf ? Theme.text.withAlphaComponent(0.72) : Theme.text
        cell.textField?.maximumNumberOfLines = n.reveal != nil ? 2 : 1
        if n.reveal != nil, let note = n.note {     // a text-search hit: the line, and its note's name under it
            let one = NSMutableParagraphStyle()     // each of the two lines is cut with "…", never wrapped
            one.lineBreakMode = .byTruncatingTail
            let text = NSMutableAttributedString(string: plainPreview(n.name), attributes: [.foregroundColor: NSColor.labelColor, .paragraphStyle: one,
                                                                                            .font: NSFont.systemFont(ofSize: 13)])
            text.append(NSAttributedString(string: "\n" + note.name, attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: one,
                                                                                  .font: NSFont.systemFont(ofSize: 11)]))
            cell.textField?.attributedStringValue = text
        } else if n.base != nil {     // a base: marked so it is not mistaken for a note
            let text = NSMutableAttributedString(string: n.name)
            text.append(NSAttributedString(string: "  base", attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .font: NSFont.systemFont(ofSize: 11)]))
            cell.textField?.attributedStringValue = text
        } else {
            cell.textField?.stringValue = n.name
        }
        return cell
    }

    @objc func rowClicked() { activate(row: outline.clickedRow, side: false) }

    func activate(row: Int, side: Bool) {
        guard row >= 0, let n = outline.item(atRow: row) as? Node else { return }
        if side, let note = n.note, openInSide(note.name) {
            if let raw = n.reveal { DispatchQueue.main.async { [weak self] in self?.sidePage?.text.reveal(text: raw) } }
            return
        }
        if n.isJournal {
            openJournal()
        } else if n === tasksNode {
            openTasks()
        } else if n === agendaNode {
            openAgenda()
        } else if let note = n.note, let raw = n.reveal {
            open(note.name, revealing: raw)
        } else if let note = n.note {
            open(note.name)
        } else if n.base != nil {
            open("base:" + n.path)
        } else if n === vaultHeader {
            return
        } else if outline.isItemExpanded(n) {
            outline.collapseItem(n)
        } else {
            outline.expandItem(n)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty {
            results = nil
        } else {
            results = vault.notes.filter { $0.name.lowercased().contains(q) }
                .sorted { ($0.name.lowercased().hasPrefix(q) ? 0 : 1, $0.name) < ($1.name.lowercased().hasPrefix(q) ? 0 : 1, $1.name) }
                .prefix(60)
                .map { Node(name: $0.name, path: $0.folder + "/" + $0.name, note: $0) }
            // Then lines anywhere in the vault that contain the words.
            results? += vault.search(q, itemsOnly: false, limit: 120).map {
                Node(name: $0.text.count > 70 ? String($0.text.prefix(69)) + "…" : $0.text, path: "", note: $0.note, reveal: $0.raw)
            }
        }
        outline.reloadData()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), let first = results?.first?.note {
            open(first.name)
            return true
        }
        return false
    }

    /// Types a slash command and a `((` block search through the suggestion list.
    /// Makes a callout the way a person does: `/callout`, a title, Return, two body lines, then Return twice to leave it.
    func calloutTest() {
        guard let t = pages.first?.text else { return }
        let popup = CompletionPopup.shared
        t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0))
        t.insertText("\n\n/call", replacementRange: t.selectedRange())
        print("slash:", popup.isVisible(for: t) ? popup.items.map { $0.title } : ["(popup closed)"])
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            t.keyDown(with: e)
        }
        t.insertText("Heads up", replacementRange: t.selectedRange())
        t.insertNewline(nil)
        t.insertText("first body line", replacementRange: t.selectedRange())
        t.insertNewline(nil)
        t.insertText("second body line", replacementRange: t.selectedRange())
        t.insertNewline(nil)
        t.insertNewline(nil)
        t.insertText("after the callout", replacementRange: t.selectedRange())
        pages.first?.save()
    }

    func commandTest() {
        guard let t = pages.first?.text else { return }
        let popup = CompletionPopup.shared
        func pressReturn() {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
                t.keyDown(with: e)
            }
        }
        func shown() -> [String] { popup.isVisible(for: t) ? popup.items.map { $0.title } : ["(popup closed)"] }
        let target = (t.string as NSString).range(of: "last block")
        guard target.location != NSNotFound else { return }
        t.setSelectedRange(NSRange(location: NSMaxRange(target), length: 0))
        t.insertText(" /to", replacementRange: t.selectedRange())
        print("slash:", shown())
        pressReturn()
        t.insertText(" due /tom", replacementRange: t.selectedRange())
        print("slash:", shown())
        pressReturn()
        t.insertNewline(nil)
        t.insertText("same page ((pulvinar", replacementRange: t.selectedRange())
        print("block:", shown())
        pressReturn()
        t.insertNewline(nil)
        t.insertText("other page ((QBR glob", replacementRange: t.selectedRange())
        print("block:", shown())
        pressReturn()
        pages.first?.save()
        print("text search:", vault.search("globex qbr", itemsOnly: false, limit: 5).map { $0.note.name + ": " + $0.text })
    }

    /// Collapses one block, zooms into another and types there, to check the file stays intact.
    func structureTest() {
        guard let page = pages.first else { return }
        let t = page.text
        func find(_ needle: String) -> Int { (t.string as NSString).range(of: needle).location }
        if CommandLine.arguments.contains("--fold") {
            t.setFold(at: find("Quisque rutrum"), folded: true)
            if CommandLine.arguments.contains("--only") { relayout(); return }
            t.setSelectedRange(NSRange(location: NSMaxRange(lineInfo(t.string as NSString, find("Quisque rutrum")).content), length: 0))
            t.insertNewline(nil)
            t.insertText("sibling after collapsed", replacementRange: t.selectedRange())
        } else {
            page.zoomIn(at: find("- ullamcorper ultricies nisi. Nam eget dui."))
            if CommandLine.arguments.contains("--only") { relayout(); return }
            t.insertNewline(nil)
            t.insertText("typed while zoomed", replacementRange: t.selectedRange())
            t.moveBlockDown(nil)
        }
        page.save()
        relayout()
    }

    /// Types a link and a tag through the suggestion list, the way the keyboard would.
    func completeTest() {
        guard let t = pages.first?.text else { return }
        let popup = CompletionPopup.shared
        func pressReturn() {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
                t.keyDown(with: e)
            }
        }
        let target = (t.string as NSString).range(of: "last block")
        guard target.location != NSNotFound else { return }
        t.setSelectedRange(NSRange(location: NSMaxRange(target), length: 0))
        t.insertText(" see [[oth", replacementRange: t.selectedRange())
        print("link suggestions:", popup.isVisible(for: t) ? popup.items.map { $0.title } : ["(popup closed)"])
        if let path = argument("--snapshot"), let view = popup.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".popup.png"))
        }
        pressReturn()
        t.insertText(" #mee", replacementRange: t.selectedRange())
        print("tag suggestions:", popup.isVisible(for: t) ? popup.items.map { $0.title + " (" + $0.detail + ")" } : ["(popup closed)"])
        pressReturn()
        print("popup open after accepting:", popup.isVisible(for: t))
        pages.first?.save()
    }

    /// Drives the real editor the way typing would, for automated checks on a scratch vault.
    func editTest() {
        guard let page = pages.first else { return }
        let t = page.text
        let s = t.string as NSString
        let target = s.range(of: "last block")
        guard target.location != NSNotFound else { return }
        t.setSelectedRange(NSRange(location: NSMaxRange(target), length: 0))
        t.insertNewline(nil)
        t.insertText("typed child", replacementRange: t.selectedRange())
        t.insertTab(nil)
        t.insertNewline(nil)
        t.insertText("second child [[Other note]]", replacementRange: t.selectedRange())
        // Reference this new block from itself, without touching the system clipboard.
        if let link = t.makeBlockReference(embed: false) {
            print("made", link)
            t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0))
            t.insertText("\n- ref to it: " + link + " and existing [[Test note#^call1]]\n- after", replacementRange: t.selectedRange())
        }
        page.save()
    }

    /// Times the things that have to feel instant. Only for a throwaway vault: it types into notes.
    func perfTest(note name: String) {
        func ms(_ label: String, _ body: () -> Void) {      // the best of three, so one unlucky run does not mislead
            var best = Double.infinity
            for _ in 0..<3 {
                let t = CFAbsoluteTimeGetCurrent()
                body()
                best = min(best, (CFAbsoluteTimeGetCurrent() - t) * 1000)
            }
            print(String(format: "perf %@: %.1f ms", label, best))
        }
        func typing(_ label: String) {
            guard let t = pages.first?.text else { return }
            window.makeFirstResponder(t)
            t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0))
            t.insertNewline(nil)
            var worst = 0.0, total = 0.0
            for c in "the quick brown fox jumps over the lazy dog" {
                let start = CFAbsoluteTimeGetCurrent()
                t.insertText(String(c), replacementRange: t.selectedRange())
                window.displayIfNeeded()
                let d = (CFAbsoluteTimeGetCurrent() - start) * 1000
                worst = max(worst, d); total += d
            }
            print(String(format: "perf typing in %@: %.1f ms per key, worst %.1f ms", label, total / 43, worst))
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        vault.buildBacklinks { _ in
            print(String(format: "perf index build (background): %.1f ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000))
            print("perf notes:", self.vault.notes.count, "indexed lines:", self.vault.lines.count)
            if CommandLine.arguments.contains("--perf-loop") {      // something steady to point a profiler at
                for _ in 0..<25 { self.open(name, record: false); self.window.displayIfNeeded(); self.open("tasks:", record: false); self.window.displayIfNeeded(); self.open(name, record: false); self.window.displayIfNeeded() }
            }
            ms("full rescan (only when a folder changed)") { self.rescan() }
            ms("activation check when nothing changed") { _ = self.vault.folderSignature() == self.folderSignature }
            ms("open journal") { self.open("", record: false); self.window.displayIfNeeded() }
            typing("journal")
            ms("save") { self.pages.first?.save() }
            ms("after-index refresh on main, journal open") { self.allPages.forEach { $0.loadReferences(); $0.text.refreshRefs() }; self.relayout(); self.window.displayIfNeeded() }
            ms("open note: build and lay out") { self.open(name, record: false) }
            ms("open note: draw") { self.pages.first?.needsDisplay = true; self.window.displayIfNeeded() }
            if let small = self.argument("--perf-small") { ms("open a typical small note") { self.open(small, record: false); self.window.displayIfNeeded() } }
            ms("open note") { self.open(name, record: false); self.window.displayIfNeeded() }
            ms("open note again") { self.open("", record: false); self.open(name, record: false); self.window.displayIfNeeded() }
            typing("note")
            ms("after-index refresh on main, note open") { self.allPages.forEach { $0.loadReferences(); $0.text.refreshRefs() }; self.relayout(); self.window.displayIfNeeded() }
            ms("open tasks: build") { self.open("tasks:", record: false) }
            ms("open tasks") { self.open("tasks:", record: false); self.window.displayIfNeeded() }
            ms("open agenda") { self.open("agenda:", record: false); self.window.displayIfNeeded() }
            if let b = self.vault.bases.first { ms("open base") { self.open("base:" + b.path, record: false); self.window.displayIfNeeded() }
                ms("open base again") { self.open("base:" + b.path, record: false); self.window.displayIfNeeded() } }
            var n = 0
            ms("word query (uncached)") { n += 1; _ = self.vault.query("sad day \(String(repeating: " ", count: n))") }
            ms("line search only") { print("  matches:", self.vault.lineMatches(["sad", "day"]).count, self.vault.lineMatches(["meeting"]).count) }
            ms("task list (uncached)") { n += 1; _ = self.vault.tasks(mark: " ", limit: 1500 + n) }
            ms("sidebar search") { self.search.stringValue = "meeting"; self.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: self.search)) }
            exit(0)
        }
    }

    func ms2(_ label: String, _ body: () -> Void) {
        let t = CFAbsoluteTimeGetCurrent()
        body()
        print(String(format: "perf %@: %.1f ms", label, (CFAbsoluteTimeGetCurrent() - t) * 1000))
    }

    func sideEditTest(_ typed: String) {
        for (page, label) in [(sidePage, "side"), (pages.first, "main")] {
            guard let t = page?.text else { continue }
            t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0))
            t.insertNewline(nil)
            t.insertText("\(typed) (\(label))", replacementRange: t.selectedRange())
            page?.save()
        }
    }

    func snapshot(to path: String) {
        relayout()
        if CommandLine.arguments.contains("--debug") {
            print("pages", pages.count, "doc", doc.frame, "scroll", scroll.frame, "content", scroll.contentSize)
            pages.forEach { print(" page", $0.note.name, $0.frame, "text", $0.text.frame, ($0.text.string as NSString).length) }
        }
        let shown = (settingsWindow?.window.isVisible == true) ? settingsWindow!.window : window!
        var target: NSView? = shown.contentView?.superview ?? shown.contentView
        if let p = popover, p.isShown { target = p.contentViewController?.view }
        guard let view = target, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        if let hold = argument("--hold").flatMap(Double.init) {     // stay open so the real window can be looked at
            print("window", window.windowNumber)
            fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) { exit(0) }
            return
        }
        exit(0)
    }
}

if CommandLine.arguments.contains("--selftest") {
    exit(runSelfTest() ? 0 : 1)
}

// No "reopen windows after a crash?" prompt: the app always opens the same single window.
UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")
let application = NSApplication.shared
let controller = AppController()
application.delegate = controller
application.setActivationPolicy(.regular)
application.run()
