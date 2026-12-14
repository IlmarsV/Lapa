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
    static let baseEmbed = rx("!\\[\\[([^\\]\\|\\n]+?\\.base(?:#[^\\]\\|\\n]*)?)(?:\\|[^\\]\\n]*)?\\]\\]")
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

/// Enter on a plain paragraph or a heading: the next line starts a bullet, as in an outliner.
/// Not inside a code block, a table, a quote or a divider, and not from the very start of the line.
func enterStartsBullet(_ s: NSString, sel: NSRange, li: LineInfo) -> Edit? {
    let contentEnd = NSMaxRange(li.content)
    guard !li.isItem, !li.isBlank, li.width == 0, sel.location > li.content.location, NSMaxRange(sel) <= contentEnd else { return nil }
    let t = s.substring(with: li.content).trimmingCharacters(in: .whitespaces)
    for start in ["|", ">", "```", "~~~", "---", "___", "***", "$$", "{{", "<"] where t.hasPrefix(start) { return nil }
    var fence = false, p = 0
    while p < li.range.location {
        let line = s.lineRange(for: NSRange(location: p, length: 0))
        if s.substring(with: line).trimmingCharacters(in: .whitespaces).hasPrefix("```") { fence.toggle() }
        p = NSMaxRange(line)
    }
    guard !fence else { return nil }
    var from = NSMaxRange(sel)
    while from < contentEnd, s.character(at: from) == 32 { from += 1 }      // the space the line was split at
    let rest = s.substring(with: NSRange(location: from, length: contentEnd - from))
    return Edit(range: NSRange(location: sel.location, length: contentEnd - sel.location), text: "\n- " + rest,
                select: NSRange(location: sel.location + 3, length: 0))
}

/// Puts a mark (`**`, `*`, `~~`, `==`, a backtick, `[[ ]]`) around the selection, or takes it off when it is already there.
/// With nothing selected it leaves an empty pair with the caret inside.
/// A selection that takes in a bullet, a checkbox, a heading's `#` or a line ending is marked line by line, around the
/// words only: the marks never swallow what makes the line a bullet, and never run over a line break.
func wrapEdit(_ s: NSString, sel: NSRange, open: String, close: String) -> Edit {
    let o = (open as NSString).length, c = (close as NSString).length
    func has(_ at: Int, _ text: String) -> Bool {
        let n = (text as NSString).length
        return at >= 0 && at + n <= s.length && s.substring(with: NSRange(location: at, length: n)) == text
    }
    // A single `*` beside another `*` is the edge of bold, not italic.
    func lone(_ at: Int, _ text: String, outer: Int) -> Bool {
        guard has(at, text) else { return false }
        guard text == "*" else { return true }
        let two = outer >= 0 && outer < s.length && s.character(at: outer) == 42
        let three = two && (outer < at ? outer - 1 >= 0 && s.character(at: outer - 1) == 42 : outer + 1 < s.length && s.character(at: outer + 1) == 42)
        return !two || three
    }
    if sel.length == 0 {
        return Edit(range: sel, text: open + close, select: NSRange(location: sel.location + o, length: 0))
    }
    // The words of each selected line: after the bullet, checkbox, heading or quote mark, before a trailing block id.
    var parts: [NSRange] = []
    var loc = sel.location
    while loc < NSMaxRange(sel) {
        let li = lineInfo(s, loc)
        let line = s.substring(with: li.content) as NSString
        var from = li.isItem ? li.textStart : li.content.location + (li.lead as NSString).length
        if !li.isItem, let m = RX.head.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)) {
            from = li.content.location + NSMaxRange(m.range)
        } else if !li.isItem {
            while from < NSMaxRange(li.content), s.character(at: from) == 62 || s.character(at: from) == 32 { from += 1 }      // "> "
        }
        var to = NSMaxRange(li.content)
        if let m = RX.blockId.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)) { to = li.content.location + m.range.location }
        var a = max(from, sel.location), b = min(to, NSMaxRange(sel))
        while a < b, s.character(at: a) == 32 || s.character(at: a) == 9 { a += 1 }
        while b > a, s.character(at: b - 1) == 32 || s.character(at: b - 1) == 9 { b -= 1 }
        if b > a { parts.append(NSRange(location: a, length: b - a)) }
        let next = NSMaxRange(li.range)
        if next <= loc { break }
        loc = next
    }
    guard !parts.isEmpty else { return Edit(range: NSRange(location: sel.location, length: 0), text: "", select: sel) }
    // How each part is marked now: 1 = marks just outside the selection, 2 = marks at the edges inside it, 0 = not marked.
    func state(_ r: NSRange) -> Int {
        if lone(r.location - o, open, outer: r.location - o - 1), lone(NSMaxRange(r), close, outer: NSMaxRange(r) + c) { return 1 }
        let inner = s.substring(with: r)
        if r.length >= o + c, inner.hasPrefix(open), inner.hasSuffix(close), open != "*" || !inner.hasPrefix("**") || inner.hasPrefix("***") { return 2 }
        return 0
    }
    let states = parts.map(state)
    let remove = !states.contains(0)
    // Work on the stretch from the first part to the last, back to front so earlier places stay put.
    let first = parts[0].location - (remove && states[0] == 1 ? o : 0)
    let lastPart = parts[parts.count - 1]
    let end = NSMaxRange(lastPart) + (remove && states[states.count - 1] == 1 ? c : 0)
    var out = s.substring(with: NSRange(location: first, length: end - first)) as NSString
    var newStart = 0, newEnd = 0
    for (i, r) in parts.enumerated().reversed() {
        let a = r.location - first
        var startShift = 0
        if remove, states[i] == 1 {
            out = out.replacingCharacters(in: NSRange(location: a + r.length, length: c), with: "") as NSString
            out = out.replacingCharacters(in: NSRange(location: a - o, length: o), with: "") as NSString
            startShift = -o
            if i == parts.count - 1 { newEnd = a - o + r.length }
        } else if remove {
            out = out.replacingCharacters(in: NSRange(location: a + r.length - c, length: c), with: "") as NSString
            out = out.replacingCharacters(in: NSRange(location: a, length: o), with: "") as NSString
            if i == parts.count - 1 { newEnd = a + r.length - o - c }
        } else if states[i] == 0 {
            out = out.replacingCharacters(in: NSRange(location: a + r.length, length: 0), with: close) as NSString
            out = out.replacingCharacters(in: NSRange(location: a, length: 0), with: open) as NSString
            startShift = o
            if i == parts.count - 1 { newEnd = a + o + r.length }
        } else if i == parts.count - 1 {
            newEnd = a + r.length
        }
        if i == 0 { newStart = a + startShift }
        else if i < parts.count - 1 || true {
            // Everything changed in this part moves the end of the selection, which was measured from the last part.
            let grew = remove ? -(o + c) : (states[i] == 0 ? o + c : 0)
            if i != parts.count - 1 { newEnd += grew }
        }
    }
    if parts.count > 1 {    // the first part's own change moves the end too
        newEnd += remove ? -(o + c) : (states[0] == 0 ? o + c : 0)
    }
    return Edit(range: NSRange(location: first, length: end - first), text: out as String,
                select: NSRange(location: first + newStart, length: max(0, newEnd - newStart)))
}

