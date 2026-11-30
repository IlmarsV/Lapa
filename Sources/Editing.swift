import Foundation

// Pure text rules for the outline: what Enter, Tab and Shift-Tab do to the
// markdown. No UI here, so the rules can be tested from the command line.

func rx(_ pattern: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: pattern, options: [])
}

enum RX {
    static let item = rx("^([ \\t]*)((?:[-*+]|\\d+[.)])[ \\t]+)(\\[.\\][ \\t]+)?")
    static let head = rx("^(#{1,6})[ \\t]+")
    static let prop = rx("^[ \\t]+([A-Za-z][\\w \\-]*?)::")
    static let link = rx("!?\\[\\[([^\\]\\|\\n]+?)(\\|[^\\]\\n]+)?\\]\\]")
    static let tag = rx("(?<![\\w/&])#[A-Za-z][\\w/\\-]*")
    static let bold = rx("\\*\\*([^*\\n]+)\\*\\*")
    static let mark = rx("==([^=\\n]+)==")
    static let code = rx("`[^`\\n]+`")
    static let url = rx("https?://[^\\s)>\\]]+")
    static let blockId = rx("[ \\t]\\^([A-Za-z0-9-]+)[ \\t]*$")
    static let blockRef = rx("!?\\[\\[([^\\]\\|#\\n]*)#\\^([A-Za-z0-9-]+)(\\|[^\\]\\n]+)?\\]\\]")
    static let hr = rx("^[ \\t]*([-_*])\\1{2,}[ \\t]*$")
    static let unit = rx("(?m)^(\\t| {2,8})(?:[-*+]|\\d+[.)])[ \\t]")
    static let field = rx("^[-*+][ \\t]+([A-Za-z][\\w \\-]*?)(?:::[ \\t]*(.*))?$")
    static let propLine = rx("^[ \\t]+([A-Za-z][\\w \\-]*?)::[ \\t]*(.*)$")
    static let tagAtEnd = rx("(?<![\\w/&])#([A-Za-z][\\w/\\-]*)$")
    static let italic = rx("(?<![\\*\\w])\\*(?![\\s\\*])([^*\\n]+?)(?<![\\s\\*])\\*(?!\\*)")
    static let italicU = rx("(?<![\\w_])_(?![\\s_])([^_\\n]+?)(?<![\\s_])_(?![\\w_])")
    static let strike = rx("~~([^~\\n]+)~~")
    static let mdLink = rx("(?<!\\[)\\[([^\\[\\]\\n]+)\\]\\(([^)\\s]+)\\)")
    static let quoteMark = rx("^[ \\t]*(>[ \\t]?)")
    static let callout = rx("^[ \\t]*>[ \\t]*\\[!([A-Za-z]+)\\][+-]?[ \\t]*(.*)$")
    static let slashAtEnd = rx("(?:^|[ \\t])/([A-Za-z0-9]*)$")
    static let isoDate = rx("\\d{4}-\\d{2}-\\d{2}")
    static let rawProp = rx("^([A-Za-z][\\w \\-]*?)::[ \\t]*(.*)$")
    static let query = rx("\\{\\{query[ \\t]+([^}\\n]*)\\}\\}")
    static let fmKey = rx("^([^\\s#\\-][^:]*?):(?:[ \\t]+(.*))?$")
    static let fmItem = rx("^[ \\t]*-[ \\t]+(.*)$")
}

struct LineInfo {
    let range: NSRange      // the whole line, including its line ending
    let content: NSRange    // the line without its line ending
    let lead: String        // leading whitespace
    let marker: String      // "- ", "1. " … empty when the line is not a list item
    let task: String?       // "[ ] " … when the item is a task
    let isBlank: Bool

    var isItem: Bool { !marker.isEmpty }
    var width: Int { lead.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }
    var textStart: Int {
        content.location + (lead as NSString).length + (marker as NSString).length
            + ((task ?? "") as NSString).length
    }
}

func lineInfo(_ s: NSString, _ loc: Int) -> LineInfo {
    let range = s.lineRange(for: NSRange(location: min(max(loc, 0), s.length), length: 0))
    var end = NSMaxRange(range)
    while end > range.location {
        let c = s.character(at: end - 1)
        if c == 10 || c == 13 || c == 0x2028 || c == 0x2029 { end -= 1 } else { break }
    }
    let content = NSRange(location: range.location, length: end - range.location)
    let line = s.substring(with: content)
    let ns = line as NSString
    if let m = RX.item.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
        let task = m.range(at: 3).location == NSNotFound ? nil : ns.substring(with: m.range(at: 3))
        return LineInfo(range: range, content: content, lead: ns.substring(with: m.range(at: 1)),
                        marker: ns.substring(with: m.range(at: 2)), task: task, isBlank: false)
    }
    let lead = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
    let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
    return LineInfo(range: range, content: content, lead: lead, marker: "", task: nil, isBlank: blank)
}

struct Edit {
    let range: NSRange
    let text: String
    let select: NSRange
}

/// The indent step this file already uses: a tab unless its lists are space-indented.
func indentUnit(of text: String) -> String {
    let ns = text as NSString
    if let m = RX.unit.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
        return ns.substring(with: m.range(at: 1))
    }
    return "\t"
}

