import AppKit

// Obsidian Bases: a `.base` file is YAML that describes views over the vault's notes
// (filters, columns, sorting, grouping, formulas). Lapa only reads them. The first half
// of this file is pure (YAML subset, expression language, running a view); the view is at the end.

// MARK: - YAML subset

indirect enum Yaml {
    case scalar(String)
    case list([Yaml])
    case map([(String, Yaml)])

    subscript(key: String) -> Yaml? {
        if case .map(let pairs) = self { return pairs.first { $0.0 == key }?.1 }
        return nil
    }
    var string: String? { if case .scalar(let s) = self { return s }; return nil }
    var items: [Yaml] { if case .list(let l) = self { return l }; return [] }
    var pairs: [(String, Yaml)] { if case .map(let p) = self { return p }; return [] }
}

private let yamlKey = rx("^((?:[A-Za-z_][\\w .\\-]*)|\"[^\"]*\"|'[^']*'):(?:[ \\t]+(.*))?$")

private func yamlScalar(_ raw: String) -> Yaml {
    let t = raw.trimmingCharacters(in: .whitespaces)
    if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\"") {
        var out = ""
        var escaped = false
        for c in t.dropFirst().dropLast() {
            if escaped { out.append(c == "n" ? "\n" : c == "t" ? "\t" : c); escaped = false }
            else if c == "\\" { escaped = true }
            else { out.append(c) }
        }
        return .scalar(out)
    }
    if t.count >= 2, t.hasPrefix("'"), t.hasSuffix("'") {
        return .scalar(String(t.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'"))
    }
    if t.hasPrefix("["), t.hasSuffix("]"), !t.hasPrefix("[[") {       // a short list written on one line
        let inner = String(t.dropFirst().dropLast())
        return .list(splitTopLevel(inner).map { yamlScalar($0) })
    }
    return .scalar(t)
}

/// Splits on commas that are not inside quotes or brackets.
func splitTopLevel(_ s: String) -> [String] {
    var out: [String] = []
    var cur = ""
    var depth = 0
    var quote: Character? = nil
    for c in s {
        if let q = quote { cur.append(c); if c == q { quote = nil }; continue }
        if c == "\"" || c == "'" { quote = c; cur.append(c); continue }
        if "([{".contains(c) { depth += 1 }
        if ")]}".contains(c) { depth -= 1 }
        if c == ",", depth == 0 { out.append(cur); cur = ""; continue }
        cur.append(c)
    }
    if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur) }
    return out.map { $0.trimmingCharacters(in: .whitespaces) }
}

/// Parses the part of YAML that base files use: nested maps, lists and scalars by indentation.
func parseYaml(_ text: String) -> Yaml {
    var lines: [(indent: Int, text: String)] = []
    for raw in text.components(separatedBy: "\n") {
        let line = raw.replacingOccurrences(of: "\t", with: "  ")
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
        lines.append((line.prefix { $0 == " " }.count, trimmed))
    }
    var i = 0
    func keyValue(_ t: String) -> (String, String?)? {
        let ns = t as NSString
        guard let m = yamlKey.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let key = yamlScalar(ns.substring(with: m.range(at: 1))).string ?? ""
        let value = m.range(at: 2).location == NSNotFound ? nil : ns.substring(with: m.range(at: 2))
        return (key, value?.isEmpty == true ? nil : value)
    }
    func block(_ indent: Int) -> Yaml {
        guard i < lines.count else { return .scalar("") }
        if lines[i].text.hasPrefix("- ") || lines[i].text == "-" {
            var items: [Yaml] = []
            while i < lines.count, lines[i].indent == indent, lines[i].text.hasPrefix("-") {
                let rest = String(lines[i].text.dropFirst()).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    i += 1
                    items.append(i < lines.count && lines[i].indent > indent ? block(lines[i].indent) : .scalar(""))
                } else if keyValue(rest) != nil {
                    lines[i] = (indent + 2, rest)       // the item is a map; its first key sits on the dash line
                    items.append(block(indent + 2))
                } else {
                    items.append(yamlScalar(rest))
                    i += 1
                }
            }
            return .list(items)
        }
        var pairs: [(String, Yaml)] = []
        while i < lines.count, lines[i].indent == indent, let (key, value) = keyValue(lines[i].text) {
            i += 1
            if let v = value {
                pairs.append((key, yamlScalar(v)))
            } else if i < lines.count, lines[i].indent > indent || (lines[i].indent == indent && lines[i].text.hasPrefix("- ")) {
                pairs.append((key, block(lines[i].indent)))
            } else {
                pairs.append((key, .scalar("")))
            }
        }
        if pairs.isEmpty, i < lines.count { i += 1 }      // a line this reader does not understand: skip it
        return .map(pairs)
    }
    return lines.isEmpty ? .map([]) : block(lines[0].indent)
}

// MARK: - Values

