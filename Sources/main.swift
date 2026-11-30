import AppKit

// MARK: - Vault

final class Note {
    let url: URL
    let name: String
    let folder: String
    let modified: Date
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
    let lower: String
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

struct TagDef {
    let name: String
    let extends: String?
    let fields: [(String, String)]      // (field name, default value)
    let note: Note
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
    var backlinks: [String: [Note]] = [:]
    var blockRefs: [String: [Note]] = [:]       // "page#^id" (lowercased page) -> notes that reference it
    var lines: [LineHit] = []
    var dated: [DatedBlock] = []
    static let dateFields: Set<String> = ["due", "deadline", "scheduled", "date", "when", "start", "end"]
    var tagDefs: [String: TagDef] = [:]
    var tagInstances: [String: [TagInstance]] = [:]

    /// A supertag's fields, parents first. Nil when no note defines the tag.
    func fields(for tag: String) -> [(String, String)]? {
        guard tagDefs[tag] != nil else { return nil }
        var chain: [TagDef] = []
        var next: String? = tag
        while let name = next, let def = tagDefs[name], chain.count < 8, !chain.contains(where: { $0.name == name }) {
            chain.insert(def, at: 0)
            next = def.extends
        }
        var out: [(String, String)] = []
        for def in chain {
            for field in def.fields {
                if let i = out.firstIndex(where: { $0.0.lowercased() == field.0.lowercased() }) { out[i] = field } else { out.append(field) }
            }
        }
        return out
    }

    /// Blocks tagged with `tag` or with any supertag that extends it.
    func instances(of tag: String) -> [TagInstance] {
        var names = [tag]
        var grew = true
        while grew && names.count < 50 {
            grew = false
            for def in tagDefs.values where !names.contains(def.name) && def.extends.map({ names.contains($0) }) == true {
                names.append(def.name)
                grew = true
            }
        }
        return names.flatMap { tagInstances[$0] ?? [] }
    }