/// Tab / Shift-Tab: move the block and everything nested under it one level.
func indentEdit(_ s: NSString, sel: NSRange, dir: Int, unit: String) -> Edit? {
    let first = lineInfo(s, sel.location)
    guard first.isItem else { return nil }
    let lastLoc = sel.length > 0 ? NSMaxRange(sel) - 1 : sel.location
    var end = NSMaxRange(lineInfo(s, lastLoc).range)
    var probe = end
    while probe < s.length {
        let n = lineInfo(s, probe)
        if n.isBlank { probe = NSMaxRange(n.range); continue }
        if n.width > first.width { probe = NSMaxRange(n.range); end = probe } else { break }
    }
    if dir > 0 {
        // Only a block with an earlier sibling can be nested under something.
        var p = first.range.location
        var ok = false
        while p > 0 {
            let prev = lineInfo(s, p - 1)
            p = prev.range.location
            if prev.isBlank { continue }
            if prev.isItem { ok = prev.width >= first.width; break }
            if prev.width > 0 { continue }
            break
        }
        guard ok else { return nil }
    } else if first.lead.isEmpty {
        return nil
    }
    let range = NSRange(location: first.range.location, length: end - first.range.location)
    var out = ""
    var firstDelta = 0
    var isFirst = true
    var loc = range.location
    while loc < NSMaxRange(range) {
        let lr = s.lineRange(for: NSRange(location: loc, length: 0))
        var line = s.substring(with: lr)
        var delta = 0
        if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if dir > 0 {
                line = unit + line
                delta = (unit as NSString).length
            } else if line.hasPrefix("\t") {
                line.removeFirst()
                delta = -1
            } else {
                let n = min(unit == "\t" ? 4 : unit.count, line.prefix(while: { $0 == " " }).count)
                line.removeFirst(n)
                delta = -n
            }
        }
        if isFirst { firstDelta = delta; isFirst = false }
        out += line
        loc = NSMaxRange(lr)
    }
    let caret = max(first.range.location, sel.location + firstDelta)
    let select = sel.length == 0
        ? NSRange(location: caret, length: 0)
        : NSRange(location: range.location, length: (out as NSString).length)
    return Edit(range: range, text: out, select: select)
}

/// Enter inside a list item: start the next block.
func enterEdit(_ s: NSString, sel: NSRange, unit: String) -> Edit? {
    let li = lineInfo(s, sel.location)
    if !li.isItem { return enterOnPropertyLine(s, sel: sel, li: li) }
    let contentEnd = NSMaxRange(li.content)
    guard NSMaxRange(sel) <= contentEnd else { return nil }

    // Lines such as `key:: value` belong to this block, so a new block goes after them.
    var ownEnd = contentEnd
    var probe = NSMaxRange(li.range)
    var next: LineInfo?
    while probe < s.length {
        let n = lineInfo(s, probe)
        if !n.isBlank && !n.isItem && n.width > 0 {
            ownEnd = NSMaxRange(n.content)
            probe = NSMaxRange(n.range)
            continue
        }
        next = n
        break
    }
    let hasChild = next.map { $0.isItem && $0.width > li.width } ?? false
    let body = s.substring(with: NSRange(location: li.textStart, length: contentEnd - li.textStart))
    let bodyEmpty = body.trimmingCharacters(in: .whitespaces).isEmpty

    if bodyEmpty && ownEnd == contentEnd && !hasChild && sel.length == 0 {
        if li.task != nil {     // empty task: drop the checkbox first
            let text = li.lead + li.marker
            return Edit(range: li.content, text: text,
                        select: NSRange(location: li.content.location + (text as NSString).length, length: 0))
        }
        if !li.lead.isEmpty { return indentEdit(s, sel: sel, dir: -1, unit: unit) }
        return Edit(range: li.content, text: "", select: NSRange(location: li.content.location, length: 0))
    }

    let start = max(sel.location, li.textStart)
    let restFrom = max(NSMaxRange(sel), start)
    let rest = s.substring(with: NSRange(location: restFrom, length: contentEnd - restFrom))
    let cont = s.substring(with: NSRange(location: contentEnd, length: ownEnd - contentEnd))
    let lead = hasChild ? next!.lead : li.lead
    let marker = hasChild ? next!.marker : li.marker
    let prefix = lead + marker + (li.task != nil ? "[ ] " : "")
    let text = cont + "\n" + prefix + rest
    let caret = start + (cont as NSString).length + 1 + (prefix as NSString).length
    return Edit(range: NSRange(location: start, length: ownEnd - start), text: text,
                select: NSRange(location: caret, length: 0))
}