indirect enum BaseValue {
    case null
    case bool(Bool)
    case num(Double)
    case str(String)
    case link(String)
    case list([BaseValue])
    case date(Date)
    case dur(Double)        // seconds

    var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .num(let n): return n != 0
        case .str(let s): return !s.isEmpty
        case .list(let l): return !l.isEmpty
        default: return true
        }
    }
    var isEmpty: Bool {
        switch self {
        case .null: return true
        case .str(let s): return s.trimmingCharacters(in: .whitespaces).isEmpty
        case .list(let l): return l.isEmpty
        default: return false
        }
    }
    /// How the value is written in a table cell.
    var shown: String {
        switch self {
        case .null: return ""
        case .bool(let b): return b ? "✓" : ""
        case .num(let n): return baseNumber(n)
        case .str(let s): return s
        case .link(let l): return wikiParts(l).shown
        case .list(let l): return l.map { $0.shown }.filter { !$0.isEmpty }.joined(separator: ", ")
        case .date(let d): return baseDate(d)
        case .dur(let s):
            let days = (s / 86400).rounded()
            return abs(s) >= 86400 ? "\(baseNumber(days)) day\(abs(days) == 1 ? "" : "s")" : "\(baseNumber((s / 3600).rounded())) h"
        }
    }
}

func baseNumber(_ n: Double) -> String {
    if n == n.rounded(), abs(n) < 1e15 { return String(Int(n)) }
    return String(format: "%.2f", n)
}

private let baseDay: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()
private let baseMinute: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f
}()
private let baseDateShape = rx("^\\d{4}-\\d{2}-\\d{2}(?:[T ]\\d{2}:\\d{2}(?::\\d{2})?[.\\d]*(?:Z|[+-]\\d{2}:?\\d{2})?)?$")

func baseDate(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return (c.hour ?? 0) == 0 && (c.minute ?? 0) == 0 ? baseDay.string(from: d) : baseMinute.string(from: d)
}

func parseBaseDate(_ s: String) -> Date? {
    let t = s.trimmingCharacters(in: .whitespaces)
    let ns = t as NSString
    guard baseDateShape.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) != nil else { return nil }
    guard let day = baseDay.date(from: ns.substring(to: 10)) else { return nil }
    if ns.length >= 16, let full = baseMinute.date(from: ns.substring(to: 10) + " " + ns.substring(with: NSRange(location: 11, length: 5))) { return full }
    return day
}

/// `[[Target|alias]]` or `Target|alias` -> the note it points at and the text to show.
func wikiParts(_ raw: String) -> (target: String, shown: String) {
    var t = raw.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("[["), t.hasSuffix("]]") { t = String(t.dropFirst(2).dropLast(2)) }
    let parts = t.components(separatedBy: "|")
    let target = linkTarget(parts[0])
    return (target, parts.count > 1 ? parts[1] : target)
}

private func isWiki(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespaces)
    return t.hasPrefix("[[") && t.hasSuffix("]]") && !t.dropFirst(2).dropLast(2).contains("[[")
}

/// A frontmatter value as written -> a typed value.
func baseValue(_ raw: String) -> BaseValue {
    let t = raw.trimmingCharacters(in: .whitespaces)
    if t.isEmpty || t == "null" || t == "~" { return .null }
    if t == "true" { return .bool(true) }
    if t == "false" { return .bool(false) }
    if isWiki(t) { return .link(String(t.dropFirst(2).dropLast(2))) }
    if t.hasPrefix("["), t.hasSuffix("]") { return .list(splitTopLevel(String(t.dropFirst().dropLast())).map { baseValue(unquote($0)) }) }
    if let n = Double(t), t.first.map({ $0.isNumber || $0 == "-" || $0 == "." }) == true { return .num(n) }
    if let d = parseBaseDate(t) { return .date(d) }
    return .str(t)
}

func baseEqual(_ a: BaseValue, _ b: BaseValue) -> Bool {
    func key(_ v: BaseValue) -> String? {
        switch v {
        case .link(let l): return "l:" + wikiParts(l).target.lowercased()
        case .str(let s): return isWiki(s) ? "l:" + wikiParts(s).target.lowercased() : "s:" + s
        case .num(let n): return "n:\(n)"
        case .bool(let b): return "b:\(b)"
        case .date(let d): return "d:\(d.timeIntervalSince1970)"
        case .dur(let d): return "n:\(d)"
        case .null: return "null"
        case .list: return nil
        }
    }
    if case .list(let x) = a, case .list(let y) = b { return x.count == y.count && zip(x, y).allSatisfy { baseEqual($0, $1) } }
    guard let ka = key(a), let kb = key(b) else { return false }
    if ka == kb { return true }
    // A link and plain text naming the same note count as equal.
    if ka.hasPrefix("l:"), kb.hasPrefix("s:") { return ka.dropFirst(2) == kb.dropFirst(2).lowercased() }
    if kb.hasPrefix("l:"), ka.hasPrefix("s:") { return kb.dropFirst(2) == ka.dropFirst(2).lowercased() }
    return false
}