/// The checkbox of the line at the caret, one step on: no box -> `[ ]` -> `[x]` -> no box. A plain line becomes a bullet first.
func taskEdit(_ s: NSString, sel: NSRange) -> Edit {
    let li = lineInfo(s, sel.location)
    func moved(_ at: Int, _ by: Int) -> NSRange { NSRange(location: max(at, sel.location + (sel.location >= at ? by : 0)), length: 0) }
    if !li.isItem {
        let at = li.content.location + (li.lead as NSString).length
        return Edit(range: NSRange(location: at, length: 0), text: "- [ ] ", select: moved(at, 6))
    }
    let box = li.content.location + (li.lead as NSString).length + (li.marker as NSString).length
    guard let task = li.task else { return Edit(range: NSRange(location: box, length: 0), text: "[ ] ", select: moved(box, 4)) }
    let n = (task as NSString).length
    if task.hasPrefix("[ ]") { return Edit(range: NSRange(location: box + 1, length: 1), text: "x", select: sel) }
    let caret = sel.location <= box ? sel.location : max(box, sel.location - n)
    return Edit(range: NSRange(location: box, length: n), text: "", select: NSRange(location: caret, length: 0))
}

/// Enter inside a list item: start the next block.
func enterEdit(_ s: NSString, sel: NSRange, unit: String, bullets: Bool = true) -> Edit? {
    let li = lineInfo(s, sel.location)
    if !li.isItem {
        return enterOnQuoteLine(s, sel: sel, li: li) ?? enterOnPropertyLine(s, sel: sel, li: li)
            ?? (bullets ? enterStartsBullet(s, sel: sel, li: li) : nil)
    }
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
/// Enter on a `>` line keeps the quote or callout going. From the end of a callout's title it steps into
/// the empty body line under it, and on an empty quote line it leaves the block, as Obsidian does.
func enterOnQuoteLine(_ s: NSString, sel: NSRange, li: LineInfo) -> Edit? {
    let line = s.substring(with: li.content) as NSString
    let local = NSRange(location: 0, length: line.length)
    guard let mark = RX.quoteMark.firstMatch(in: line as String, range: local) else { return nil }
    let contentEnd = NSMaxRange(li.content)
    guard NSMaxRange(sel) <= contentEnd else { return nil }
    let markEnd = li.content.location + NSMaxRange(mark.range(at: 1))
    func isEmptyQuote(_ text: NSString) -> Bool {
        guard let m = RX.quoteMark.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) else { return false }
        return text.substring(from: NSMaxRange(m.range)).trimmingCharacters(in: .whitespaces).isEmpty
    }
    var start = max(sel.location, markEnd)
    if let title = RX.callout.firstMatch(in: line as String, range: local) {
        start = max(start, li.content.location + title.range(at: 2).location)     // never split inside `[!type]`
        let nextStart = NSMaxRange(li.range)
        if sel.length == 0, sel.location == contentEnd, nextStart < s.length, li.range.length > li.content.length {
            let next = lineInfo(s, nextStart)
            if isEmptyQuote(s.substring(with: next.content) as NSString) {
                return Edit(range: NSRange(location: sel.location, length: 0), text: "",
                            select: NSRange(location: NSMaxRange(next.content), length: 0))
            }
        }
    } else if sel.length == 0, isEmptyQuote(line) {
        // Obsidian reads a line straight under a quote as part of it, so leaving the block also leaves a blank line.
        var text = li.lead
        if li.range.location > 0,
           RX.quoteMark.firstMatch(in: s.substring(with: lineInfo(s, li.range.location - 1).content), range: NSRange(location: 0, length: lineInfo(s, li.range.location - 1).content.length)) != nil {
            text = li.lead + "\n" + li.lead
        }
        return Edit(range: li.content, text: text, select: NSRange(location: li.content.location + (text as NSString).length, length: 0))
    }
    let restFrom = max(NSMaxRange(sel), start)
    let prefix = li.lead + "> "
    let text = "\n" + prefix + s.substring(with: NSRange(location: restFrom, length: contentEnd - restFrom))
    return Edit(range: NSRange(location: start, length: contentEnd - start), text: text,
                select: NSRange(location: start + 1 + (prefix as NSString).length, length: 0))
}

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

/// A line of a note as a short preview: without the marks that only mean something to markdown.
func plainPreview(_ line: String) -> String {
    var t = line
    let ns = t as NSString
    for m in RX.link.matches(in: t, range: NSRange(location: 0, length: ns.length)).reversed() {
        let shown = m.range(at: 2).location != NSNotFound ? String((t as NSString).substring(with: m.range(at: 2)).dropFirst())
                                                          : (t as NSString).substring(with: m.range(at: 1))
        t = (t as NSString).replacingCharacters(in: m.range, with: shown)
    }
    for mark in ["**", "__", "==", "~~", "`"] { t = t.replacingOccurrences(of: mark, with: "") }
    return t.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
}

/// The value being typed in a property field: the part after the last comma that is not inside a `[[link]]`.
/// `start` is where it begins (UTF-16), `query` is it without spaces or link brackets.
func propSegment(_ typed: String) -> (start: Int, query: String) {
    let ns = typed as NSString
    var depth = 0, start = 0, i = 0
    while i < ns.length {
        let c = ns.character(at: i)
        let pair = i + 1 < ns.length ? ns.character(at: i + 1) : 0
        if c == 91, pair == 91 { depth += 1; i += 2; continue }               // [[
        if c == 93, pair == 93 { depth = max(0, depth - 1); i += 2; continue }  // ]]
        if c == 44, depth == 0 { start = i + 1 }                                // ,
        i += 1
    }
    while start < ns.length, ns.character(at: start) == 32 { start += 1 }
    var q = ns.substring(from: start).trimmingCharacters(in: .whitespaces)
    if q.hasPrefix("[[") { q = String(q.dropFirst(2)) }
    if q.hasSuffix("]]") { q = String(q.dropLast(2)) }
    return (start, q)
}

/// For a property whose values are links in the rest of the vault: plain words become `[[links]]`.
func linkified(_ values: [String]) -> [String] {
    values.map { $0.hasPrefix("[[") && $0.hasSuffix("]]") ? $0 : "[[" + $0 + "]]" }
}