/// The block that starts on the line at `loc`: where its own lines end (text plus any
/// `key:: value` lines) and where everything nested under it ends. Nil for plain paragraphs.
func blockRanges(_ s: NSString, _ loc: Int) -> (line: LineInfo, ownEnd: Int, subEnd: Int)? {
    let li = lineInfo(s, loc)
    let text = s.substring(with: li.content)
    let head = RX.head.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    guard li.isItem || head != nil else { return nil }
    var ownEnd = NSMaxRange(li.content)
    var subEnd = ownEnd
    var probe = NSMaxRange(li.range)
    var own = li.isItem
    while probe < s.length {
        let n = lineInfo(s, probe)
        probe = NSMaxRange(n.range)
        if n.isBlank { own = false; continue }
        if let h = head {
            let t = s.substring(with: n.content)
            if let m = RX.head.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)),
               m.range(at: 1).length <= h.range(at: 1).length { break }
            subEnd = NSMaxRange(n.content)
            continue
        }
        guard n.width > li.width else { break }
        if own && !n.isItem { ownEnd = NSMaxRange(n.content) } else { own = false }
        subEnd = NSMaxRange(n.content)
    }
    return (li, ownEnd, max(ownEnd, subEnd))
}

/// Move a block, with everything nested under it, above its previous sibling or below its next one.
func moveEdit(_ s: NSString, sel: NSRange, dir: Int) -> Edit? {
    let li = lineInfo(s, sel.location)
    guard li.isItem, let b = blockRanges(s, li.range.location) else { return nil }
    let a = li.range.location
    let end = NSMaxRange(s.lineRange(for: NSRange(location: b.subEnd, length: 0)))
    func swapped(_ first: String, _ second: String) -> (String, Int) {
        var f = first, t = second
        if !t.hasSuffix("\n") { t += "\n"; if f.hasSuffix("\n") { f.removeLast() } }
        return (t + f, (t as NSString).length)
    }
    if dir < 0 {
        var p = a
        var start: Int?
        while p > 0 {
            let prev = lineInfo(s, p - 1)
            p = prev.range.location
            if prev.isBlank { continue }
            if prev.width < li.width { break }
            if prev.isItem && prev.width == li.width { start = p; break }
        }
        guard let ps = start else { return nil }
        let (text, _) = swapped(s.substring(with: NSRange(location: ps, length: a - ps)), s.substring(with: NSRange(location: a, length: end - a)))
        return Edit(range: NSRange(location: ps, length: end - ps), text: text,
                    select: NSRange(location: sel.location - (a - ps), length: sel.length))
    }
    guard end < s.length else { return nil }
    let next = lineInfo(s, end)
    guard next.isItem, next.width == li.width, let nb = blockRanges(s, end) else { return nil }
    let nextEnd = NSMaxRange(s.lineRange(for: NSRange(location: nb.subEnd, length: 0)))
    let (text, shift) = swapped(s.substring(with: NSRange(location: a, length: end - a)), s.substring(with: NSRange(location: end, length: nextEnd - end)))
    return Edit(range: NSRange(location: a, length: nextEnd - a), text: text,
                select: NSRange(location: sel.location + shift, length: sel.length))
}

/// Enter at the end of a `key:: value` line under a block: go to the next property,
/// or start the next block once the last one is filled in.
func enterOnPropertyLine(_ s: NSString, sel: NSRange, li: LineInfo) -> Edit? {
    guard !li.isBlank, li.width > 0, sel.length == 0, sel.location == NSMaxRange(li.content) else { return nil }
    var p = li.range.location
    var owner: LineInfo?
    while p > 0 {
        let prev = lineInfo(s, p - 1)
        p = prev.range.location
        if prev.isBlank { return nil }
        if prev.isItem { owner = prev; break }
        if prev.width == 0 { return nil }
    }
    guard let o = owner else { return nil }
    var lead = o.lead
    var marker = o.marker
    let nextStart = NSMaxRange(li.range)
    if nextStart < s.length && li.range.length > li.content.length {
        let n = lineInfo(s, nextStart)
        if !n.isBlank && !n.isItem && n.width > 0 {
            return Edit(range: NSRange(location: sel.location, length: 0), text: "",
                        select: NSRange(location: NSMaxRange(n.content), length: 0))
        }
        if n.isItem && n.width > o.width { lead = n.lead; marker = n.marker }
    }
    let text = "\n" + lead + marker + (o.task != nil ? "[ ] " : "")
    return Edit(range: NSRange(location: sel.location, length: 0), text: text,
                select: NSRange(location: sel.location + (text as NSString).length, length: 0))
}

/// The lines to add under a block so it carries every field of a supertag it does not have yet.
/// `caret` is where typing should continue: the first new field with no default.
func fieldInsertion(_ s: NSString, item li: LineInfo, fields: [(String, String)]) -> (at: Int, text: String, caret: Int)? {
    var ownEnd = NSMaxRange(li.content)
    var have = Set<String>()
    var probe = NSMaxRange(li.range)
    while probe < s.length {
        let n = lineInfo(s, probe)
        if n.isBlank || n.isItem || n.width == 0 { break }
        let line = s.substring(with: n.content)
        if let m = RX.propLine.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
            have.insert((line as NSString).substring(with: m.range(at: 1)).lowercased())
        }
        ownEnd = NSMaxRange(n.content)
        probe = NSMaxRange(n.range)
    }
    let missing = fields.filter { !have.contains($0.0.lowercased()) }
    guard !missing.isEmpty else { return nil }
    let pad = li.lead + String(repeating: " ", count: (li.marker as NSString).length)
    var text = ""
    var caret: Int?
    for (name, value) in missing {
        text += "\n" + pad + name + ":: " + value
        if caret == nil && value.isEmpty { caret = ownEnd + (text as NSString).length }
    }
    return (ownEnd, text, caret ?? ownEnd + (text as NSString).length)
}