/// Ordering for sorting and for `<` `>`: empty values last, numbers and dates by value, text the way Finder sorts names.
func baseCompare(_ a: BaseValue, _ b: BaseValue) -> ComparisonResult {
    func number(_ v: BaseValue) -> Double? {
        switch v {
        case .num(let n): return n
        case .dur(let n): return n
        case .date(let d): return d.timeIntervalSince1970
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }
    if a.isEmpty || b.isEmpty { return a.isEmpty == b.isEmpty ? .orderedSame : (a.isEmpty ? .orderedDescending : .orderedAscending) }
    if let x = number(a), let y = number(b) { return x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame }
    return a.shown.localizedStandardCompare(b.shown)
}

// MARK: - Expressions

indirect enum BaseExpr {
    case value(BaseValue)
    case ident(String)
    case member(BaseExpr, String)
    case index(BaseExpr, BaseExpr)
    case call(BaseExpr, [BaseExpr])
    case unary(String, BaseExpr)
    case binary(String, BaseExpr, BaseExpr)
    case array([BaseExpr])
}

private enum BaseToken: Equatable {
    case num(Double), str(String), ident(String), op(String)
}

private func baseTokens(_ s: String) -> [BaseToken]? {
    var out: [BaseToken] = []
    let chars = Array(s)
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if c == " " || c == "\t" || c == "\n" { i += 1; continue }
        if c == "\"" || c == "'" {
            var text = ""
            i += 1
            while i < chars.count, chars[i] != c {
                if chars[i] == "\\", i + 1 < chars.count { i += 1 }
                text.append(chars[i])
                i += 1
            }
            guard i < chars.count else { return nil }
            i += 1
            out.append(.str(text))
        } else if c.isNumber {
            var text = ""
            while i < chars.count, chars[i].isNumber || (chars[i] == "." && i + 1 < chars.count && chars[i + 1].isNumber) { text.append(chars[i]); i += 1 }
            out.append(.num(Double(text) ?? 0))
        } else if c.isLetter || c == "_" {
            var text = ""
            while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { text.append(chars[i]); i += 1 }
            out.append(.ident(text))
        } else {
            let two = i + 1 < chars.count ? String([c, chars[i + 1]]) : ""
            if ["==", "!=", ">=", "<=", "&&", "||"].contains(two) { out.append(.op(two)); i += 2 }
            else if "!<>+-*/%.,()[]".contains(c) { out.append(.op(String(c))); i += 1 }
            else { return nil }
        }
    }
    return out
}

/// Parses one filter or formula. Nil when it is not something this reader understands.
func parseBaseExpr(_ source: String) -> BaseExpr? {
    guard let tokens = baseTokens(source), !tokens.isEmpty else { return nil }
    var i = 0
    var failed = false
    func peek() -> BaseToken? { i < tokens.count ? tokens[i] : nil }
    func take(_ op: String) -> Bool {
        if peek() == .op(op) { i += 1; return true }
        return false
    }
    let levels: [[String]] = [["||"], ["&&"], ["==", "!="], ["<", ">", "<=", ">="], ["+", "-"], ["*", "/", "%"]]
    func arguments(until close: String) -> [BaseExpr] {
        var args: [BaseExpr] = []
        if take(close) { return args }
        repeat { args.append(binary(0)) } while take(",")
        if !take(close) { failed = true }
        return args
    }
    func primary() -> BaseExpr {
        guard let t = peek() else { failed = true; return .value(.null) }
        i += 1
        switch t {
        case .num(let n): return .value(.num(n))
        case .str(let s): return .value(.str(s))
        case .ident(let name):
            if name == "true" { return .value(.bool(true)) }
            if name == "false" { return .value(.bool(false)) }
            if name == "null" { return .value(.null) }
            return .ident(name)
        case .op("("):
            let e = binary(0)
            if !take(")") { failed = true }
            return e
        case .op("["):
            return .array(arguments(until: "]"))
        default:
            failed = true
            return .value(.null)
        }
    }
    func postfix() -> BaseExpr {
        var e = primary()
        while !failed {
            if take(".") {
                guard case .ident(let name)? = peek() else { failed = true; break }
                i += 1
                e = .member(e, name)
            } else if take("(") {
                e = .call(e, arguments(until: ")"))
            } else if take("[") {
                let key = binary(0)
                if !take("]") { failed = true }
                e = .index(e, key)
            } else { break }
        }
        return e
    }
    func unary() -> BaseExpr {
        if take("!") { return .unary("!", unary()) }
        if take("-") { return .unary("-", unary()) }
        return postfix()
    }
    func binary(_ level: Int) -> BaseExpr {
        if level == levels.count { return unary() }
        var left = binary(level + 1)
        while !failed, case .op(let op)? = peek(), levels[level].contains(op) {
            i += 1
            left = .binary(op, left, binary(level + 1))
        }
        return left
    }
    let e = binary(0)
    return failed || i != tokens.count ? nil : e
}

/// What a base can ask about one note.
struct BaseRow {
    var name: String
    var folder: String = ""
    var path: String = ""
    var tags: [String] = []             // without "#", lowercased
    var links: [String] = []            // link targets, lowercased
    var props: [(key: String, value: BaseValue)] = []
    var mtime: Date = .distantPast
    var ctime: Date = .distantPast
    var size: Int = 0