/// Rewrites one list property as `key:` followed by one quoted `- "value"` line per value.
func setListProp(_ front: String, _ prop: Prop, _ values: [String]) -> String {
    var lines = front.components(separatedBy: "\n")
    guard prop.line < lines.count, prop.end < lines.count, prop.end >= prop.line else { return front }
    let items = values.map { "  - \"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
    lines.replaceSubrange(prop.line...prop.end, with: ["\(prop.key):"] + items)
    return lines.joined(separator: "\n")
}

/// A property name as typed -> the name to write, or nil when it cannot be a YAML key here.
func cleanPropKey(_ typed: String) -> String? {
    let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = key.first, !key.contains(":"), !key.contains("\n"), !"#-[]{}&*!|>'\"%@`?,".contains(first) else { return nil }
    return key
}

/// Adds an empty `key:` as the last property, creating the frontmatter block if the note has none.
/// Nil when the name is not usable or the note already has that property.
func addProp(_ front: String, key typed: String) -> String? {
    guard let key = cleanPropKey(typed), !parseProps(front).contains(where: { $0.key.lowercased() == key.lowercased() }) else { return nil }
    if front.isEmpty { return "---\n\(key):\n---\n" }
    var lines = front.components(separatedBy: "\n")
    guard let close = lines.indices.last(where: { $0 > 0 && lines[$0].hasPrefix("---") }) else { return nil }
    lines.insert(key + (lines[0].hasSuffix("\r") ? ":\r" : ":"), at: close)
    return lines.joined(separator: "\n")
}

/// Renames a property on its own line; its value and any list items under it are left as they are.
func renameProp(_ front: String, _ prop: Prop, to typed: String) -> String? {
    guard let key = cleanPropKey(typed), key != prop.key else { return nil }
    if key.lowercased() != prop.key.lowercased(), parseProps(front).contains(where: { $0.key.lowercased() == key.lowercased() }) { return nil }
    var lines = front.components(separatedBy: "\n")
    guard prop.line < lines.count, lines[prop.line].hasPrefix(prop.key) else { return nil }
    lines[prop.line] = key + lines[prop.line].dropFirst(prop.key.count)
    return lines.joined(separator: "\n")
}

/// Removes a property with its value lines and nothing else.
func removeProp(_ front: String, _ prop: Prop) -> String {
    var lines = front.components(separatedBy: "\n")
    guard prop.line > 0, prop.end >= prop.line, prop.end < lines.count else { return front }
    lines.removeSubrange(prop.line...prop.end)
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

/// Mentions as an outline: one bullet per note with the mentioning lines nested under it, so each note
/// can be collapsed and expanded. A line listed twice for a note is kept once.
func referenceOutline(_ groups: [(note: String, lines: [String])]) -> String {
    var out = ""
    for g in groups {
        out += "- [[\(g.note)]]\n"
        var seen = Set<String>()
        for line in g.lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, seen.insert(t).inserted { out += "\t- \(t)\n" }
        }
    }
    return out
}

/// What "Add property" offers: names other notes already use (most used first, minus the ones this note has),
/// then the typed words as a new name. `used` is (name, how many notes).
func propNameChoices(_ typed: String, used: [(String, Int)], have: [String]) -> [(title: String, detail: String, insert: String)] {
    let q = typed.lowercased().trimmingCharacters(in: .whitespaces)
    let taken = Set(have.map { $0.lowercased() })
    func rank(_ name: String) -> Int? {
        let n = name.lowercased()
        if q.isEmpty || n.hasPrefix(q) { return 0 }
        if n.contains(" " + q) { return 1 }
        return n.contains(q) ? 2 : nil
    }
    var out = used.compactMap { name, count -> (Int, Int, String)? in
        guard !taken.contains(name.lowercased()), let r = rank(name) else { return nil }
        return (r, -count, name)
    }.sorted { $0 < $1 }.prefix(8).map { (title: $0.2, detail: "used in \(-$0.1) note\($0.1 == -1 ? "" : "s")", insert: $0.2) }
    let name = typed.trimmingCharacters(in: .whitespaces)
    if !q.isEmpty, !taken.contains(q), !used.contains(where: { $0.0.lowercased() == q }) {
        out.append((title: name, detail: "new property", insert: name))
    }
    return out
}

// MARK: - Dates in properties

/// True when a property holds a date: Obsidian says so, or its name does, or the notes that fill it mostly hold dates.
func holdsDate(type: String, key: String, used: [String]) -> Bool {
    if type == "date" || type == "datetime" { return true }
    if !type.isEmpty && type != "text" { return false }
    let dated = used.filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil }.count
    if !used.isEmpty { return dated * 2 > used.count }
    let words = Set(key.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted))
    return !words.isDisjoint(with: ["date", "due", "deadline", "start", "end", "started", "ended", "finished", "birthday"])
}

private let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
private let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

/// Reads a day the way people type it ("tomorrow", "fri", "next monday", "in 2 weeks", "15 dec", "15.12", "2026-12-15")
/// and gives it as an ISO day. `today` is an ISO day. Nil when it is not a date.
func parseTypedDate(_ typed: String, today: String) -> String? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd"
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    guard let now = f.date(from: today) else { return nil }
    let t = typed.lowercased().trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { return nil }
    func plus(_ days: Int) -> String { f.string(from: cal.date(byAdding: .day, value: days, to: now)!) }
    func make(_ y: Int?, _ m: Int, _ d: Int) -> String? {
        let thisYear = cal.component(.year, from: now)
        var year = y ?? thisYear
        if year < 100 { year += 2000 }
        func build(_ yy: Int) -> Date? {
            guard let date = cal.date(from: DateComponents(year: yy, month: m, day: d)),
                  cal.component(.month, from: date) == m, cal.component(.day, from: date) == d else { return nil }
            return date
        }
        guard var date = build(year) else { return nil }
        if y == nil, date < now, let next = build(year + 1) { date = next }     // "15 jan" in December means the coming one
        return f.string(from: date)
    }
    func month(_ word: String) -> Int? {
        guard word.count >= 3 else { return nil }
        return monthNames.firstIndex { $0.hasPrefix(word) }.map { $0 + 1 }
    }
    func weekday(_ word: String) -> Int? {
        guard word.count >= 3 else { return nil }
        return weekdayNames.firstIndex { $0.hasPrefix(word) }
    }
    if "today".hasPrefix(t) && t.count >= 3 || t == "now" { return plus(0) }
    if "tomorrow".hasPrefix(t) && t.count >= 3 { return plus(1) }
    if "yesterday".hasPrefix(t) && t.count >= 3 { return plus(-1) }
    let words = t.components(separatedBy: CharacterSet(charactersIn: " ,")).filter { !$0.isEmpty }
    let current = cal.component(.weekday, from: now) - 1
    if words.count == 1, let w = weekday(words[0]) { return plus((w - current + 6) % 7 + 1) }      // the coming one, never today
    if words.count == 2, words[0] == "next" {
        if let w = weekday(words[1]) { return plus((w - current + 6) % 7 + 1) }
        if words[1] == "week" { return plus(7) }
        if words[1] == "month" { return f.string(from: cal.date(byAdding: .month, value: 1, to: now)!) }
        if words[1] == "year" { return f.string(from: cal.date(byAdding: .year, value: 1, to: now)!) }
    }
    // "in 3 days", "3 weeks", "+3"
    var rest = words
    if rest.first == "in" { rest.removeFirst() }
    if rest.count == 1, rest[0].hasPrefix("+"), let n = Int(rest[0].dropFirst()) { return plus(n) }
    if rest.count == 2, let n = Int(rest[0]) {
        let unit = rest[1]
        if "days".hasPrefix(unit) { return plus(n) }
        if "weeks".hasPrefix(unit) { return plus(n * 7) }
        if "months".hasPrefix(unit) && unit.count >= 2 { return f.string(from: cal.date(byAdding: .month, value: n, to: now)!) }
        if "years".hasPrefix(unit) { return f.string(from: cal.date(byAdding: .year, value: n, to: now)!) }
    }
    // "15 dec", "dec 15", with or without a year
    if words.count == 2 || words.count == 3 {
        let year = words.count == 3 ? Int(words[2]) : nil
        if words.count == 2 || year != nil {
            if let d = Int(words[0]), let m = month(words[1]) { return make(year, m, d) }
            if let m = month(words[0]), let d = Int(words[1]) { return make(year, m, d) }
        }
    }
    // Numbers: 2026-12-15, 15.12.2026, 15/12, 15-12-26 (day first)
    let nums = t.components(separatedBy: CharacterSet(charactersIn: "-./")).map { Int($0) }
    if nums.count >= 2, nums.count <= 3, !nums.contains(where: { $0 == nil }), t.range(of: #"^[\d./-]+$"#, options: .regularExpression) != nil {
        let n = nums.map { $0! }
        if n[0] > 31 { return n.count == 3 ? make(n[0], n[1], n[2]) : nil }
        return make(n.count == 3 ? n[2] : nil, n[1], n[0])
    }
    return nil
}