/// Splits a note into its YAML frontmatter block (kept byte for byte) and its body.
func splitFront(_ text: String) -> (front: String, body: String) {
    let ns = text as NSString
    guard ns.hasPrefix("---"), ns.length > 3 else { return ("", text) }
    let close = ns.range(of: "\n---", options: [], range: NSRange(location: 3, length: ns.length - 3))
    guard close.location != NSNotFound else { return ("", text) }
    let end = NSMaxRange(ns.lineRange(for: NSRange(location: close.location + 1, length: 0)))
    return (ns.substring(to: end), ns.substring(from: end))
}

struct Prop {
    var key: String
    var value: String
    var list: [String]?
    var line: Int
    var editable: Bool
    var end: Int = 0        // last frontmatter line that belongs to this property
}

func unquote(_ v: String) -> String {
    let t = v.trimmingCharacters(in: .whitespaces)
    if t.count >= 2, let f = t.first, let l = t.last, f == l, f == "\"" || f == "'" {
        return String(t.dropFirst().dropLast())
    }
    return t
}

func parseProps(_ front: String) -> [Prop] {
    var out: [Prop] = []
    let lines = front.components(separatedBy: "\n")
    for (i, line) in lines.enumerated() where i > 0 {
        if line.hasPrefix("---") { break }
        let ns = line as NSString
        let all = NSRange(location: 0, length: ns.length)
        if let m = RX.fmKey.firstMatch(in: line, range: all) {
            let raw = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
            let v = raw.trimmingCharacters(in: .whitespaces)
            let plain = !(v.hasPrefix("|") || v.hasPrefix(">") || v.hasPrefix("[") || v.hasPrefix("{"))
            out.append(Prop(key: ns.substring(with: m.range(at: 1)), value: unquote(v), list: nil, line: i, editable: plain, end: i))
        } else if let m = RX.fmItem.firstMatch(in: line, range: all), !out.isEmpty {
            out[out.count - 1].list = (out[out.count - 1].list ?? []) + [unquote(ns.substring(with: m.range(at: 1)))]
            out[out.count - 1].end = i
        } else if !line.trimmingCharacters(in: .whitespaces).isEmpty, !out.isEmpty {
            out[out.count - 1].editable = false
            out[out.count - 1].end = i
        }
    }
    return out
}

/// Rewrites one `key: value` line of the frontmatter and nothing else.
func setProp(_ front: String, _ prop: Prop, _ value: String) -> String {
    var lines = front.components(separatedBy: "\n")
    guard prop.line < lines.count else { return front }
    var v = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let special = v.first.map { "[]{}&*!|>'\"%@`#,?:-".contains($0) } ?? false
    if !v.isEmpty && (special || v.contains(": ") || v.contains(" #")) {
        v = "\"" + v.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    lines[prop.line] = v.isEmpty ? "\(prop.key):" : "\(prop.key): \(v)"
    return lines.joined(separator: "\n")
}

/// Every block in a note that carries an Obsidian block id (`… ^id`), as id → text.
func blockTexts(in text: String) -> [String: String] {
    var out: [String: String] = [:]
    for line in text.components(separatedBy: "\n") where line.contains("^") {
        let ns = line as NSString
        guard let m = RX.blockId.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
        let info = lineInfo(ns, 0)
        let start = min(info.textStart, m.range.location)
        let body = ns.substring(with: NSRange(location: start, length: m.range.location - start))
        out[ns.substring(with: m.range(at: 1))] = body.trimmingCharacters(in: .whitespaces)
    }
    return out
}

/// The values typed into a list property: its wikilinks when it is all links, else comma-separated text.
func listValues(_ typed: String) -> (values: [String], allLinks: Bool) {
    let ns = typed as NSString
    let links = RX.link.matches(in: typed, range: NSRange(location: 0, length: ns.length))
    var rest = typed
    for m in links.reversed() { rest = (rest as NSString).replacingCharacters(in: m.range, with: "") }
    if !links.isEmpty && rest.trimmingCharacters(in: CharacterSet(charactersIn: ", \t")).isEmpty {
        return (links.map { ns.substring(with: $0.range) }, true)
    }
    return (typed.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, false)
}

/// Rewrites one list property as `key:` followed by one quoted `- "value"` line per value.
func setListProp(_ front: String, _ prop: Prop, _ values: [String]) -> String {
    var lines = front.components(separatedBy: "\n")
    guard prop.line < lines.count, prop.end < lines.count, prop.end >= prop.line else { return front }
    let items = values.map { "  - \"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
    lines.replaceSubrange(prop.line...prop.end, with: ["\(prop.key):"] + items)
    return lines.joined(separator: "\n")
}

func randomBlockId() -> String {
    let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    return String((0..<6).map { _ in letters.randomElement()! })
}

/// Gives the first line matching `raw` a block id if it has none. Returns the new text and the id.
func ensureBlockId(in text: String, raw: String) -> (text: String, id: String)? {
    var lines = text.components(separatedBy: "\n")
    guard let i = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == raw }) else { return nil }
    let line = lines[i]
    let bare = line.hasSuffix("\r") ? String(line.dropLast()) : line
    if let m = RX.blockId.firstMatch(in: bare, range: NSRange(location: 0, length: (bare as NSString).length)) {
        return (text, (bare as NSString).substring(with: m.range(at: 1)))
    }
    let id = randomBlockId()
    lines[i] = bare.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) + " ^" + id + (line.hasSuffix("\r") ? "\r" : "")
    return (lines.joined(separator: "\n"), id)
}