    /// A `{{query …}}` block: `#tag` picks a supertag's blocks, `key:: value` filters on a field,
    /// `todo` keeps open tasks, and any other words must appear in the block.
    func query(_ text: String) -> QueryResult {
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
        } else if openOnly {
            for hit in lines where hit.mark == " " && words.allSatisfy({ hit.lower.contains($0) }) { found.append((hit.note, hit.text, hit.raw)) }
        } else if !words.isEmpty, q.keys.isEmpty {
            for hit in lines where hit.isItem && !hit.lower.contains("{{query") && words.allSatisfy({ hit.lower.contains($0) }) {
                found.append((hit.note, hit.text, hit.raw))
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
    func tasks(mark: String, limit: Int) -> [LineHit] {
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
        for hit in lines where (!itemsOnly || hit.isItem) && words.allSatisfy({ hit.lower.contains($0) }) {
            out.append(hit)
            if out.count >= 400 { break }
        }
        return Array(out.sorted { ($0.note.modified, $1.text.count) > ($1.note.modified, $0.text.count) }.prefix(limit))
    }

    /// Suggestions while typing `[[…` (notes) or `#…` (tags, supertags first).
    func completions(kind: String, query: String) -> [Completion] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        func rank(_ name: String) -> Int? {
            let n = name.lowercased()
            if n.hasPrefix(q) { return 0 }
            if n.contains(" " + q) { return 1 }
            return n.contains(q) ? 2 : nil
        }
        if kind == "tag" {
            var names = Set(tagDefs.keys)
            names.formUnion(tagInstances.keys)
            return names.compactMap { name -> (Int, String)? in rank(name).map { ($0 + (tagDefs[name] == nil ? 10 : 0), name) } }
                .sorted { ($0.0, $0.1.count, $0.1) < ($1.0, $1.1.count, $1.1) }
                .prefix(8)
                .map { _, name in
                    let count = tagInstances[name]?.count ?? 0
                    let detail = tagDefs[name] != nil
                        ? "supertag · " + ((fields(for: name) ?? []).map { $0.0 }.joined(separator: ", "))
                        : "\(count) block\(count == 1 ? "" : "s")"
                    return Completion(title: "#" + name, detail: detail, insert: name)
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
        notes = []
        byName = [:]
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
                let note = Note(url: u, folder: rel, modified: stamp ?? .distantPast)
                notes.append(note)
                if byName[note.name.lowercased()] == nil { byName[note.name.lowercased()] = note }
                files.append(Node(name: note.name, path: path, note: note))
            }
        }
        return folders + files
    }

    func dailyNotes(limit: Int) -> [Note] {
        guard let folder = dailyFolder?.standardizedFileURL.path else { return [] }
        let day = rx("^\\d{4}-\\d{2}-\\d{2}$")
        return notes
            .filter { $0.url.deletingLastPathComponent().standardizedFileURL.path == folder
                && day.firstMatch(in: $0.name, range: NSRange(location: 0, length: ($0.name as NSString).length)) != nil }
            .sorted { $0.name > $1.name }
            .prefix(limit).map { $0 }
    }

    func buildBacklinks(done: @escaping () -> Void) {
        let snapshot = notes
        DispatchQueue.global(qos: .utility).async {
            var map: [String: [Note]] = [:]
            var refs: [String: [Note]] = [:]
            var defs: [String: TagDef] = [:]
            var hits: [LineHit] = []
            var dates: [DatedBlock] = []
            var tags: [String: [TagInstance]] = [:]
            for note in snapshot {
                guard let text = try? String(contentsOf: note.url, encoding: .utf8) else { continue }
                let ns = text as NSString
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
                    let hit = LineHit(note: note, raw: raw, text: display, lower: display.lowercased(), isItem: isItem, mark: mark)
                    hits.append(hit)
                    let rawNS = raw as NSString
                    let whole = NSRange(location: 0, length: rawNS.length)
                    if isItem {
                        lastItem = hit
                        let pin = rawNS.range(of: "📅")      // the Tasks plugin's due date
                        if pin.location != NSNotFound,
                           let d = RX.isoDate.firstMatch(in: raw, range: NSRange(location: pin.location, length: rawNS.length - pin.location)) {
                            dates.append(DatedBlock(date: rawNS.substring(with: d.range), field: "due", hit: hit))
                        }
                    } else if let owner = lastItem, raw.contains("::"), let m = RX.rawProp.firstMatch(in: raw, range: whole),
                              Vault.dateFields.contains(rawNS.substring(with: m.range(at: 1)).lowercased()),
                              let d = RX.isoDate.firstMatch(in: raw, range: m.range(at: 2)) {
                        dates.append(DatedBlock(date: rawNS.substring(with: d.range), field: rawNS.substring(with: m.range(at: 1)).lowercased(), hit: owner))
                    }
                }
                var seen = Set<String>()
                for m in RX.link.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    let target = linkTarget(ns.substring(with: m.range(at: 1))).lowercased()
                    if seen.insert(target).inserted { map[target, default: []].append(note) }
                }
                if text.hasPrefix("---") {
                    let parts = splitFront(text)
                    let props = parseProps(parts.front)
                    if let st = props.first(where: { $0.key.lowercased() == "supertag" }) {
                        func clean(_ v: String) -> String { v.lowercased().replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces) }
                        let name = clean(st.value.isEmpty ? note.name : st.value)
                        let parent = clean(props.first(where: { $0.key.lowercased() == "extends" })?.value ?? "")
                        var fields: [(String, String)] = []
                        for line in parts.body.components(separatedBy: "\n") {
                            let l = line as NSString
                            guard let m = RX.field.firstMatch(in: line, range: NSRange(location: 0, length: l.length)) else { continue }
                            let value = m.range(at: 2).location == NSNotFound ? "" : l.substring(with: m.range(at: 2))
                            fields.append((l.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces),
                                           value.trimmingCharacters(in: .whitespaces)))
                        }
                        defs[name] = TagDef(name: name, extends: parent.isEmpty ? nil : parent, fields: fields, note: note)
                    }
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
                                tags[tag, default: []].append(TagInstance(tag: tag, note: note, text: shown,
                                                                          raw: line.trimmingCharacters(in: .whitespaces), props: props))
                            }
                        }
                    }
                }
                guard text.contains("#^") else { continue }
                var seenRefs = Set<String>()
                for m in RX.blockRef.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    let page = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    let key = Vault.blockKey(page.isEmpty ? note.name : linkTarget(page), ns.substring(with: m.range(at: 2)))
                    if seenRefs.insert(key).inserted { refs[key, default: []].append(note) }
                }
            }
            DispatchQueue.main.async {
                self.backlinks = map
                self.blockRefs = refs
                self.tagDefs = defs
                self.lines = hits
                self.dated = dates
                self.tagInstances = tags
                done()
            }
        }
    }

    /// Markdown listing the lines that link to `note`, newest source first.
    func references(to note: Note) -> String {
        let key = note.name.lowercased()
        let sources = (backlinks[key] ?? []).filter { $0 !== note }.sorted { $0.name > $1.name }
        guard !sources.isEmpty else { return "" }
        var out = "### Linked references (\(sources.count))\n"
        for src in sources.prefix(40) {
            guard let text = try? String(contentsOf: src.url, encoding: .utf8) else { continue }
            out += "[[\(src.name)]]\n"
            let needle = "[[" + key
            var shown = 0
            for line in text.components(separatedBy: "\n") where line.lowercased().contains(needle) {
                var t = line.trimmingCharacters(in: .whitespaces)
                let info = lineInfo(t as NSString, 0)
                if info.isItem { t = (t as NSString).substring(from: (info.marker as NSString).length) }
                out += "\t- \(t)\n"
                shown += 1
                if shown == 6 { break }
            }
        }
        if sources.count > 40 { out += "Showing the newest 40 pages.\n" }
        return out
    }
}