/// What a date property offers: the usual days when nothing is typed, then whatever the typed words mean.
func dateChoices(_ typed: String, today: String) -> [(title: String, day: String)] {
    let q = typed.lowercased().trimmingCharacters(in: .whitespaces)
    let presets = ["Today", "Tomorrow", "Next Monday", "In a week", "In a month"]
    func day(_ name: String) -> String {
        parseTypedDate(name == "In a week" ? "next week" : name == "In a month" ? "next month" : name, today: today) ?? today
    }
    if q.isEmpty { return presets.map { ($0, day($0)) } }
    var out: [(title: String, day: String)] = []
    if let d = parseTypedDate(q, today: today) { out.append((typed.trimmingCharacters(in: .whitespaces), d)) }
    for p in presets where p.lowercased().hasPrefix(q) || p.lowercased().contains(" " + q) {
        let d = day(p)
        if !out.contains(where: { $0.day == d }) { out.append((p, d)) }
    }
    return out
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

/// What a link opens in the side panel: the note's name and the block to show in it.
/// Nil for targets that are not a note (web links, tasks:, tag:, the journal) and so open in the main pane.
func sidePanelTarget(_ raw: String) -> (name: String, blockId: String?)? {
    let page = raw.components(separatedBy: "#").first ?? raw
    guard !page.contains(":") else { return nil }
    let name = linkTarget(raw)
    guard !name.isEmpty else { return nil }
    let id = raw.range(of: "#^").map { String(raw[$0.upperBound...]).trimmingCharacters(in: .whitespaces) }
    return (name, id?.isEmpty == false ? id : nil)
}

// MARK: - Self test

func applyEdit(_ text: String, _ e: Edit?) -> String {
    guard let e = e else { return text }
    return (text as NSString).replacingCharacters(in: e.range, with: e.text)
}

// MARK: - Obsidian bookmarks

/// Obsidian's `.obsidian/bookmarks.json` is edited as text, so an entry can be added or removed
/// without reordering or reformatting anything else in the file.
struct Bookmark {
    let path: String        // the note, from the vault root
    let title: String       // the name the user gave the bookmark, or ""
}

private func jsonSkipSpace(_ s: NSString, _ i: Int) -> Int {
    var i = i
    while i < s.length, [32, 9, 10, 13].contains(s.character(at: i)) { i += 1 }
    return i
}

/// The index just after the JSON value that starts at `start`.
private func jsonValueEnd(_ s: NSString, _ start: Int) -> Int? {
    guard start < s.length else { return nil }
    let first = s.character(at: start)
    if first == 34 || first == 123 || first == 91 {      // " { [
        var depth = 0, inString = false, i = start
        while i < s.length {
            let c = s.character(at: i)
            if inString {
                if c == 92 { i += 1 } else if c == 34 { inString = false; if depth == 0 { return i + 1 } }
            } else if c == 34 {
                inString = true
            } else if c == 123 || c == 91 {
                depth += 1
            } else if c == 125 || c == 93 {
                depth -= 1
                if depth == 0 { return i + 1 }
            }
            i += 1
        }
        return nil
    }
    var i = start
    while i < s.length, ![44, 125, 93, 32, 9, 10, 13].contains(s.character(at: i)) { i += 1 }
    return i > start ? i : nil
}

private func jsonArrayElements(_ s: NSString, _ open: Int) -> [NSRange]? {
    guard open < s.length, s.character(at: open) == 91 else { return nil }
    var out: [NSRange] = []
    var i = jsonSkipSpace(s, open + 1)
    while i < s.length {
        if s.character(at: i) == 93 { return out }
        guard let end = jsonValueEnd(s, i) else { return nil }
        out.append(NSRange(location: i, length: end - i))
        i = jsonSkipSpace(s, end)
        guard i < s.length else { return nil }
        if s.character(at: i) == 44 { i = jsonSkipSpace(s, i + 1) } else if s.character(at: i) != 93 { return nil }
    }
    return nil
}

private func jsonMembers(_ s: NSString, _ open: Int) -> [String: NSRange]? {
    guard open < s.length, s.character(at: open) == 123 else { return nil }
    var out: [String: NSRange] = [:]
    var i = jsonSkipSpace(s, open + 1)
    while i < s.length {
        if s.character(at: i) == 125 { return out }
        guard s.character(at: i) == 34, let keyEnd = jsonValueEnd(s, i),
              let key = jsonText(s, NSRange(location: i, length: keyEnd - i)) else { return nil }
        i = jsonSkipSpace(s, keyEnd)
        guard i < s.length, s.character(at: i) == 58 else { return nil }
        i = jsonSkipSpace(s, i + 1)
        guard let end = jsonValueEnd(s, i) else { return nil }
        out[key] = NSRange(location: i, length: end - i)
        i = jsonSkipSpace(s, end)
        guard i < s.length else { return nil }
        if s.character(at: i) == 44 { i = jsonSkipSpace(s, i + 1) } else if s.character(at: i) != 125 { return nil }
    }
    return nil
}

private func jsonText(_ s: NSString, _ r: NSRange) -> String? {
    guard r.length >= 2, s.character(at: r.location) == 34 else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(s.substring(with: r).utf8), options: .fragmentsAllowed)) as? String
}

private func jsonQuoted(_ v: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes])
    return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
}

private struct BookmarkEntry {
    let element: NSRange        // the whole `{ … }`
    let pathValue: NSRange      // the quoted path inside it
    let path: String
    let title: String
    let whole: Bool             // the note itself, not a heading or a block in it
}

/// Every file bookmark, groups included, and where the top-level list opens. Nil when the text is not a bookmarks file.
private func bookmarkEntries(_ s: NSString) -> (entries: [BookmarkEntry], list: Int)? {
    guard let root = jsonMembers(s, jsonSkipSpace(s, 0)), let items = root["items"] else { return nil }
    var out: [BookmarkEntry] = []
    func walk(_ open: Int) -> Bool {
        guard let elements = jsonArrayElements(s, open) else { return false }
        for e in elements {
            guard let m = jsonMembers(s, e.location) else { return false }
            let type = m["type"].flatMap { jsonText(s, $0) }
            if type == "file", let pr = m["path"], let path = jsonText(s, pr) {
                let sub = m["subpath"].flatMap { jsonText(s, $0) } ?? ""
                out.append(BookmarkEntry(element: e, pathValue: pr, path: path,
                                         title: m["title"].flatMap { jsonText(s, $0) } ?? "", whole: sub.isEmpty))
            } else if type == "group", let inner = m["items"] {
                if !walk(inner.location) { return false }
            }
        }
        return true
    }
    return walk(items.location) ? (out, items.location) : nil
}

/// The bookmarked notes, in Obsidian's order. Bookmarks of headings, blocks, folders and searches are left out.
func bookmarkedNotes(_ text: String) -> [Bookmark] {
    var seen = Set<String>()
    return (bookmarkEntries(text as NSString)?.entries ?? []).filter { $0.whole && seen.insert($0.path).inserted }
        .map { Bookmark(path: $0.path, title: $0.title) }
}