/// Sets `key:: value` on the block whose first line reads `raw`: replaces the value if the
/// block already has that field, otherwise adds the line after the block's other fields.
func setBlockField(in text: String, raw: String, key: String, value: String) -> String? {
    var lines = text.components(separatedBy: "\n")
    guard let i = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == raw }) else { return nil }
    let info = lineInfo(lines[i] as NSString, 0)
    guard info.isItem else { return nil }
    var last = i
    var j = i + 1
    while j < lines.count {
        let ns = lines[j] as NSString
        let li = lineInfo(ns, 0)
        if li.isBlank || li.isItem || li.width == 0 { break }
        if let m = RX.propLine.firstMatch(in: lines[j], range: NSRange(location: 0, length: ns.length)),
           ns.substring(with: m.range(at: 1)).lowercased() == key.lowercased() {
            let head = ns.substring(to: m.range(at: 2).location)
            lines[j] = (head.hasSuffix(" ") ? head : head + " ") + value
            return lines.joined(separator: "\n")
        }
        last = j
        j += 1
    }
    let pad = info.lead + String(repeating: " ", count: (info.marker as NSString).length)
    lines.insert(pad + key + ":: " + value, at: last + 1)
    return lines.joined(separator: "\n")
}

/// "Mon 30 Nov 2026 · in 2 days" for an ISO day.
func friendlyDay(_ iso: String) -> String {
    let parse = DateFormatter()
    parse.locale = Locale(identifier: "en_US_POSIX")
    parse.dateFormat = "yyyy-MM-dd"
    guard let date = parse.date(from: iso), let today = parse.date(from: isoDay(offset: 0)) else { return iso }
    let show = DateFormatter()
    show.locale = Locale(identifier: "en_GB")
    show.dateFormat = "EEE d MMM yyyy"
    let days = Calendar.current.dateComponents([.day], from: today, to: date).day ?? 0
    let relative = days == 0 ? "today" : days == 1 ? "tomorrow" : days == -1 ? "yesterday" : days > 0 ? "in \(days) days" : "\(-days) days ago"
    return show.string(from: date) + " · " + relative
}

func isoDay(offset: Int) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date())
}

func linkTarget(_ raw: String) -> String {
    var t = raw
    if let i = t.firstIndex(where: { $0 == "#" || $0 == "^" }) { t = String(t[..<i]) }
    return (t.components(separatedBy: "/").last ?? t).trimmingCharacters(in: .whitespaces)
}

// MARK: - Self test

func applyEdit(_ text: String, _ e: Edit?) -> String {
    guard let e = e else { return text }
    return (text as NSString).replacingCharacters(in: e.range, with: e.text)
}

// MARK: - Queries

/// A `{{query …}}` split into its parts. `segments` holds the loose words around the `key::` markers:
/// segments[0] comes before the first key, segments[i] sits between key i-1 and key i, and the last
/// one follows the last key. A segment after a key starts with that key's value.
struct ParsedQuery {
    var tags: [String] = []
    var openOnly = false
    var keys: [String] = []
    var segments: [[String]] = [[]]
}

func parseQuery(_ text: String) -> ParsedQuery {
    var q = ParsedQuery()
    let spaced = text.lowercased().replacingOccurrences(of: "::", with: ":: ") as NSString
    let token = rx("\"([^\"]*)\"|[^\\s\"]+")
    for m in token.matches(in: spaced as String, range: NSRange(location: 0, length: spaced.length)) {
        if m.range(at: 1).location != NSNotFound {            // a quoted phrase stays one piece
            q.segments[q.segments.count - 1].append(spaced.substring(with: m.range(at: 1)))
            continue
        }
        let t = spaced.substring(with: m.range)
        if t.hasSuffix("::"), t.count > 2 {
            q.keys.append(String(t.dropLast(2)))
            q.segments.append([])
        } else if t.hasPrefix("#"), t.count > 1 {
            q.tags.append(String(t.dropFirst()))
        } else if q.keys.isEmpty, t == "todo" || t == "task" || t == "tasks" {
            q.openOnly = true
        } else {
            q.segments[q.segments.count - 1].append(t)
        }
    }
    return q
}