// MARK: - Page

final class PageView: NSView, NSTextViewDelegate {
    override var isFlipped: Bool { true }
    let note: Note
    weak var app: AppController?
    private let journal: Bool
    private let titleLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let propsView = PropsView()
    let text = OutlineTextView.make()
    private let refs = OutlineTextView.make()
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
        propsView.onResize = { [weak self] in self?.app?.relayout() }
        text.delegate = self
        text.onLink = { [weak app] target in app?.open(target) }
        for view in [text, refs] {
            view.pageName = note.name
            view.resolve = { [weak app] page, id in app?.vault.blockText(page: page, id: id) }
        }
        text.tagFields = { [weak app] tag in app?.vault.fields(for: tag) }
        for view in [text, refs] {
            view.runQuery = { [weak app] q in app?.vault.query(q) ?? QueryResult(rows: [], total: 0) }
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
        [titleLabel, pathLabel, propsView, crumb, text, refs].forEach(addSubview)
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
            refs.setText(app.vault.onThisDay(for: note.name))
            refs.isHidden = refs.string.isEmpty
            return
        }
        refs.setText(app.vault.references(to: note))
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
            front = setListProp(front, prop, typed.values)      // lists stay lists of quoted values
        } else {
            front = setProp(front, prop, value)
        }
        propsView.props = parseProps(front)
        dirty = true
        save()
        app?.relayout()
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
        text.frame = NSRect(x: 0, y: y, width: width, height: text.frame.height)
        let th = text.fittingHeight()
        text.frame = NSRect(x: 0, y: y, width: width, height: th)
        y += th
        if !refs.isHidden && !refs.string.isEmpty {
            y += 36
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

// MARK: - Supertag page

/// Every block carrying a tag, as a table with one column per field.
final class TagView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    override var isFlipped: Bool { true }
    let tagName: String
    weak var app: AppController?
    private let title = NSTextField(labelWithString: "")
    private let info = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private let table = NSTableView()
    private let tableScroll = NSScrollView()
    private var rows: [(values: [String: String], item: TagInstance)] = []
    private let mode = NSSegmentedControl(labels: ["Table", "Board"], trackingMode: .selectOne, target: nil, action: nil)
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
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(definition)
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
        mode.selectedSegment = CommandLine.arguments.contains("--board") ? 1 : 0
        mode.target = self
        mode.action = #selector(modeChanged)
        fieldPicker.target = self
        fieldPicker.action = #selector(modeChanged)
        boardScroll.documentView = board
        boardScroll.hasHorizontalScroller = true
        boardScroll.hasVerticalScroller = true
        boardScroll.drawsBackground = false
        [title, info, button, mode, fieldPicker, tableScroll, boardScroll].forEach(addSubview)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        guard let vault = app?.vault else { return }
        let items = vault.instances(of: tagName)
        let def = vault.tagDefs[tagName]
        var fields = (vault.fields(for: tagName) ?? []).map { $0.0 }
        defer { self.fields = fields; rebuildBoard() }
        if def == nil {     // an ordinary tag: show whatever properties its blocks happen to have
            var seen: [String] = []
            for item in items { for key in item.props.keys.sorted() where !seen.contains(key) { seen.append(key) } }
            fields = Array(seen.prefix(6))
        }
        var text = "\(items.count) block\(items.count == 1 ? "" : "s")"
        if let d = def {
            text += fields.isEmpty ? " · no fields yet" : " · fields: " + fields.joined(separator: ", ")
            if let parent = d.extends { text += " · extends #" + parent }
            text += "\nDefined in “\(d.note.name)”. Each top-level bullet there is a field; “name:: value” sets a default."
        } else {
            text += " · not a supertag yet\nCreate a definition to give this tag fields that are added to every block you tag."
        }
        info.stringValue = text
        button.title = def == nil ? "Create definition" : "Open definition"
        button.sizeToFit()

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
        button.frame = NSRect(x: max(0, w - button.frame.width), y: 2, width: button.frame.width, height: 28)
        let ih = info.sizeThatFits(NSSize(width: w, height: 200)).height
        info.frame = NSRect(x: 0, y: 40, width: w, height: ih)
        mode.sizeToFit()
        mode.frame = NSRect(x: 0, y: 40 + ih + 12, width: mode.frame.width, height: 26)
        fieldPicker.frame = NSRect(x: mode.frame.width + 12, y: 40 + ih + 12, width: 180, height: 26)
        let top = 40 + ih + 50
        let content = NSRect(x: 0, y: top, width: w, height: max(60, bounds.height - top))
        tableScroll.frame = content
        boardScroll.frame = content
    }

    // MARK: Board

    @objc private func modeChanged() { rebuildBoard() }

    /// One column per value of the chosen field; dragging a card to a column rewrites that field.
    private func rebuildBoard() {
        let showBoard = mode.selectedSegment == 1
        tableScroll.isHidden = showBoard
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
            let label = NSTextField(labelWithString: "A board needs a field to group by. Add one to this tag's definition.")
            label.font = Theme.small
            label.textColor = Theme.muted
            label.frame = NSRect(x: 0, y: 8, width: 600, height: 20)
            board.addSubview(label)
            board.frame = NSRect(x: 0, y: 0, width: 620, height: 40)
            return
        }
        let key = field.lowercased()
        var order: [String] = []
        if let preset = app?.vault.fields(for: tagName)?.first(where: { $0.0.lowercased() == key })?.1, !preset.isEmpty { order.append(preset) }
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

    @objc private func definition() {
        if let def = app?.vault.tagDefs[tagName] { app?.open(def.note.name) } else { app?.createDefinition(for: tagName) }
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
        for (id, name, width) in [("task", "Task", CGFloat(560)), ("note", "Note", CGFloat(260))] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = name
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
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
        rows = vault.tasks(mark: marks[max(0, picker.selectedSegment)], limit: 1500)
        info.stringValue = rows.count == 1500 ? "Showing the 1,500 from the most recently edited notes. Double-click to open."
                                              : "\(rows.count) found. Double-click to open."
        table.reloadData()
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

final class SidebarView: NSView {
    override var isFlipped: Bool { true }
    var search: NSView?
    var list: NSView?
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        search?.frame = NSRect(x: 10, y: 10, width: max(0, bounds.width - 20), height: 26)
        list?.frame = NSRect(x: 0, y: 46, width: bounds.width, height: max(0, bounds.height - 46))
    }
}