/// Adds a bookmark for the note at `path`, or removes it when there is one. `text` is the file as it is (nil when
/// there is none yet). Returns the new file, or nil when the file cannot be understood and must be left alone.
func toggleBookmark(_ text: String?, path: String, ctime: Int) -> String? {
    func entry(_ indent: String, _ unit: String) -> String {
        "{\n\(indent)\(unit)\"type\": \"file\",\n\(indent)\(unit)\"ctime\": \(ctime),\n\(indent)\(unit)\"path\": \(jsonQuoted(path))\n\(indent)}"
    }
    guard let text = text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return "{\n  \"items\": [\n    " + entry("    ", "  ") + "\n  ]\n}"
    }
    let s = text as NSString
    guard let found = bookmarkEntries(s) else { return nil }
    let mine = found.entries.filter { $0.whole && $0.path == path }
    if !mine.isEmpty {
        let out = NSMutableString(string: text)
        for e in mine.reversed() {
            let after = jsonSkipSpace(s, NSMaxRange(e.element))
            var before = e.element.location
            while before > 0, [32, 9, 10, 13].contains(s.character(at: before - 1)) { before -= 1 }
            if after < s.length, s.character(at: after) == 44 {              // not the last: the next one moves up
                out.deleteCharacters(in: NSRange(location: e.element.location, length: jsonSkipSpace(s, after + 1) - e.element.location))
            } else if before > 0, s.character(at: before - 1) == 44 {        // the last of several
                out.deleteCharacters(in: NSRange(location: before - 1, length: NSMaxRange(e.element) - before + 1))
            } else {                                                          // the only one: `[]`, as Obsidian writes it
                out.deleteCharacters(in: NSRange(location: before, length: after - before))
            }
        }
        return out as String
    }
    guard let top = jsonArrayElements(s, found.list) else { return nil }
    guard let last = top.last else {
        let close = jsonSkipSpace(s, found.list + 1)
        return s.replacingCharacters(in: NSRange(location: found.list, length: close + 1 - found.list),
                                     with: "[\n    " + entry("    ", "  ") + "\n  ]")
    }
    let lineStart = s.lineRange(for: NSRange(location: last.location, length: 0)).location
    var indent = s.substring(with: NSRange(location: lineStart, length: last.location - lineStart))
    if !indent.trimmingCharacters(in: .whitespaces).isEmpty { indent = "" }
    let unit = indent.hasPrefix("\t") ? "\t" : "  "
    return s.replacingCharacters(in: NSRange(location: NSMaxRange(last), length: 0), with: ",\n" + indent + entry(indent, unit))
}

/// Points every bookmark of the note at `from` (headings and blocks in it included) to `to`. Nil when nothing changes.
func renameBookmark(_ text: String, from: String, to: String) -> String? {
    let s = text as NSString
    let mine = (bookmarkEntries(s)?.entries ?? []).filter { $0.path == from }
    guard !mine.isEmpty, from != to else { return nil }
    let out = NSMutableString(string: text)
    for e in mine.reversed() { out.replaceCharacters(in: e.pathValue, with: jsonQuoted(to)) }
    return out as String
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

/// Changes the checkbox of the first bullet whose trimmed line is `raw` to `mark` ("x" or " ").
/// Only the one character inside the brackets changes. Nil when no such task line exists.
func setTaskMark(_ text: String, raw: String, mark: String) -> String? {
    var lines = text.components(separatedBy: "\n")
    var fence = false
    for (n, line) in lines.enumerated() {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("```") { fence.toggle(); continue }
        guard !fence, t == raw else { continue }
        let ns = line as NSString
        let info = lineInfo(ns, 0)
        guard info.isItem, info.task != nil else { continue }
        let at = (info.lead as NSString).length + (info.marker as NSString).length + 1
        guard at < ns.length else { continue }
        lines[n] = ns.replacingCharacters(in: NSRange(location: at, length: 1), with: mark)
        return lines.joined(separator: "\n")
    }
    return nil
}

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

/// A link target as written (`Folder/Old#heading`) -> what it should read after the note it points at was renamed
/// or moved, or nil when it points somewhere else or needs no change. `bare` says whether a link by name alone
/// resolves to this note (false when another note with the same name comes first).
func retargetLink(_ target: String, oldName: String, oldFolder: String, newName: String, newFolder: String, bare: Bool) -> String? {
    let hash = target.firstIndex(of: "#")
    let anchor = hash.map { String(target[$0...]) } ?? ""
    let path = String(target[..<(hash ?? target.endIndex)]).trimmingCharacters(in: .whitespaces)
    guard !path.isEmpty else { return nil }                 // [[#heading]] stays inside its own note
    var parts = path.components(separatedBy: "/")
    var file = parts.removeLast()
    let hadExtension = file.lowercased().hasSuffix(".md")
    if hadExtension { file = String(file.dropLast(3)) }
    guard file.lowercased() == oldName.lowercased() else { return nil }
    let prefix = parts.joined(separator: "/").lowercased()
    var result = newName
    if prefix.isEmpty {
        guard bare else { return nil }
    } else {
        let folder = oldFolder.lowercased()
        guard folder == prefix || folder.hasSuffix("/" + prefix) else { return nil }     // a path to some other note of that name
        if !newFolder.isEmpty { result = newFolder + "/" + newName }
    }
    let rebuilt = result + (hadExtension ? ".md" : "") + anchor
    return rebuilt == target ? nil : rebuilt
}

/// Rewrites every wikilink and embed in `text` that points at the renamed or moved note. Aliases, headings and
/// block ids are kept, and nothing else in the text is touched.
func retargetLinks(in text: String, oldName: String, oldFolder: String, newName: String, newFolder: String, bare: Bool) -> String {
    let ns = text as NSString
    var out = ""
    var last = 0
    for m in RX.link.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        let r = m.range(at: 1)
        guard let new = retargetLink(ns.substring(with: r), oldName: oldName, oldFolder: oldFolder, newName: newName, newFolder: newFolder, bare: bare) else { continue }
        out += ns.substring(with: NSRange(location: last, length: r.location - last)) + new
        last = NSMaxRange(r)
    }
    return last == 0 ? text : out + ns.substring(from: last)
}

/// A note name as typed -> the file name to use (without ".md"), or nil when it cannot be one.
func cleanNoteName(_ typed: String) -> String? {
    var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.lowercased().hasSuffix(".md") { name = String(name.dropLast(3)).trimmingCharacters(in: .whitespaces) }
    guard !name.isEmpty, !name.hasPrefix("."), name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:#^[]|")) == nil else { return nil }
    return name
}

let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "svg"]