    func prop(_ key: String) -> BaseValue {
        if let hit = props.first(where: { $0.key == key }) { return hit.value }
        let low = key.lowercased()
        return props.first { $0.key.lowercased() == low }?.value ?? .null
    }
    func hasTag(_ tag: String) -> Bool {
        let t = tag.lowercased().replacingOccurrences(of: "#", with: "")
        return tags.contains { $0 == t || $0.hasPrefix(t + "/") }
    }
}

struct BaseContext {
    let row: BaseRow
    let formulas: [String: BaseExpr]
    let now: Date
    var depth = 0
}

func evalBase(_ e: BaseExpr, _ ctx: BaseContext) -> BaseValue {
    func text(_ v: BaseValue) -> String { if case .link(let l) = v { return wikiParts(l).target }; return v.shown }
    func number(_ v: BaseValue) -> Double? {
        switch v {
        case .num(let n): return n
        case .dur(let n): return n
        case .str(let s): return Double(s)
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }
    func file(_ name: String) -> BaseValue {
        switch name {
        case "name", "basename": return .str(ctx.row.name)
        case "path": return .str(ctx.row.path)
        case "folder": return .str(ctx.row.folder)
        case "ext": return .str("md")
        case "tags": return .list(ctx.row.tags.map { .str($0) })
        case "links": return .list(ctx.row.links.map { .link($0) })
        case "mtime": return .date(ctx.row.mtime)
        case "ctime": return .date(ctx.row.ctime)
        case "size": return .num(Double(ctx.row.size))
        case "file": return .link(ctx.row.name)
        default: return .null
        }
    }
    func formula(_ name: String) -> BaseValue {
        guard ctx.depth < 8, let f = ctx.formulas[name] else { return .null }
        var inner = ctx
        inner.depth += 1
        return evalBase(f, inner)
    }
    func isName(_ e: BaseExpr, _ name: String) -> Bool { if case .ident(let n) = e { return n == name }; return false }

    switch e {
    case .value(let v): return v
    case .array(let items): return .list(items.map { evalBase($0, ctx) })
    case .ident(let name): return ctx.row.prop(name)
    case .unary(let op, let inner):
        let v = evalBase(inner, ctx)
        if op == "!" { return .bool(!v.truthy) }
        return number(v).map { .num(-$0) } ?? .null
    case .index(let target, let keyExpr):
        let key = evalBase(keyExpr, ctx)
        if isName(target, "note"), case .str(let k) = key { return ctx.row.prop(k) }
        if isName(target, "formula"), case .str(let k) = key { return formula(k) }
        if isName(target, "file"), case .str(let k) = key { return file(k) }
        if case .list(let l) = evalBase(target, ctx), case .num(let n) = key, l.indices.contains(Int(n)) { return l[Int(n)] }
        return .null
    case .member(let target, let name):
        if isName(target, "file") { return file(name) }
        if isName(target, "note") { return ctx.row.prop(name) }
        if isName(target, "formula") { return formula(name) }
        let v = evalBase(target, ctx)
        switch (v, name) {
        case (.list(let l), "length"): return .num(Double(l.count))
        case (.str(let s), "length"): return .num(Double(s.count))
        case (.dur(let s), "days"): return .num((s / 86400).rounded(.towardZero))
        case (.dur(let s), "hours"): return .num((s / 3600).rounded(.towardZero))
        case (.dur(let s), "minutes"): return .num((s / 60).rounded(.towardZero))
        case (.dur(let s), "seconds"): return .num(s)
        case (.dur(let s), "weeks"): return .num((s / 604800).rounded(.towardZero))
        case (.date(let d), "year"): return .num(Double(Calendar.current.component(.year, from: d)))
        case (.date(let d), "month"): return .num(Double(Calendar.current.component(.month, from: d)))
        case (.date(let d), "day"): return .num(Double(Calendar.current.component(.day, from: d)))
        default: return .null
        }
    case .binary(let op, let l, let r):
        if op == "&&" { return .bool(evalBase(l, ctx).truthy && evalBase(r, ctx).truthy) }
        if op == "||" { return .bool(evalBase(l, ctx).truthy || evalBase(r, ctx).truthy) }
        let a = evalBase(l, ctx), b = evalBase(r, ctx)
        switch op {
        case "==": return .bool(baseEqual(a, b))
        case "!=": return .bool(!baseEqual(a, b))
        case "<", ">", "<=", ">=":
            if a.isEmpty || b.isEmpty { return .bool(false) }
            let c = baseCompare(a, b)
            return .bool(op == "<" ? c == .orderedAscending : op == ">" ? c == .orderedDescending
                         : op == "<=" ? c != .orderedDescending : c != .orderedAscending)
        case "+":
            if case .date(let d) = a, case .dur(let s) = b { return .date(d.addingTimeInterval(s)) }
            if case .str = a { return .str(text(a) + text(b)) }
            if case .str = b { return .str(text(a) + text(b)) }
            if let x = number(a), let y = number(b) { return .num(x + y) }
            return .null
        case "-":
            if case .date(let x) = a, case .date(let y) = b { return .dur(x.timeIntervalSince(y)) }
            if case .date(let d) = a, case .dur(let s) = b { return .date(d.addingTimeInterval(-s)) }
            if let x = number(a), let y = number(b) { return .num(x - y) }
            return .null
        case "*": if let x = number(a), let y = number(b) { return .num(x * y) }; return .null
        case "/": if let x = number(a), let y = number(b), y != 0 { return .num(x / y) }; return .null
        case "%": if let x = number(a), let y = number(b), y != 0 { return .num(x.truncatingRemainder(dividingBy: y)) }; return .null
        default: return .null
        }
    case .call(let callee, let args):
        func arg(_ n: Int) -> BaseValue { n < args.count ? evalBase(args[n], ctx) : .null }
        if case .ident(let fn) = callee {
            switch fn {
            case "if": return arg(0).truthy ? arg(1) : arg(2)
            case "link": return .link(text(arg(0)))
            case "today": return .date(Calendar.current.startOfDay(for: ctx.now))
            case "now": return .date(ctx.now)
            case "date": if case .date = arg(0) { return arg(0) }; return parseBaseDate(text(arg(0))).map { .date($0) } ?? .null
            case "number": return number(arg(0)).map { .num($0) } ?? .null
            case "list": if case .list = arg(0) { return arg(0) }; return arg(0).isEmpty ? .list([]) : .list([arg(0)])
            case "min": return args.map { evalBase($0, ctx) }.filter { !$0.isEmpty }.min { baseCompare($0, $1) == .orderedAscending } ?? .null
            case "max": return args.map { evalBase($0, ctx) }.filter { !$0.isEmpty }.max { baseCompare($0, $1) == .orderedAscending } ?? .null
            default: return .null
            }
        }
        guard case .member(let target, let method) = callee else { return .null }
        if isName(target, "file") {
            switch method {
            case "hasTag": return .bool((0..<args.count).contains { ctx.row.hasTag(text(arg($0))) })
            case "inFolder":
                let f = text(arg(0)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return .bool(ctx.row.folder == f || ctx.row.folder.hasPrefix(f + "/"))
            case "hasProperty":
                let k = text(arg(0)).lowercased()
                return .bool(ctx.row.props.contains { $0.key.lowercased() == k })
            case "hasLink": return .bool(ctx.row.links.contains(wikiParts(text(arg(0))).target.lowercased()))
            default: return .null
            }
        }
        let v = evalBase(target, ctx)
        func holds(_ x: BaseValue) -> Bool {
            switch v {
            case .list(let l): return l.contains { baseEqual($0, x) }
            case .null: return false
            default: return !text(x).isEmpty && text(v).contains(text(x))
            }
        }
        switch method {
        case "contains": return .bool(holds(arg(0)))
        case "containsAny": return .bool((0..<args.count).contains { holds(arg($0)) })
        case "containsAll": return .bool((0..<args.count).allSatisfy { holds(arg($0)) })
        case "isEmpty": return .bool(v.isEmpty)
        case "isTruthy": return .bool(v.truthy)
        case "startsWith": return .bool(text(v).hasPrefix(text(arg(0))))
        case "endsWith": return .bool(text(v).hasSuffix(text(arg(0))))
        case "lower": return .str(text(v).lowercased())
        case "upper": return .str(text(v).uppercased())
        case "trim": return .str(text(v).trimmingCharacters(in: .whitespaces))
        case "toString": return .str(text(v))
        case "round":
            guard let n = number(v) else { return .null }
            let p = pow(10, number(arg(0)) ?? 0)
            return .num((n * p).rounded() / p)
        case "abs": return number(v).map { .num(abs($0)) } ?? .null
        case "toFixed": return number(v).map { .str(String(format: "%.\(Int(number(arg(0)) ?? 0))f", $0)) } ?? .null
        case "join": if case .list(let l) = v { return .str(l.map(text).joined(separator: text(arg(0)))) }; return .str(text(v))
        case "date": if case .date(let d) = v { return .date(Calendar.current.startOfDay(for: d)) }; return .null
        default: return .null
        }
    }
}

// MARK: - A base file

indirect enum BaseFilter {
    case expr(BaseExpr?, String)        // nil when the line could not be read; the text is kept to say so
    case and([BaseFilter])
    case or([BaseFilter])
    case not([BaseFilter])

    static func from(_ y: Yaml?) -> BaseFilter? {
        guard let y = y else { return nil }
        switch y {
        case .scalar(let s): return s.isEmpty ? nil : .expr(parseBaseExpr(s), s)
        case .list(let l): return .and(l.compactMap { from($0) })
        case .map(let pairs):
            let parts: [BaseFilter] = pairs.compactMap { key, value in
                let inner = value.items.isEmpty ? [from(value)].compactMap { $0 } : value.items.compactMap { from($0) }
                switch key {
                case "and": return .and(inner)
                case "or": return .or(inner)
                case "not": return .not(inner)
                default: return nil
                }
            }
            return parts.count == 1 ? parts[0] : .and(parts)
        }
    }

    func matches(_ ctx: BaseContext) -> Bool {
        switch self {
        case .expr(let e, _): return e.map { evalBase($0, ctx).truthy } ?? false
        case .and(let l): return l.allSatisfy { $0.matches(ctx) }
        case .or(let l): return l.contains { $0.matches(ctx) }
        case .not(let l): return !l.contains { $0.matches(ctx) }
        }
    }

    /// Filter lines that could not be read, so the view can say what it left out.
    var unread: [String] {
        switch self {
        case .expr(let e, let s): return e == nil ? [s] : []
        case .and(let l), .or(let l), .not(let l): return l.flatMap { $0.unread }
        }
    }
}

struct BaseViewSpec {
    var name: String
    var type: String
    var filter: BaseFilter?
    var order: [String]
    var sort: [(property: String, descending: Bool)]
    var groupBy: (property: String, descending: Bool)?
    var groupOrder: [String]
    var summaries: [(property: String, kind: String)]
    var widths: [String: CGFloat]
    var limit: Int?
}

struct BaseFile {
    var filter: BaseFilter?
    var formulas: [String: BaseExpr] = [:]
    var displayNames: [String: String] = [:]
    var views: [BaseViewSpec] = []
}

/// `note.Company` and `Company` are the same column.
func basePropId(_ raw: String) -> String {
    let t = raw.trimmingCharacters(in: .whitespaces)
    return t.hasPrefix("note.") ? String(t.dropFirst(5)) : t
}

func parseBase(_ text: String) -> BaseFile {
    let y = parseYaml(text)
    var base = BaseFile()
    base.filter = BaseFilter.from(y["filters"])
    for (name, value) in y["formulas"]?.pairs ?? [] {
        if let source = value.string, let e = parseBaseExpr(source) { base.formulas[name] = e }
    }
    for (name, value) in y["properties"]?.pairs ?? [] {
        if let shown = value["displayName"]?.string, !shown.isEmpty { base.displayNames[basePropId(name)] = shown }
    }
    func sortKey(_ y: Yaml?) -> (String, Bool)? {
        guard let p = y?["property"]?.string, !p.isEmpty else { return nil }
        return (basePropId(p), (y?["direction"]?.string ?? "ASC").uppercased() == "DESC")
    }
    for v in y["views"]?.items ?? [] {
        var widths: [String: CGFloat] = [:]
        for (k, w) in v["columnSize"]?.pairs ?? [] { if let n = Double(w.string ?? "") { widths[basePropId(k)] = CGFloat(n) } }
        base.views.append(BaseViewSpec(
            name: v["name"]?.string ?? "View",
            type: v["type"]?.string ?? "table",
            filter: BaseFilter.from(v["filters"]),
            order: (v["order"]?.items ?? []).compactMap { $0.string }.map(basePropId),
            sort: (v["sort"]?.items ?? []).compactMap { sortKey($0) }.map { (property: $0.0, descending: $0.1) },
            groupBy: sortKey(v["groupBy"]).map { (property: $0.0, descending: $0.1) },
            groupOrder: (v["groupOrder"]?.items ?? []).compactMap { $0.string },
            summaries: (v["summaries"]?.pairs ?? []).compactMap { k, kind in kind.string.map { (property: basePropId(k), kind: $0) } },
            widths: widths,
            limit: Int(v["limit"]?.string ?? "")))
    }
    if base.views.isEmpty {
        base.views = [BaseViewSpec(name: "Table", type: "table", filter: nil, order: [], sort: [], groupBy: nil, groupOrder: [], summaries: [], widths: [:], limit: nil)]
    }
    return base
}

struct BaseTable {
    struct Column { let id: String; let title: String; let width: CGFloat }
    struct Line { let note: String; let cells: [String] }
    var columns: [Column] = []
    var groups: [(title: String?, lines: [Line])] = []
    var summaries: [String] = []
    var unread: [String] = []
    var count: Int { groups.reduce(0) { $0 + $1.lines.count } }
}

/// Runs one view of a base over the vault's notes. Pure: the same rows and clock give the same table.
func runBase(_ base: BaseFile, view index: Int, rows: [BaseRow], now: Date) -> BaseTable {
    guard base.views.indices.contains(index) else { return BaseTable() }
    let view = base.views[index]
    func value(_ id: String, _ ctx: BaseContext) -> BaseValue {
        if id.hasPrefix("file.") || id.hasPrefix("formula.") { return evalBase(parseBaseExpr(id) ?? .value(.null), ctx) }
        return ctx.row.prop(id)
    }
    var kept: [BaseContext] = []
    for row in rows {
        let ctx = BaseContext(row: row, formulas: base.formulas, now: now)
        if base.filter?.matches(ctx) ?? true, view.filter?.matches(ctx) ?? true { kept.append(ctx) }
    }
    let sort = view.sort.isEmpty ? [(property: "file.name", descending: false)] : view.sort
    kept.sort { a, b in
        for key in sort {
            let c = baseCompare(value(key.property, a), value(key.property, b))
            if c != .orderedSame {
                // Notes with no value stay at the bottom whichever way the column is sorted.
                if value(key.property, a).isEmpty != value(key.property, b).isEmpty { return c == .orderedAscending }
                return key.descending ? c == .orderedDescending : c == .orderedAscending
            }
        }
        return a.row.name.localizedStandardCompare(b.row.name) == .orderedAscending
    }
    if let limit = view.limit, limit > 0, kept.count > limit { kept = Array(kept.prefix(limit)) }

    var table = BaseTable()
    let ids = view.order.isEmpty ? ["file.name"] : view.order
    table.columns = ids.map { id in
        let fallback = id == "file.name" ? "Name" : id.hasPrefix("formula.") ? String(id.dropFirst(8)) : id.hasPrefix("file.") ? String(id.dropFirst(5)) : id
        return BaseTable.Column(id: id, title: base.displayNames[id] ?? fallback, width: view.widths[id] ?? (id == "file.name" ? 300 : 150))
    }
    func line(_ ctx: BaseContext) -> BaseTable.Line {
        BaseTable.Line(note: ctx.row.name, cells: ids.map { value($0, ctx).shown })
    }
    if let group = view.groupBy {
        var order: [String] = []
        var buckets: [String: [BaseContext]] = [:]
        var sample: [String: BaseValue] = [:]
        for ctx in kept {
            let v = value(group.property, ctx)
            let key = v.shown
            if buckets[key] == nil { order.append(key); sample[key] = v }
            buckets[key, default: []].append(ctx)
        }
        order.sort { a, b in
            let ia = view.groupOrder.firstIndex(of: a), ib = view.groupOrder.firstIndex(of: b)
            if ia != nil || ib != nil { return (ia ?? Int.max) < (ib ?? Int.max) }
            if a.isEmpty != b.isEmpty { return b.isEmpty }
            let c = baseCompare(sample[a] ?? .null, sample[b] ?? .null)
            return group.descending ? c == .orderedDescending : c == .orderedAscending
        }
        table.groups = order.map { key in (title: key.isEmpty ? "No value" : key, lines: (buckets[key] ?? []).map(line)) }
    } else {
        table.groups = [(title: nil, lines: kept.map(line))]
    }
    for s in view.summaries {
        let values = kept.map { value(s.property, $0) }
        let filled = values.filter { !$0.isEmpty }
        let numbers: [Double] = filled.compactMap { if case .num(let n) = $0 { return n }; if case .str(let t) = $0 { return Double(t) }; return nil }
        let label = base.displayNames[s.property] ?? s.property
        var result: String? = nil
        switch s.kind.lowercased() {
        case "sum": result = baseNumber(numbers.reduce(0, +))
        case "average": result = numbers.isEmpty ? "" : baseNumber(numbers.reduce(0, +) / Double(numbers.count))
        case "min": result = numbers.min().map(baseNumber)
        case "max": result = numbers.max().map(baseNumber)
        case "median":
            let sorted = numbers.sorted()
            result = sorted.isEmpty ? "" : baseNumber(sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2)
        case "empty": result = String(values.count - filled.count)
        case "filled": result = String(filled.count)
        case "unique": result = String(Set(filled.map { $0.shown }).count)
        default: break
        }
        if let r = result { table.summaries.append("\(label): \(s.kind.lowercased()) \(r)") }
    }
    table.unread = (base.filter?.unread ?? []) + (view.filter?.unread ?? [])
    return table
}

/// A note's text and file facts -> the row a base asks its questions of.
func baseRow(name: String, folder: String, path: String, text: String, mtime: Date, ctime: Date) -> BaseRow {
    var row = BaseRow(name: name, folder: folder, path: path, mtime: mtime, ctime: ctime, size: text.utf8.count)
    let parts = splitFront(text)
    var tags: [String] = []
    for p in parseProps(parts.front) {
        let value: BaseValue = p.list.map { .list($0.map(baseValue)) } ?? baseValue(p.value)
        row.props.append((p.key, value))
        if p.key.lowercased() == "tags" || p.key.lowercased() == "tag" {
            let raw = p.list ?? p.value.components(separatedBy: CharacterSet(charactersIn: ", "))
            tags += raw.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " #[]\"'")).lowercased() }.filter { !$0.isEmpty }
        }
    }
    let body = parts.body as NSString
    if parts.body.contains("#") {
        for m in RX.tag.matches(in: parts.body, range: NSRange(location: 0, length: body.length)) {
            tags.append(String(body.substring(with: m.range).dropFirst()).lowercased())
        }
    }
    let all = text as NSString
    var links: [String] = []
    if text.contains("[[") {
        for m in RX.link.matches(in: text, range: NSRange(location: 0, length: all.length)) {
            links.append(linkTarget(all.substring(with: m.range(at: 1))).lowercased())
        }
    }
    row.tags = Array(Set(tags)).sorted()
    row.links = Array(Set(links)).sorted()
    return row
}