/// Whether a block passes the query's field filters and loose words. `line` is the block's line and
/// `props` its fields, both lowercased keys. Values and field names may be several words long:
/// a key takes as many of the words in front of it as make a real field name, and a value takes as
/// many of the words behind it as the field really contains. Whatever is left must appear in the line.
func queryMatches(_ q: ParsedQuery, line: String, props: [String: String]) -> Bool {
    var segs = q.segments
    for (i, short) in q.keys.enumerated() {
        var key = short
        for n in stride(from: segs[i].count, through: 1, by: -1) {
            let long = (segs[i].suffix(n) + [short]).joined(separator: " ")
            if props[long] != nil { key = long; segs[i].removeLast(n); break }
        }
        guard let value = props[key]?.lowercased() else { return false }
        let after = segs[i + 1]
        if after.isEmpty { continue }
        var taken = 0
        for n in stride(from: after.count, through: 1, by: -1) where value.contains(after.prefix(n).joined(separator: " ")) {
            taken = n
            break
        }
        if taken == 0 { return false }
        segs[i + 1] = Array(after.dropFirst(taken))
    }
    let low = line.lowercased()
    return segs.allSatisfy { $0.allSatisfy { low.contains($0) } }
}

/// Adds `line` as the last entry of the section under a heading whose title is one of `headings`
/// (compared without case, apostrophes or trailing punctuation). Only that one line is added.
/// With no such heading: appended to the end when `appendIfMissing`, otherwise nil.
func insertUnderHeading(_ text: String, headings: [String], line: String, appendIfMissing: Bool) -> String? {
    func norm(_ t: String) -> String {
        t.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " :#\t"))
    }
    let wanted = Set(headings.map(norm))
    var lines = text.components(separatedBy: "\n")
    var fence = false
    var at: Int?
    for (i, l) in lines.enumerated() {
        let t = l.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("```") { fence.toggle(); continue }
        if !fence, t.hasPrefix("#"), t.drop(while: { $0 == "#" }).hasPrefix(" "), wanted.contains(norm(String(t.drop(while: { $0 == "#" })))) { at = i; break }
    }
    guard let h = at else {
        guard appendIfMissing else { return nil }
        if text.isEmpty { return line + "\n" }
        return text + (text.hasSuffix("\n") ? "" : "\n") + line + "\n"
    }
    // The section runs to the next heading. The new line goes after its last line that has text.
    var end = lines.count
    fence = false
    for i in (h + 1)..<lines.count {
        let t = lines[i].trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("```") { fence.toggle(); continue }
        if !fence, t.hasPrefix("#"), t.drop(while: { $0 == "#" }).hasPrefix(" ") { end = i; break }
    }
    var last = h
    for i in (h + 1)..<end where !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { last = i }
    lines.insert(line, at: last + 1)
    if last + 1 == lines.count - 1 { lines.append("") }      // keep the file ending in a line break
    return lines.joined(separator: "\n")
}

/// The folder a template most likely files into: the only folder whose name contains the
/// template's first word ("Meeting template" -> "4. Meeting Notes"). Nil when none or several match.
func guessTemplateFolder(template: String, folders: [String]) -> String? {
    var word = (template.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).first { !$0.isEmpty }) ?? ""
    if word.hasSuffix("s") { word = String(word.dropLast()) }
    guard word.count >= 4, word != "templat", word != "daily", word != "note" else { return nil }
    let hits = folders.filter { ($0.components(separatedBy: "/").last ?? "").lowercased().contains(word) && !$0.lowercased().hasSuffix("templates") }
    return hits.count == 1 ? hits[0] : nil
}

/// "photo.png" -> "photo 2.png" when the name is taken.
func freeFileName(_ name: String, taken: (String) -> Bool) -> String {
    guard taken(name) else { return name }
    let ext = (name as NSString).pathExtension
    let base = (name as NSString).deletingPathExtension
    var n = 2
    while taken(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)") { n += 1 }
    return ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
}

/// The frontmatter a blank note starts with, from a list such as "Date, Category, Related".
func blankNoteText(props: String, today: String) -> String {
    let keys = props.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard !keys.isEmpty else { return "- " }
    return "---\n" + keys.map { $0.lowercased() == "date" ? "\($0): \(today)" : "\($0):" }.joined(separator: "\n") + "\n---\n- "
}