/// The file name a picture gets in the attachments folder: "<note> 1.png", "<note> 2.png" … and, in a daily note
/// (one named by its date), "<date> photo 1.png", "<date> photo 2.png" …
func pictureName(note: String, ext: String, taken: (String) -> Bool) -> String {
    var base = note.trimmingCharacters(in: .whitespaces)
    for bad in ["/", ":", "\\", "|", "#", "^", "[", "]"] { base = base.replacingOccurrences(of: bad, with: "-") }
    if base.isEmpty { base = "Picture" }
    let ns = base as NSString
    if ns.length == 10, RX.isoDate.firstMatch(in: base, range: NSRange(location: 0, length: 10)) != nil { base += " photo" }
    let suffix = ext.isEmpty ? "" : "." + ext.lowercased()
    var n = 1
    while taken("\(base) \(n)\(suffix)") { n += 1 }
    return "\(base) \(n)\(suffix)"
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
    check("reference outline", referenceOutline([("2026-12-05", ["slept 4h #sleep", " slept 4h #sleep ", "see [[Sleep]]"]), ("Health", [])]),
          "- [[2026-12-05]]\n\t- slept 4h #sleep\n\t- see [[Sleep]]\n- [[Health]]\n")
    let usedNames = [("Status", 9), ("Start", 4), ("Category", 20), ("End date", 4)]
    check("prop names empty", propNameChoices("", used: usedNames, have: ["category"]).map { $0.title }.joined(separator: ","), "Status,End date,Start")
    check("prop names typed", propNameChoices("sta", used: usedNames, have: []).map { $0.title + ":" + $0.detail }.joined(separator: ","),
          "Status:used in 9 notes,Start:used in 4 notes,sta:new property")
    check("prop names exact", propNameChoices("status", used: usedNames, have: []).map { $0.title }.joined(separator: ","), "Status")
    check("prop names taken", propNameChoices("Category", used: usedNames, have: ["Category"]).map { $0.title }.joined(separator: ","), "")
    // Dates in properties. 2026-12-05 is a Saturday.
    let sat = "2026-12-05"
    for (typed, want) in [("today", "2026-12-05"), ("tom", "2026-12-06"), ("yesterday", "2026-12-04"), ("mon", "2026-12-07"),
                          ("next friday", "2026-12-11"), ("saturday", "2026-12-12"), ("in 3 days", "2026-12-08"), ("2 weeks", "2026-12-19"),
                          ("+10", "2026-12-15"), ("next month", "2027-01-05"), ("15 dec", "2026-12-15"), ("jan 15", "2027-01-15"),
                          ("3 March 2027", "2027-03-03"), ("15.12", "2026-12-15"), ("15/12/26", "2026-12-15"), ("2027-02-01", "2027-02-01"),
                          ("31.02", "nil"), ("Acme", "nil"), ("7", "nil"), ("", "nil")] {
        check("typed date \(typed)", parseTypedDate(typed, today: sat) ?? "nil", want)
    }
    check("date choices empty", dateChoices("", today: sat).map { $0.title + "=" + $0.day }.joined(separator: ","),
          "Today=2026-12-05,Tomorrow=2026-12-06,Next Monday=2026-12-07,In a week=2026-12-12,In a month=2027-01-05")
    check("date choices typed", dateChoices("to", today: sat).map { $0.title }.joined(separator: ","), "Today,Tomorrow")
    check("date choices parsed", dateChoices("15 dec", today: sat).map { $0.day }.joined(separator: ","), "2026-12-15")
    check("date prop by type", String(holdsDate(type: "date", key: "Proposed", used: [])), "true")
    check("date prop by name", String(holdsDate(type: "", key: "Start date", used: [])), "true")
    check("date prop by name 2", String(holdsDate(type: "", key: "Friend", used: [])), "false")
    check("date prop by values", String(holdsDate(type: "", key: "When", used: ["2026-01-01", "2026-02-01", "soon"])), "true")
    check("date prop not by values", String(holdsDate(type: "", key: "End", used: ["Draft", "Done"])), "false")
    check("date prop other type", String(holdsDate(type: "number", key: "Start", used: [])), "false")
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
    check("paragraph is left alone when the setting is off",
          applyEdit("plain text", enterEdit("plain text" as NSString, sel: NSRange(location: 5, length: 0), unit: "\t", bullets: false)), "plain text")
    check("callout title steps into its body", enter("> [!note] T\n> ", 11), "> [!note] T\n> ")
    check("callout title caret lands in body", String(enterEdit("> [!note] T\n> " as NSString, sel: NSRange(location: 11, length: 0), unit: "\t")?.select.location ?? -1), "14")
    check("callout title without body gets one", enter("> [!note] T", 11), "> [!note] T\n> ")
    check("callout title is not split inside its type", enter("> [!note] T", 4), "> [!note] \n> T")
    check("quote continues", enter("> a\n> b", 7), "> a\n> b\n> ")
    check("quote splits", enter("> hello", 4), "> he\n> llo")
    check("empty quote line leaves the block", enter("> a\n> ", 6), "> a\n\n")
    check("lone empty quote line clears", enter("> ", 2), "")
    check("indented quote keeps its indent", enter("\t> a", 4), "\t> a\n\t> ")
    check("enter after last property starts a block", enter("- a\n  k:: v", 11), "- a\n  k:: v\n- ")
    check("enter between properties adds nothing", enter("- a\n  k:: v\n  j:: w", 11), "- a\n  k:: v\n  j:: w")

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
    func relink(_ t: String, bare: Bool = true, to: String = "New", folder: String = "5. Notes/Projects") -> String {
        retargetLinks(in: t, oldName: "Old note", oldFolder: "5. Notes/Projects", newName: to, newFolder: folder, bare: bare)
    }
    check("rename link", relink("- see [[Old note]] and [[Other]]"), "- see [[New]] and [[Other]]")
    check("rename link keeps alias, heading and block", relink("[[old note|the old one]] [[Old note#Plan]] ![[Old note#^ab12]]"), "[[New|the old one]] [[New#Plan]] ![[New#^ab12]]")
    check("rename link in a property", relink("---\nRelated:\n  - \"[[Old note]]\"\n---\n"), "---\nRelated:\n  - \"[[New]]\"\n---\n")
    check("rename path link", relink("[[5. Notes/Projects/Old note]] [[Projects/Old note.md]]"), "[[5. Notes/Projects/New]] [[5. Notes/Projects/New.md]]")
    check("move updates path links only", relink("[[Old note]] [[Projects/Old note|x]]", to: "Old note", folder: "Archive"), "[[Old note]] [[Archive/Old note|x]]")
    check("move to the vault root", relink("[[Projects/Old note]]", to: "Old note", folder: ""), "[[Old note]]")
    check("link to another note of that name", relink("[[Elsewhere/Old note]] [[Old note 2]] [[#Old note]]"), "[[Elsewhere/Old note]] [[Old note 2]] [[#Old note]]")
    check("bare link when another note owns the name", relink("[[Old note]] [[Projects/Old note]]", bare: false), "[[Old note]] [[5. Notes/Projects/New]]")
    check("note name cleaned", cleanNoteName("  Plan.md ") ?? "nil", "Plan")
    check("note name with a slash", cleanNoteName("a/b") ?? "nil", "nil")
    check("picture in a note", pictureName(note: "Trip to Riga", ext: "PNG", taken: { _ in false }), "Trip to Riga 1.png")
    check("third picture in a note", pictureName(note: "Trip to Riga", ext: "jpg", taken: { ["Trip to Riga 1.jpg", "Trip to Riga 2.jpg"].contains($0) }), "Trip to Riga 3.jpg")
    check("picture in a daily note", pictureName(note: "2026-12-01", ext: "png", taken: { $0 == "2026-12-01 photo 1.png" }), "2026-12-01 photo 2.png")
    check("picture name without path marks", pictureName(note: "Q4: plan/draft", ext: "png", taken: { _ in false }), "Q4- plan-draft 1.png")
    // Adding, renaming and removing properties
    let pf = "---\nDate: 2026-01-15\nCategory:\n  - \"[[Personal growth]]\"\nMood: 7\n---\n"
    let pp = parseProps(pf)
    check("add prop", addProp(pf, key: " Status ") ?? "nil", "---\nDate: 2026-01-15\nCategory:\n  - \"[[Personal growth]]\"\nMood: 7\nStatus:\n---\n")
    check("add prop to a note without frontmatter", addProp("", key: "Status") ?? "nil", "---\nStatus:\n---\n")
    check("add prop that exists", addProp(pf, key: "mood") ?? "nil", "nil")
    check("add prop with a bad name", addProp(pf, key: "a: b") ?? "nil", "nil")
    check("add prop keeps CRLF", addProp("---\r\nA: 1\r\n---\r\n", key: "B") ?? "nil", "---\r\nA: 1\r\nB:\r\n---\r\n")
    check("rename prop", renameProp(pf, pp[2], to: "Energy") ?? "nil", "---\nDate: 2026-01-15\nCategory:\n  - \"[[Personal growth]]\"\nEnergy: 7\n---\n")
    check("rename list prop keeps items", renameProp(pf, pp[1], to: "Area") ?? "nil", "---\nDate: 2026-01-15\nArea:\n  - \"[[Personal growth]]\"\nMood: 7\n---\n")
    check("rename prop to a taken name", renameProp(pf, pp[2], to: "date") ?? "nil", "nil")
    check("remove prop", removeProp(pf, pp[2]), "---\nDate: 2026-01-15\nCategory:\n  - \"[[Personal growth]]\"\n---\n")
    check("remove list prop with its items", removeProp(pf, pp[1]), "---\nDate: 2026-01-15\nMood: 7\n---\n")
    // Bases
    let baseText = """
    filters:
      and:
        - Category.contains(link("Deals"))
        - not:
            - file.name.contains("template")
    formulas:
      days_open: if(Proposed, (today() - Proposed).days, "")
      kind: if(file.hasTag("deal/big"), "Big", "Small")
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
          - Value
          - formula.days_open
        sort:
          - property: Value
            direction: DESC
        summaries:
          Value: Sum
        columnSize:
          file.name: 320
          note.Value: 90
      - type: cards
        name: Closed
        filters:
          and:
            - '!note["Closed"].isEmpty()'
        order:
          - file.name
          - formula.kind
    """
    func brow(_ name: String, _ front: String, _ body: String = "", folder: String = "Deals") -> BaseRow {
        baseRow(name: name, folder: folder, path: folder + "/" + name + ".md", text: "---\n" + front + "\n---\n" + body, mtime: .distantPast, ctime: .distantPast)
    }
    let brows = [
        brow("Acme", "Category:\n  - \"[[Deals]]\"\nValue: 500\nStage: Draft\nProposed: 2026-11-20\nClosed:"),
        brow("Globex", "Category: \"[[Deals|deal]]\"\nValue: 1200\nStage: Sent\nProposed: 2026-11-28"),
        brow("Initech", "Category:\n  - \"[[Deals]]\"\nValue: 80\nStage: Draft"),
        brow("Umbrella", "Category:\n  - \"[[Deals]]\"\nValue: 300\nClosed: 2026-10-01\ntags:\n  - deal/big"),
        brow("Deal template", "Category:\n  - \"[[Deals]]\""),
        brow("Unrelated", "Category:\n  - \"[[Ideas]]\"\nValue: 9", "- text #deal"),
    ]
    let bnow = parseBaseDate("2026-11-30 15:00") ?? Date()
    let bfile = parseBase(baseText)
    let open = runBase(bfile, view: 0, rows: brows, now: bnow)
    func flat(_ t: BaseTable) -> String { t.groups.map { ($0.title ?? "-") + ": " + $0.lines.map { $0.cells.joined(separator: "|") }.joined(separator: "; ") }.joined(separator: " / ") }
    check("base views", bfile.views.map { $0.name + ":" + $0.type }.joined(separator: ","), "Open:table,Closed:cards")
    check("base open view", flat(open), "Draft: Acme|500|10; Initech|80| / Sent: Globex|1200|2")
    check("base column titles", open.columns.map { "\($0.title)=\(Int($0.width))" }.joined(separator: ","), "Name=320,Value ($/mo)=90,Days open=150")
    check("base summary", open.summaries.joined(separator: ","), "Value ($/mo): sum 1780")
    check("base closed view", flat(runBase(bfile, view: 1, rows: brows, now: bnow)), "-: Umbrella|Big")
    func bexpr(_ source: String, _ row: BaseRow) -> String {
        parseBaseExpr(source).map { evalBase($0, BaseContext(row: row, formulas: [:], now: bnow)).shown } ?? "unread"
    }
    check("base list equals", bexpr("Category == [\"[[Deals]]\"]", brows[0]), "✓")
    check("base folder", bexpr("file.folder == \"Deals\" && file.inFolder(\"Deals\")", brows[0]), "✓")
    check("base inline tag", bexpr("file.tags.contains(\"deal\")", brows[5]), "✓")
    check("base nested tag", bexpr("file.hasTag(\"deal\")", brows[3]), "✓")
    check("base has property", bexpr("file.hasProperty(\"value\") && !file.hasProperty(\"Nope\")", brows[0]), "✓")
    check("base arithmetic", bexpr("(Value * 2 + 1).toString() + \"x\"", brows[0]), "1001x")
    check("base date parts", bexpr("Proposed.year + Proposed.month", brows[0]), "2037")
    check("base unreadable filter", bexpr("Value >>> 2", brows[0]), "unread")
    check("base link parts", baseLinkParts("1. Bases/Proposals Pipeline.base#Open").map { $0.name + "|" + ($0.view ?? "") } ?? "nil", "Proposals Pipeline|Open")
    check("base link is not a note", baseLinkParts("Knowledge Base") == nil ? "nil" : "base", "nil")
    check("yaml top-level filter text", flat(runBase(parseBase("filters: file.folder == \"Other\"\nviews:\n  - type: table\n    name: T\n"), view: 0, rows: brows + [brow("Solo", "a: 1", folder: "Other")], now: bnow)), "-: Solo")
    func sideT(_ t: String) -> String { sidePanelTarget(t).map { $0.name + "|" + ($0.blockId ?? "") } ?? "nil" }
    check("side panel note", sideT("Other note"), "Other note|")
    check("side panel note in folder", sideT("5. Notes/Other note"), "Other note|")
    check("side panel block", sideT("Test note#^call1"), "Test note|call1")
    check("side panel heading", sideT("Test note#A heading"), "Test note|")
    check("side panel heading with colon", sideT("Test note#Plan: next"), "Test note|")
    check("side panel web link", sideT("https://example.com/a#b"), "nil")
    check("side panel tasks view", sideT("tasks:"), "nil")
    check("side panel tag", sideT("tag:meeting"), "nil")
    check("side panel journal", sideT(""), "nil")
    check("side panel block in this note", sideT("#^call1"), "nil")
    let ticks = "---\nA: 1\n---\n- [ ] one\n\t- [ ] two ^b1\n```\n- [ ] one\n```\n- [ ] one\n- [x] done\n"
    check("tick first match only", setTaskMark(ticks, raw: "- [ ] one", mark: "x") ?? "nil",
          "---\nA: 1\n---\n- [x] one\n\t- [ ] two ^b1\n```\n- [ ] one\n```\n- [ ] one\n- [x] done\n")
    check("tick nested keeps indent and id", setTaskMark(ticks, raw: "- [ ] two ^b1", mark: "x") ?? "nil",
          "---\nA: 1\n---\n- [ ] one\n\t- [x] two ^b1\n```\n- [ ] one\n```\n- [ ] one\n- [x] done\n")
    check("untick", setTaskMark(ticks, raw: "- [x] done", mark: " ") ?? "nil",
          "---\nA: 1\n---\n- [ ] one\n\t- [ ] two ^b1\n```\n- [ ] one\n```\n- [ ] one\n- [ ] done\n")
    check("tick missing line", setTaskMark(ticks, raw: "- [ ] gone", mark: "x") ?? "nil", "nil")
    check("tick a plain bullet", setTaskMark("- plain", raw: "- plain", mark: "x") ?? "nil", "nil")
    check("enter on a paragraph starts a bullet", enter("hello", 5), "hello\n- ")
    check("enter on a heading starts a bullet", enter("## Plan", 7), "## Plan\n- ")
    check("enter mid paragraph carries the rest", enter("hello world", 5), "hello\n- world")
    check("enter in a code block stays plain", enter("```\ncode", 8), "```\ncode")
    check("enter on a table row stays plain", enter("| a | b |", 9), "| a | b |")
    check("enter at line start stays plain", enter("hello", 0), "hello")
    func wrap(_ t: String, _ a: Int, _ n: Int, _ o: String, _ c: String? = nil) -> String {
        applyEdit(t, wrapEdit(t as NSString, sel: NSRange(location: a, length: n), open: o, close: c ?? o))
    }
    check("bold on", wrap("a word b", 2, 4, "**"), "a **word** b")
    check("bold off, marks outside", wrap("a **word** b", 4, 4, "**"), "a word b")
    check("bold off, marks selected", wrap("a **word** b", 2, 8, "**"), "a word b")
    check("italic inside bold", wrap("a **word** b", 4, 4, "*"), "a ***word*** b")
    check("italic off inside bold", wrap("a ***word*** b", 5, 4, "*"), "a **word** b")
    check("empty pair", wrap("ab", 1, 0, "=="), "a====b")
    check("link on", wrap("see Other note", 4, 10, "[[", "]]"), "see [[Other note]]")
    check("whole bullet line, break included", wrap("- one\n- two", 0, 6, "~~"), "- ~~one~~\n- two")
    check("bullet and checkbox stay outside", wrap("\t- [ ] call bank", 0, 16, "~~"), "\t- [ ] ~~call bank~~")
    check("two lines marked one by one", wrap("- one\n- two", 0, 11, "~~"), "- ~~one~~\n- ~~two~~")
    check("two lines unmarked together", wrap("- ~~one~~\n- ~~two~~", 0, 19, "~~"), "- one\n- two")
    check("mixed lines get the missing marks", wrap("- ~~one~~\n- two", 0, 15, "~~"), "- ~~one~~\n- ~~two~~")
    check("heading mark stays outside", wrap("## Plan", 0, 7, "**"), "## **Plan**")
    check("block id stays outside", wrap("- call ^ab12cd", 2, 12, "=="), "- ==call== ^ab12cd")
    func picked(_ t: String, _ a: Int, _ n: Int) -> String {
        let e = wrapEdit(t as NSString, sel: NSRange(location: a, length: n), open: "~~", close: "~~")
        return (applyEdit(t, e) as NSString).substring(with: e.select)
    }
    check("selection after one line", picked("- one\n- two", 0, 6), "one")
    check("selection after two lines", picked("- one\n- two", 0, 11), "one~~\n- ~~two")
    check("selection after unmarking two lines", picked("- ~~one~~\n- ~~two~~", 0, 19), "one\n- two")
    check("spaces stay outside", wrap("a word b", 1, 6, "~~"), "a ~~word~~ b")
    func box(_ t: String, _ at: Int) -> String { applyEdit(t, taskEdit(t as NSString, sel: NSRange(location: at, length: 0))) }
    check("checkbox on a bullet", box("\t- call", 5), "\t- [ ] call")
    check("checkbox ticked", box("- [ ] call", 8), "- [x] call")
    check("checkbox off", box("- [x] call", 8), "- call")
    check("checkbox on a plain line", box("call", 2), "- [ ] call")
    check("plain preview", plainPreview("**light**. The ==greeting== went to [[Ann|her]] and [[Bob]] `x`"), "light. The greeting went to her and Bob x")
    func seg(_ t: String) -> String { let s = propSegment(t); return "\(s.start)|\(s.query)" }
    check("prop segment empty", seg(""), "0|")
    check("prop segment plain", seg("Pers"), "0|Pers")
    check("prop segment after a link", seg("[[Meeting]], per"), "13|per")
    check("prop segment open link", seg("[[Meeting]], [[Pers"), "13|Pers")
    check("prop segment comma inside a link", seg("[[A, B]], [[C, d"), "10|C, d")
    check("prop segment trailing comma", seg("[[Meeting]], "), "13|")
    check("linkified", linkified(["Meeting", "[[Deals]]"]).joined(separator: "|"), "[[Meeting]]|[[Deals]]")
    let marks = "{\n  \"items\": [\n    {\n      \"type\": \"file\",\n      \"ctime\": 1,\n      \"path\": \"A/One.md\",\n      \"title\": \"First\"\n    },\n    {\n      \"type\": \"group\",\n      \"ctime\": 2,\n      \"items\": [\n        {\n          \"type\": \"file\",\n          \"ctime\": 3,\n          \"path\": \"Two.md\"\n        },\n        {\n          \"type\": \"file\",\n          \"ctime\": 4,\n          \"path\": \"Two.md\",\n          \"subpath\": \"#Head\"\n        }\n      ],\n      \"title\": \"G { [ \\\" ]\"\n    },\n    {\n      \"type\": \"search\",\n      \"ctime\": 5,\n      \"query\": \"x\"\n    }\n  ]\n}"
    check("bookmarks read", bookmarkedNotes(marks).map { $0.path + "=" + $0.title }.joined(separator: "|"), "A/One.md=First|Two.md=")
    check("bookmarks of a broken file", String(bookmarkedNotes("{\"items\": [").count), "0")
    let added = toggleBookmark(marks, path: "New \"n\".md", ctime: 9) ?? ""
    check("bookmark added last", added, marks.replacingOccurrences(of: "\"query\": \"x\"\n    }", with: "\"query\": \"x\"\n    },\n    {\n      \"type\": \"file\",\n      \"ctime\": 9,\n      \"path\": \"New \\\"n\\\".md\"\n    }"))
    check("bookmark added then removed", toggleBookmark(added, path: "New \"n\".md", ctime: 0) ?? "", marks)
    check("first bookmark removed", toggleBookmark(marks, path: "A/One.md", ctime: 0) ?? "", marks.replacingOccurrences(of: "    {\n      \"type\": \"file\",\n      \"ctime\": 1,\n      \"path\": \"A/One.md\",\n      \"title\": \"First\"\n    },\n", with: ""))
    check("bookmark in a group removed, its heading kept", bookmarkedNotes(toggleBookmark(marks, path: "Two.md", ctime: 0) ?? "").map { $0.path }.joined(separator: "|") + "|" + String((toggleBookmark(marks, path: "Two.md", ctime: 0) ?? "").contains("#Head")), "A/One.md|true")
    let one = toggleBookmark(nil, path: "N.md", ctime: 7) ?? ""
    check("bookmark file created", one, "{\n  \"items\": [\n    {\n      \"type\": \"file\",\n      \"ctime\": 7,\n      \"path\": \"N.md\"\n    }\n  ]\n}")
    check("only bookmark removed", toggleBookmark(one, path: "N.md", ctime: 0) ?? "", "{\n  \"items\": []\n}")
    check("bookmark into an empty list", toggleBookmark("{\n  \"items\": []\n}", path: "N.md", ctime: 7) ?? "", one)
    check("broken bookmark file is left alone", toggleBookmark("{\"items\": [", path: "N.md", ctime: 7) ?? "nil", "nil")
    check("bookmark follows a rename", renameBookmark(marks, from: "Two.md", to: "B/Deux.md") ?? "", marks.replacingOccurrences(of: "\"Two.md\"", with: "\"B/Deux.md\""))
    check("rename without a bookmark changes nothing", renameBookmark(marks, from: "Zed.md", to: "Y.md") ?? "nil", "nil")
    print(failed == 0 ? "selftest: all checks passed" : "selftest: \(failed) failed")
    return failed == 0
}