/// `Name.base#View` (as written in a link) -> the base's name and the view asked for.
func baseLinkParts(_ target: String) -> (name: String, view: String?)? {
    let parts = target.components(separatedBy: "#")
    let file = (parts[0].components(separatedBy: "/").last ?? parts[0]).trimmingCharacters(in: .whitespaces)
    guard file.lowercased().hasSuffix(".base"), file.count > 5 else { return nil }
    let view = parts.count > 1 ? parts[1].components(separatedBy: "|")[0].trimmingCharacters(in: .whitespaces) : ""
    return (String(file.dropLast(5)), view.isEmpty ? nil : view)
}

// MARK: - The view

/// One base, shown as a table with a tab per view. Read-only: a double-click opens the note.
final class BaseView: NSView, NSTableViewDataSource, NSTableViewDelegate, Reloadable {
    override var isFlipped: Bool { true }
    weak var app: AppController?
    let url: URL
    private let title = NSTextField(labelWithString: "")
    private let info = NSTextField(labelWithString: "")
    private let footer = NSTextField(labelWithString: "")
    private let picker = NSSegmentedControl()
    private let table = NSTableView()
    private let tableScroll = NSScrollView()
    private var base = BaseFile()
    private var result = BaseTable()
    private var items: [(group: String?, line: BaseTable.Line?)] = []
    private var wanted: String?