final class AppController: NSObject, NSApplicationDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    var vault: Vault!
    var window: NSWindow!
    let outline = NSOutlineView()
    let search = NSSearchField()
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
    let pinnedNode = Node(name: "Pinned", path: "pinned:")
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
        outline.reloadData()
        reindex()
        if let name = argument("--open") { open(name) } else { openAtLaunch() }
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.allPages.forEach { $0.checkDisk() } }
        NSApp.activate(ignoringOtherApps: true)
        started = true
        DispatchQueue.main.async { self.relayout() }
        if CommandLine.arguments.contains("--edit-test") { editTest() }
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
        if CommandLine.arguments.contains("--structure-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.structureTest() }
        }
        if CommandLine.arguments.contains("--complete-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.completeTest() }
        }
        if CommandLine.arguments.contains("--tag-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.tagTest() }
        }
        if let text = argument("--capture-test") {      // what Quick capture does, without the popover
            print("captured:", capture(text, mark: argument("--mark") ?? " "))
        }
        if let name = argument("--attach-test") { print("attached:", attach(URL(fileURLWithPath: name)) ?? "nothing") }
        if let name = argument("--side") { DispatchQueue.main.async { self.openSide(name) } }
        if let name = argument("--pin-test") { Settings.shared.pinned = [name]; rescan() }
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
        rescan()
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
        search.placeholderString = "Search notes"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 24
        outline.style = .sourceList
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(rowClicked)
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
        func arrow(_ key: Int) -> String { String(UnicodeScalar(UInt16(key)).map(Character.init) ?? " ") }
        menu("Block", [("Zoom In", #selector(OutlineTextView.zoomIntoBlock(_:)), ".", .command),
                       ("Zoom Out", #selector(OutlineTextView.zoomOutOfBlock(_:)), ",", .command),
                       ("Collapse", #selector(OutlineTextView.collapseBlock(_:)), arrow(NSLeftArrowFunctionKey), [.command, .option]),
                       ("Expand", #selector(OutlineTextView.expandBlock(_:)), arrow(NSRightArrowFunctionKey), [.command, .option]),
                       ("Move Up", #selector(OutlineTextView.moveBlockUp(_:)), arrow(NSUpArrowFunctionKey), [.command, .control]),
                       ("Move Down", #selector(OutlineTextView.moveBlockDown(_:)), arrow(NSDownArrowFunctionKey), [.command, .control])])
        menu("File", [("New Note…", #selector(newNoteCommand), "n", .command),
                      ("Quick Capture…", #selector(showCapture(_:)), "n", [.command, .option]),
                      ("Attach File…", #selector(attachCommand), "", [])])
        menu("View", [("Bigger Text", #selector(biggerText), "=", .command),
                      ("Smaller Text", #selector(smallerText), "-", .command),
                      ("Collapse All", #selector(collapseAll), "", []),
                      ("Expand All", #selector(expandAll), "", []),
                      ("Show or Hide Properties", #selector(toggleProps), "", []),
                      ("Side Panel", #selector(toggleSide), "s", [.command, .option]),
                      ("Pin or Unpin This Note", #selector(togglePin), "", [])])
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
        open(name)
        DispatchQueue.main.async { [weak self] in self?.pages.first?.text.reveal(text: raw) }
    }

    /// Creates the note that turns a tag into a supertag. Only runs when the button is clicked.
    func createDefinition(for tag: String) {
        let fm = FileManager.default
        let folder = vault.root.appendingPathComponent(Settings.shared.folder("supertagFolder").path ?? "Supertags")
        let url = folder.appendingPathComponent("Supertag - \(tag.replacingOccurrences(of: "/", with: "-")).md")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                try Data("---\nsupertag: \(tag)\nextends:\n---\n- ".utf8).write(to: url, options: .atomic)
            }
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        rescan()
        open(url.deletingPathExtension().lastPathComponent)
    }

    func show(_ notes: [Note], journal: Bool) {
        tagView?.removeFromSuperview()
        tagView = nil
        specialView?.removeFromSuperview()
        specialView = nil
        olderButton.isHidden = !journal || vault.dailyNotes(limit: journalLimit + 1).count <= journalLimit
        todayButton.isHidden = !journal || vault.dailyFolder == nil || vault.byName[AppController.today()] != nil
        pages.forEach { $0.save(); $0.removeFromSuperview() }
        pages = notes.map { PageView(note: $0, app: self, journal: journal) }
        if journal { pages.first?.showsOnThisDay = true }
        pages.forEach { doc.addSubview($0); $0.loadReferences() }
        relayout()
        doc.scroll(.zero)
        if !journal, let first = pages.first { window.makeFirstResponder(first.text) }
    }

    // MARK: Navigation

    func open(_ target: String) {
        // Shift+click on a link opens it in the side panel.
        if let e = NSApp.currentEvent, e.type == .leftMouseDown || e.type == .leftMouseUp, e.modifierFlags.contains(.shift),
           vault.byName[linkTarget(target).lowercased()] != nil, !target.contains(":") {
            openSide(linkTarget(target))
            return
        }
        open(target, record: true)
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

    @objc func focusSearch() { window.makeFirstResponder(search) }

    func rescan() {
        var expanded = Set<String>()
        for row in 0..<outline.numberOfRows {
            if let n = outline.item(atRow: row) as? Node, outline.isItemExpanded(n) { expanded.insert(n.path) }
        }
        roots = vault.scan()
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
        vault.buildBacklinks { [weak self] in
            self?.allPages.forEach { $0.loadReferences(); $0.text.refreshRefs() }
            self?.tagView?.reload()
            (self?.specialView as? Reloadable)?.reload()
            self?.relayout()
        }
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

    // MARK: Sidebar

    var top: [Node] {
        if let r = results { return r }
        pinnedNode.children = Settings.shared.pinned.compactMap { vault.byName[$0.lowercased()] }.map { Node(name: $0.name, path: "pinned:" + $0.name, note: $0) }
        return (vault.dailyFolder == nil ? [] : [journalNode]) + [tasksNode, agendaNode] + (pinnedNode.children.isEmpty ? [] : [pinnedNode]) + roots
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? top.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? top[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? Node else { return false }
        return n.note == nil && !n.isJournal && n !== tasksNode && n !== agendaNode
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
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        guard let n = item as? Node else { return cell }
        cell.textField?.font = NSFont.systemFont(ofSize: 13, weight: n.note == nil ? .medium : .regular)
        cell.textField?.textColor = n.note == nil ? .labelColor : .secondaryLabelColor
        if n.reveal != nil, let note = n.note {     // a text-search hit: the line, then its note
            let text = NSMutableAttributedString(string: n.name, attributes: [.foregroundColor: NSColor.labelColor])
            text.append(NSAttributedString(string: "  " + note.name, attributes: [.foregroundColor: NSColor.tertiaryLabelColor,
                                                                                  .font: NSFont.systemFont(ofSize: 11)]))
            cell.textField?.attributedStringValue = text
        } else {
            cell.textField?.stringValue = n.name
        }
        return cell
    }

    @objc func rowClicked() {
        guard outline.clickedRow >= 0, let n = outline.item(atRow: outline.clickedRow) as? Node else { return }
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

    /// Tags a block the way typing would and fills in the supertag's fields.
    func tagTest() {
        guard let t = pages.first?.text else { return }
        let target = (t.string as NSString).range(of: "last block")
        guard target.location != NSNotFound else { return }
        t.setSelectedRange(NSRange(location: NSMaxRange(target), length: 0))
        t.insertText(" #meeting", replacementRange: t.selectedRange())
        t.insertNewline(nil)
        t.insertText("[[Other note]]", replacementRange: t.selectedRange())
        t.insertNewline(nil)
        t.insertNewline(nil)
        t.insertText("2026-12-01", replacementRange: t.selectedRange())
        t.insertNewline(nil)
        t.insertText("next block", replacementRange: t.selectedRange())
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