func runSelfTest() -> Bool {
    var failed = 0
    func check(_ name: String, _ got: String, _ want: String) {
        if got != want {
            failed += 1
            print("FAIL \(name)\n  got:  \(got.debugDescription)\n  want: \(want.debugDescription)")
        }
    }
    func enter(_ t: String, _ at: Int) -> String {
        applyEdit(t, enterEdit(t as NSString, sel: NSRange(location: at, length: 0), unit: "\t"))
    }
    func tab(_ t: String, _ at: Int, _ dir: Int) -> String {
        applyEdit(t, indentEdit(t as NSString, sel: NSRange(location: at, length: 0), dir: dir, unit: "\t"))
    }
    check("new sibling", enter("- a", 3), "- a\n- ")
    check("first child when it has children", enter("- a\n\t- b", 3), "- a\n\t- \n\t- b")
    check("new block goes after its properties", enter("- a\n  k:: v\n- c", 3), "- a\n  k:: v\n- \n- c")
    check("split", enter("- hello world", 7), "- hello\n-  world")
    check("split keeps properties on the first", enter("- ab\n  k:: v", 3), "- a\n  k:: v\n- b")
    check("task continues as task", enter("- [ ] a", 7), "- [ ] a\n- [ ] ")
    check("empty task drops checkbox", enter("- [ ] ", 6), "- ")
    check("empty nested bullet outdents", enter("- a\n\t- ", 7), "- a\n- ")
    check("empty top bullet clears", enter("- a\n- ", 6), "- a\n")
    check("indent carries children", tab("- a\n- b\n\t- c", 6, 1), "- a\n\t- b\n\t\t- c")
    check("first block cannot indent", tab("- a\n- b", 2, 1), "- a\n- b")
    check("cannot indent past parent", tab("- a\n\t- b", 6, 1), "- a\n\t- b")
    check("outdent", tab("- a\n\t- b\n\t\t- c\n- d", 6, -1), "- a\n- b\n\t- c\n- d")
    check("outdent spaces", applyEdit("- a\n  - b", indentEdit("- a\n  - b" as NSString, sel: NSRange(location: 8, length: 0), dir: -1, unit: "  ")), "- a\n- b")
    check("paragraph is left alone", enter("plain text", 5), "plain text")
    check("enter after last property starts a block", enter("- a\n  k:: v", 11), "- a\n  k:: v\n- ")
    check("enter between properties adds nothing", enter("- a\n  k:: v\n  j:: w", 11), "- a\n  k:: v\n  j:: w")
    let tagged = "\t- call #meeting\n\t  status:: Done\n- next" as NSString
    let ins = fieldInsertion(tagged, item: lineInfo(tagged, 3), fields: [("owner", ""), ("status", "Open"), ("due", "")])
    check("supertag adds only missing fields", ins.map { tagged.replacingCharacters(in: NSRange(location: $0.at, length: 0), with: $0.text) } ?? "",
          "\t- call #meeting\n\t  status:: Done\n\t  owner:: \n\t  due:: \n- next")
    check("caret lands on first empty field", ins.map { "\($0.caret - $0.at)" } ?? "", "12")

    let note = "---\nDate: 2026-11-28\nCategory:\n  - \"[[Meeting]]\"\nMood:\n---\n- body\n"
    let (front, body) = splitFront(note)
    check("split rejoins exactly", front + body, note)
    check("body", body, "- body\n")
    let props = parseProps(front)
    check("prop count", "\(props.count)", "3")
    check("list prop", props.count > 1 ? (props[1].list ?? []).joined(separator: ",") : "", "[[Meeting]]")
    if props.count > 2 {
        check("set prop touches one line", setProp(front, props[2], "7"),
              "---\nDate: 2026-11-28\nCategory:\n  - \"[[Meeting]]\"\nMood: 7\n---\n")
        check("clear prop", setProp(front, props[0], ""),
              "---\nDate:\nCategory:\n  - \"[[Meeting]]\"\nMood:\n---\n")
    }
    check("link target", linkTarget("folder/Note#^abc"), "Note")
    let card = "- a\n\t- call #meeting\n\t  status:: Open\n\t  due:: x\n- c"
    check("field value replaced in place", setBlockField(in: card, raw: "- call #meeting", key: "Status", value: "Done") ?? "",
          "- a\n\t- call #meeting\n\t  status:: Done\n\t  due:: x\n- c")
    check("missing field added after the others", setBlockField(in: card, raw: "- call #meeting", key: "owner", value: "[[Ann]]") ?? "",
          "- a\n\t- call #meeting\n\t  status:: Open\n\t  due:: x\n\t  owner:: [[Ann]]\n- c")
    check("field added to a block with none", setBlockField(in: "- a\n- c", raw: "- a", key: "status", value: "Open") ?? "", "- a\n  status:: Open\n- c")
    let withId = ensureBlockId(in: "- a\n\t- target line\n- c\n", raw: "- target line")
    check("block id is appended to its line only", withId.map { $0.text.replacingOccurrences(of: $0.id, with: "ID") } ?? "", "- a\n\t- target line ^ID\n- c\n")
    check("existing block id is reused", ensureBlockId(in: "- x ^abc123\n", raw: "- x ^abc123").map { $0.id + "|" + $0.text } ?? "", "abc123|- x ^abc123\n")
    func move(_ t: String, _ at: Int, _ dir: Int) -> String {
        applyEdit(t, moveEdit(t as NSString, sel: NSRange(location: at, length: 0), dir: dir))
    }
    check("move block up with children", move("- a\n- b\n\t- c\n- d", 6, -1), "- b\n\t- c\n- a\n- d")
    check("move block down past last", move("- a\n- b\n\t- c\n- d", 6, 1), "- a\n- d\n- b\n\t- c")
    check("first block cannot move up", move("- a\n- b", 2, -1), "- a\n- b")
    check("child stays under its parent", move("- a\n\t- b\n- c", 7, 1), "- a\n\t- b\n- c")
    let tree = "- a\n  k:: v\n\t- b\n\t\t- c\n- d" as NSString
    check("block ranges", blockRanges(tree, 0).map { "\($0.ownEnd),\($0.subEnd)" } ?? "", "11,22")
    check("heading section", blockRanges("## H\n- a\n\n### sub\n- b\n## next" as NSString, 0).map { "\($0.subEnd)" } ?? "", "21")
    if props.count > 1 {
        check("set list prop", setListProp(front, props[1], ["[[A]]", "[[B c]]"]),
              "---\nDate: 2026-11-28\nCategory:\n  - \"[[A]]\"\n  - \"[[B c]]\"\nMood:\n---\n")
        check("clear list prop", setListProp(front, props[1], []), "---\nDate: 2026-11-28\nCategory:\nMood:\n---\n")
    }
    check("list values links", listValues("[[A]], [[B, c]]").values.joined(separator: "|"), "[[A]]|[[B, c]]")
    check("list values text", listValues("one, two").values.joined(separator: "|"), "one|two")
    let refLine = "- see ![[My note#^a1b2]] here"
    let rm = RX.blockRef.firstMatch(in: refLine, range: NSRange(location: 0, length: (refLine as NSString).length))
    check("block ref page", rm.map { (refLine as NSString).substring(with: $0.range(at: 1)) } ?? "", "My note")
    check("block ref id", rm.map { (refLine as NSString).substring(with: $0.range(at: 2)) } ?? "", "a1b2")
    check("block text", blockTexts(in: "- [ ] Call them **today** ^x9\n\t- other\nplain para ^p1\n")["x9"] ?? "", "Call them **today**")
    check("block text para", blockTexts(in: "plain para ^p1\n")["p1"] ?? "", "plain para")
    func qm(_ query: String, _ line: String, _ props: [String: String]) -> String {
        String(queryMatches(parseQuery(query), line: line, props: props))
    }
    let qp = ["status": "In progress", "next step": "map their 6 inboxes", "owner": "[[Tomas Reyes]]"]
    check("query one word", qm("#f status:: progress", "- a #f", qp), "true")
    check("query two words", qm("#f status:: In progress", "- a #f", qp), "true")
    check("query quoted", qm("#f status:: \"In progress\"", "- a #f", qp), "true")
    check("query wrong value", qm("#f status:: Done", "- a #f", qp), "false")
    check("query value then word", qm("#f status:: In progress inbox", "- shared inbox #f", qp), "true")
    check("query value then missing word", qm("#f status:: In progress billing", "- shared inbox #f", qp), "false")
    check("query two word key", qm("#f next step:: map their", "- a #f", qp), "true")
    check("query two filters", qm("#f status:: In progress owner:: tomas", "- a #f", qp), "true")
    check("query two filters one wrong", qm("#f status:: In progress owner:: priya", "- a #f", qp), "false")
    check("query no space", qm("#f status::progress", "- a #f", qp), "true")
    check("query missing field", qm("#f due:: 2026", "- a #f", qp), "false")
    check("query words only", qm("shared inbox", "- shared inbox #f", [:]), "true")
    check("query todo flag", String(parseQuery("todo bank").openOnly), "true")
    let daily = "---\nSleep:\n---\n### Daily Log\n___\n- wrote\n\n### Tasks\n___\n- [ ] a\n\n### Todays notes\n"
    check("capture under Tasks", insertUnderHeading(daily, headings: ["Tasks"], line: "- [ ] b", appendIfMissing: true) ?? "nil",
          "---\nSleep:\n---\n### Daily Log\n___\n- wrote\n\n### Tasks\n___\n- [ ] a\n- [ ] b\n\n### Todays notes\n")
    check("link under empty last section", insertUnderHeading(daily, headings: ["Today's notes", "Todays notes"], line: "- [[N]]", appendIfMissing: false) ?? "nil",
          daily + "- [[N]]\n")
    check("no heading, no append", insertUnderHeading("- a\n", headings: ["Todays notes"], line: "- [[N]]", appendIfMissing: false) ?? "nil", "nil")
    check("no heading, append", insertUnderHeading("- a", headings: ["Tasks"], line: "- [ ] b", appendIfMissing: true) ?? "nil", "- a\n- [ ] b\n")
    check("heading in code fence ignored", insertUnderHeading("```\n### Tasks\n```\n", headings: ["Tasks"], line: "- x", appendIfMissing: false) ?? "nil", "nil")
    check("template folder guess", guessTemplateFolder(template: "Meeting template", folders: ["3. Daily Notes", "4. Meeting Notes", "5. Notes"]) ?? "nil", "4. Meeting Notes")
    check("template folder guess plural", guessTemplateFolder(template: "People template", folders: ["2. Resources/People folder", "5. Notes"]) ?? "nil", "2. Resources/People folder")
    check("template folder guess ambiguous", guessTemplateFolder(template: "Meeting template", folders: ["Meetings", "Old meetings"]) ?? "nil", "nil")
    check("free file name", freeFileName("a.png", taken: { ["a.png", "a 2.png"].contains($0) }), "a 3.png")
    check("blank note text", blankNoteText(props: "Date, Category", today: "2026-11-30"), "---\nDate: 2026-11-30\nCategory:\n---\n- ")
    check("blank note without properties", blankNoteText(props: " ", today: "2026-11-30"), "- ")
    print(failed == 0 ? "selftest: all checks passed" : "selftest: \(failed) failed")
    return failed == 0
}