    init(app: AppController, url: URL, view: String?) {
        self.app = app
        self.url = url
        self.wanted = view
        super.init(frame: .zero)
        title.stringValue = url.deletingPathExtension().lastPathComponent
        title.font = Theme.named(bold: true, size: 22)
        title.textColor = Theme.text
        title.lineBreakMode = .byTruncatingTail
        info.font = Theme.small
        info.textColor = Theme.muted
        info.lineBreakMode = .byTruncatingTail
        footer.font = Theme.small
        footer.textColor = Theme.muted
        footer.lineBreakMode = .byTruncatingTail
        picker.trackingMode = .selectOne
        picker.target = self
        picker.action = #selector(changed)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.floatsGroupRows = false
        table.target = self
        table.doubleAction = #selector(openRow)
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.borderType = .lineBorder
        [title, picker, info, tableScroll, footer].forEach(addSubview)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() {
        wanted = base.views.indices.contains(picker.selectedSegment) ? base.views[picker.selectedSegment].name : nil
        show()
    }

    func reload() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            info.stringValue = "This base could not be read."
            return
        }
        base = parseBase(text)
        picker.segmentCount = base.views.count
        for (i, v) in base.views.enumerated() { picker.setLabel(v.name, forSegment: i) }
        picker.isHidden = base.views.count < 2
        show()
    }

    private func show() {
        guard let app = app else { return }
        let index = max(0, base.views.firstIndex { $0.name.lowercased() == wanted?.lowercased() } ?? 0)
        picker.selectedSegment = index
        result = runBase(base, view: index, rows: app.vault.baseRows(), now: Date())
        items = []
        for group in result.groups {
            if let t = group.title { items.append((group: "\(t)  (\(group.lines.count))", line: nil)) }
            items += group.lines.map { (group: nil, line: $0) }
        }
        table.tableColumns.forEach { table.removeTableColumn($0) }
        for (i, c) in result.columns.enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(i)))
            column.title = c.title
            column.width = c.width
            column.minWidth = 50
            table.addTableColumn(column)
        }
        let type = base.views[index].type
        var notes = ["\(result.count) note\(result.count == 1 ? "" : "s")"]
        if type != "table" { notes.append("\(type) view, shown here as a table") }
        if !result.unread.isEmpty { notes.append("a filter was not understood and matches nothing: " + result.unread.joined(separator: "; ")) }
        notes.append("Double-click to open")
        info.stringValue = notes.joined(separator: "  ·  ")
        footer.stringValue = result.summaries.joined(separator: "     ")
        table.reloadData()
        resizeSubviews(withOldSize: bounds.size)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let w = bounds.width
        title.frame = NSRect(x: 0, y: 0, width: w, height: 32)
        var y: CGFloat = 44
        if !picker.isHidden {
            picker.sizeToFit()
            picker.frame = NSRect(x: 0, y: y, width: min(w, picker.frame.width), height: 26)
            y += 34
        }
        info.frame = NSRect(x: 2, y: y, width: w - 2, height: 18)
        y += 26
        let foot: CGFloat = footer.stringValue.isEmpty ? 0 : 26
        tableScroll.frame = NSRect(x: 0, y: y, width: w, height: max(60, bounds.height - y - foot))
        footer.frame = NSRect(x: 2, y: bounds.height - 20, width: w - 2, height: 18)
        footer.isHidden = foot == 0
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { items.indices.contains(row) && items[row].group != nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { items.indices.contains(row) && items[row].line != nil }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let field = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        guard items.indices.contains(row) else { return field }
        if let group = items[row].group {
            field.stringValue = group
            field.font = Theme.named(bold: true, size: 13)
            field.textColor = Theme.text
            return field
        }
        let column = Int(tableColumn?.identifier.rawValue ?? "") ?? 0
        let cells = items[row].line?.cells ?? []
        field.stringValue = cells.indices.contains(column) ? cells[column] : ""
        field.font = Theme.small
        field.textColor = result.columns.indices.contains(column) && result.columns[column].id == "file.name" ? Theme.link : Theme.text
        field.toolTip = field.stringValue.count > 30 ? field.stringValue : nil
        return field
    }

    @objc private func openRow() {
        guard items.indices.contains(table.clickedRow), let line = items[table.clickedRow].line else { return }
        app?.open(line.note)
    }
}
