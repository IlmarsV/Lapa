import AppKit

// MARK: - Theme

enum Theme {
    static var size: CGFloat = 15
    static let tab: CGFloat = 28
    static var column: CGFloat = 760
    static var lineHeight: CGFloat = 1.22
    static var family = "iA Writer Quattro S"
    static var monoFamily = ""
    static var livePreview = true
    static var font = NSFont.systemFont(ofSize: 15)
    static var bold = NSFont.boldSystemFont(ofSize: 15)
    static var small = NSFont.systemFont(ofSize: 13)
    static var mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let text = NSColor.textColor
    static let muted = NSColor.secondaryLabelColor
    static let faint = NSColor.tertiaryLabelColor
    static var guide = NSColor.separatorColor
    static var bullet = NSColor.textColor
    static var background = NSColor.textBackgroundColor
    static let defaultLink = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.47, green: 0.74, blue: 0.90, alpha: 1)
            : NSColor(srgbRed: 0.09, green: 0.40, blue: 0.60, alpha: 1)
    }
    static var link = defaultLink
    static var spaceW: CGFloat = 4
    static var dashW: CGFloat = 6

    static func named(bold: Bool, size: CGFloat) -> NSFont {
        if family == "System" { return NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular) }
        for name in [family, "iA Writer Quattro S"] {
            if let f = NSFontManager.shared.font(withFamily: name, traits: bold ? .boldFontMask : [], weight: bold ? 9 : 5, size: size) { return f }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    static func width(_ s: String, _ font: NSFont = Theme.font) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: font]).width
    }

    static func color(hex: String) -> NSColor? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    static func hex(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "" }
        return String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }

    private static func pair(light: String, dark: String) -> NSColor {
        NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? color(hex: dark) : color(hex: light)) ?? .textBackgroundColor
        }
    }

    /// Reads every look setting. Called at launch and whenever a setting changes.
    static func apply(_ s: Settings) {
        size = CGFloat(Double(s.get("size")) ?? 15)
        size = min(28, max(11, size))
        family = s.get("font")
        monoFamily = s.get("codeFont")
        lineHeight = CGFloat(Double(s.get("lineSpacing")) ?? 1.22)
        livePreview = s.get("livePreview") != "0"
        switch s.get("width") {
        case "narrow": column = 620
        case "wide": column = 940
        case "full": column = 4000
        default: column = 760
        }
        font = named(bold: false, size: size)
        bold = named(bold: true, size: size)
        small = named(bold: false, size: max(10, size - 2))
        mono = NSFontManager.shared.font(withFamily: monoFamily, traits: [], weight: 5, size: max(10, size - 2))
            ?? NSFont.monospacedSystemFont(ofSize: max(10, size - 2), weight: .regular)
        spaceW = width(" ")
        dashW = width("-")
        link = color(hex: s.get("accent")) ?? defaultLink
        switch s.get("guides") {
        case "faint":
            guide = NSColor.labelColor.withAlphaComponent(0.05)
            bullet = NSColor.tertiaryLabelColor
        case "strong":
            guide = NSColor.labelColor.withAlphaComponent(0.30)
            bullet = NSColor.textColor
        default:
            guide = NSColor.separatorColor
            bullet = NSColor.textColor
        }
        switch s.get("background") {
        case "warm": background = pair(light: "faf6ee", dark: "1f1d1a")
        case "grey": background = pair(light: "f1f1f1", dark: "232325")
        case let other: background = color(hex: other) ?? .textBackgroundColor
        }
        switch s.get("theme") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

extension NSAttributedString.Key {
    static let olBullet = NSAttributedString.Key("olBullet")
    static let olLevel = NSAttributedString.Key("olLevel")
    static let olQuote = NSAttributedString.Key("olQuote")
    static let olLink = NSAttributedString.Key("olLink")
    static let olTask = NSAttributedString.Key("olTask")
    static let olRef = NSAttributedString.Key("olRef")            // 1 = stands in for the reference, 2 = hidden
    static let olRefText = NSAttributedString.Key("olRefText")    // the referenced block's text
    static let olRefCount = NSAttributedString.Key("olRefCount")  // how many places reference this block
    static let olFolded = NSAttributedString.Key("olFolded")      // hidden because its parent is collapsed
    static let olHidden = NSAttributedString.Key("olHidden")      // markdown syntax, shown only on the line being edited
    static let olRule = NSAttributedString.Key("olRule")
    static let olCallout = NSAttributedString.Key("olCallout")
    static let olCalloutTitle = NSAttributedString.Key("olCalloutTitle")
    static let olQuery = NSAttributedString.Key("olQuery")        // a `{{query …}}` block's live results
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Styling

enum Callout {
    static func color(_ type: String) -> NSColor {
        switch type {
        case "warning", "caution", "attention", "important": return .systemOrange
        case "danger", "error", "bug", "failure", "fail", "missing": return .systemRed
        case "success", "check", "done", "tip", "hint": return .systemGreen
        case "question", "help", "faq": return .systemPurple
        case "quote", "cite": return .secondaryLabelColor
        default: return Theme.link
        }
    }

    static func symbol(_ type: String) -> String {
        switch type {
        case "warning", "caution", "attention": return "exclamationmark.triangle"
        case "important": return "flame"
        case "danger", "error", "bug", "failure", "fail", "missing": return "xmark.octagon"
        case "success", "check", "done": return "checkmark.circle"
        case "tip", "hint": return "lightbulb"
        case "question", "help", "faq": return "questionmark.circle"
        case "quote", "cite": return "quote.opening"
        case "info", "todo", "abstract", "summary", "example": return "info.circle"
        default: return "pencil"
        }
    }
}

/// Styles whole lines of markdown in place. It only ever changes attributes, never characters.
/// Syntax marks get `.olHidden`; the text view shows them only on the line being edited.
func restyle(_ ts: NSTextStorage, _ edited: NSRange, zoom: Int = 0) {
    let s = ts.string as NSString
    guard s.length > 0 else { return }
    let start = min(edited.location, s.length)
    var full = s.lineRange(for: NSRange(location: start, length: min(edited.length, s.length - start)))
    func quoteAt(_ loc: Int) -> Bool {
        guard loc >= 0, loc < s.length else { return false }
        return s.substring(with: lineInfo(s, loc).content).trimmingCharacters(in: .whitespaces).hasPrefix(">")
    }
    // A quote block is styled as a whole, because its first line decides whether it is a callout.
    while full.location > 0, quoteAt(full.location - 1) {
        full = NSUnionRange(full, s.lineRange(for: NSRange(location: full.location - 1, length: 0)))
    }
    while NSMaxRange(full) < s.length, quoteAt(NSMaxRange(full)) {
        full = NSUnionRange(full, s.lineRange(for: NSRange(location: NSMaxRange(full), length: 0)))
    }
    var inFence = false
    if s.range(of: "```").location != NSNotFound {
        var p = 0
        while p < full.location {
            let lr = s.lineRange(for: NSRange(location: p, length: 0))
            if s.substring(with: lr).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") { inFence.toggle() }
            p = NSMaxRange(lr)
        }
    }
    let unit = indentUnit(of: ts.string)
    let unitSpaces = max(2, unit == "\t" ? 4 : unit.count)
    let manager = NSFontManager.shared
    var callout: String?
    var loc = full.location
    while loc < NSMaxRange(full) {
        let info = lineInfo(s, loc)
        let line = s.substring(with: info.content)
        let lineNS = line as NSString
        let local = NSRange(location: 0, length: lineNS.length)
        let lineStart = info.content.location
        func at(_ r: NSRange) -> NSRange { NSRange(location: lineStart + r.location, length: r.length) }
        func hide(_ r: NSRange) { if r.length > 0 { ts.addAttribute(.olHidden, value: true, range: at(r)) } }
        func faint(_ r: NSRange) { if r.length > 0 { ts.addAttribute(.foregroundColor, value: Theme.faint, range: at(r)) } }
        func font(at r: NSRange) -> NSFont { (ts.attribute(.font, at: lineStart + r.location, effectiveRange: nil) as? NSFont) ?? Theme.font }

        let tabs = info.lead.filter { $0 == "\t" }.count
        let spaces = info.lead.count - tabs
        let shownTabs = max(0, tabs - zoom)     // when zoomed into a block, its own indent is not drawn
        let level = shownTabs + spaces / unitSpaces
        let leadW = CGFloat(shownTabs) * Theme.tab + CGFloat(spaces) * Theme.spaceW
        let ps = NSMutableParagraphStyle()
        ps.lineHeightMultiple = Theme.lineHeight
        ps.paragraphSpacing = 5
        // Zoomed in: the first `zoom` tabs of every line collapse to nothing.
        ps.tabStops = zoom > 0
            ? (1...zoom).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * 0.01) }
                + (1...16).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * Theme.tab) }
            : []
        ps.defaultTabInterval = Theme.tab
        ps.headIndent = leadW
        var attrs: [NSAttributedString.Key: Any] = [.font: Theme.font, .foregroundColor: Theme.text]
        if level > 0 { attrs[.olLevel] = level }

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let isFenceLine = trimmed.hasPrefix("```")
        let plain = !(inFence || isFenceLine)
        let head = plain ? RX.head.firstMatch(in: line, range: local) : nil
        let isQuote = plain && trimmed.hasPrefix(">")
        let isRule = plain && !info.isItem && RX.hr.firstMatch(in: line, range: local) != nil
        var calloutTitle: String?
        if isQuote {
            if !quoteAt(info.range.location - 1) {      // first line of the quote block
                callout = nil
                if let m = RX.callout.firstMatch(in: line, range: local) {
                    let type = lineNS.substring(with: m.range(at: 1)).lowercased()
                    let title = lineNS.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    callout = type
                    calloutTitle = title.isEmpty ? type : title
                }
            }
        } else {
            callout = nil
        }

        if !plain {
            attrs[.font] = Theme.mono
            attrs[.foregroundColor] = isFenceLine ? Theme.faint : Theme.text
        } else if info.isItem {
            ps.headIndent = leadW + Theme.width(info.marker)
        } else if let h = head {
            let sizes: [CGFloat] = [1.6, 1.34, 1.2, 1.07, 1, 1].map { ($0 * Theme.size).rounded() }
            attrs[.font] = Theme.named(bold: true, size: sizes[min(h.range(at: 1).length, 6) - 1])
            ps.paragraphSpacingBefore = 10
        } else if isQuote, let type = callout {
            attrs[.olCallout] = type
            if let title = calloutTitle {     // the title line only carries the label drawn on the border
                attrs[.olCalloutTitle] = title
                ps.lineHeightMultiple = 1
                ps.maximumLineHeight = 17
                ps.paragraphSpacing = 2
            }
            ps.firstLineHeadIndent = leadW + 16
            ps.headIndent = leadW + 16
            ps.tailIndent = -16
            if !quoteAt(NSMaxRange(info.range)) { ps.paragraphSpacing = 16 }
        } else if isQuote {
            attrs[.foregroundColor] = Theme.muted
            attrs[.olQuote] = true
            ps.firstLineHeadIndent = leadW + 14
            ps.headIndent = leadW + 14
        } else if isRule {
            attrs[.foregroundColor] = Theme.faint
            attrs[.olRule] = true
        }
        attrs[.paragraphStyle] = ps
        var folds: [NSRange] = []
        if info.range.length > 0 {
            ts.enumerateAttribute(.olFolded, in: info.range) { value, r, _ in if value != nil { folds.append(r) } }
        }
        ts.setAttributes(attrs, range: info.range)
        for r in folds { ts.addAttribute(.olFolded, value: true, range: r) }
        if isFenceLine { inFence.toggle() }
        loc = NSMaxRange(info.range)
        if info.range.length == 0 { break }
        if !plain { continue }

        if info.isItem {
            let markerStart = (info.lead as NSString).length
            if let c = info.marker.first, "-*+".contains(c) {
                ts.addAttributes([.foregroundColor: NSColor.clear, .olBullet: true, .cursor: NSCursor.pointingHand],
                                 range: at(NSRange(location: markerStart, length: 1)))
            } else {
                ts.addAttribute(.foregroundColor, value: Theme.muted,
                                range: at(NSRange(location: markerStart, length: (info.marker as NSString).length)))
            }
            if let task = info.task {
                let box = NSRange(location: markerStart + (info.marker as NSString).length, length: 3)
                let mark = String(task.dropFirst().prefix(1))
                ts.addAttributes([.olTask: mark, .foregroundColor: NSColor.clear, .cursor: NSCursor.pointingHand,
                                  .font: NSFont.monospacedSystemFont(ofSize: Theme.size, weight: .regular)], range: at(box))   // a fixed width, whatever the text font
                if mark.lowercased() == "x" {
                    let rest = NSRange(location: info.textStart, length: NSMaxRange(info.content) - info.textStart)
                    ts.addAttributes([.foregroundColor: Theme.faint, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: rest)
                }
            }
        } else if let h = head {
            faint(h.range(at: 1))
            hide(h.range)
        } else if isQuote {
            if calloutTitle != nil {
                faint(local)
                hide(local)
            } else if let m = RX.quoteMark.firstMatch(in: line, range: local) {
                faint(m.range(at: 1))
                hide(m.range(at: 1))
            }
        } else if isRule {
            hide(local)
        } else if let p = RX.prop.firstMatch(in: line, range: local) {
            ts.addAttribute(.foregroundColor, value: Theme.muted, range: at(p.range))
        }

        func edges(_ r: NSRange, _ n: Int) {    // the opening and closing marks of an inline span
            faint(NSRange(location: r.location, length: n))
            faint(NSRange(location: NSMaxRange(r) - n, length: n))
            hide(NSRange(location: r.location, length: n))
            hide(NSRange(location: NSMaxRange(r) - n, length: n))
        }
        for m in RX.code.matches(in: line, range: local) {
            ts.addAttributes([.font: Theme.mono, .backgroundColor: NSColor.quaternaryLabelColor], range: at(m.range))
            edges(m.range, 1)
        }
        for m in RX.bold.matches(in: line, range: local) {
            let current = font(at: m.range)
            let heavy = current.fontName == Theme.mono.fontName ? manager.convert(current, toHaveTrait: .boldFontMask)
                                                                : Theme.named(bold: true, size: current.pointSize)
            ts.addAttribute(.font, value: heavy, range: at(m.range))
            edges(m.range, 2)
        }
        for rxItalic in [RX.italic, RX.italicU] {
            for m in rxItalic.matches(in: line, range: local) {
                ts.addAttribute(.font, value: manager.convert(font(at: m.range(at: 1)), toHaveTrait: .italicFontMask), range: at(m.range(at: 1)))
                edges(m.range, 1)
            }
        }
        for m in RX.strike.matches(in: line, range: local) {
            ts.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: at(m.range(at: 1)))
            edges(m.range, 2)
        }
        for m in RX.mark.matches(in: line, range: local) {
            ts.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.35), range: at(m.range(at: 1)))
            edges(m.range, 2)
        }
        for m in RX.url.matches(in: line, range: local) {
            ts.addAttributes([.foregroundColor: Theme.link, .olLink: lineNS.substring(with: m.range),
                              .cursor: NSCursor.pointingHand], range: at(m.range))
        }
        for m in RX.mdLink.matches(in: line, range: local) {
            ts.addAttributes([.foregroundColor: Theme.link, .olLink: lineNS.substring(with: m.range(at: 2)),
                              .cursor: NSCursor.pointingHand], range: at(m.range))
            hide(NSRange(location: m.range.location, length: 1))
            hide(NSRange(location: NSMaxRange(m.range(at: 1)), length: NSMaxRange(m.range) - NSMaxRange(m.range(at: 1))))
        }
        for m in RX.tag.matches(in: line, range: local) {
            let name = String(lineNS.substring(with: m.range).dropFirst())
            ts.addAttributes([.foregroundColor: Theme.link, .olLink: "tag:" + name, .cursor: NSCursor.pointingHand], range: at(m.range))
        }
        for m in RX.link.matches(in: line, range: local) {
            ts.addAttributes([.foregroundColor: Theme.faint, .olLink: lineNS.substring(with: m.range(at: 1)),
                              .cursor: NSCursor.pointingHand], range: at(m.range))
            let hasAlias = m.range(at: 2).location != NSNotFound
            let inner = hasAlias ? NSRange(location: m.range(at: 2).location + 1, length: m.range(at: 2).length - 1) : m.range(at: 1)
            ts.addAttribute(.foregroundColor, value: Theme.link, range: at(inner))
            hide(NSRange(location: m.range.location, length: inner.location - m.range.location))
            hide(NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        if let m = RX.blockId.firstMatch(in: line, range: local) {
            ts.addAttribute(.foregroundColor, value: Theme.faint, range: at(m.range))
        }
    }
}

// MARK: - Outline text view

final class OutlineTextView: NSTextView, NSTextStorageDelegate, NSLayoutManagerDelegate {
    var onLink: ((String) -> Void)?
    var unit = "\t"
    var pageName = ""
    var resolve: ((String, String) -> String?)?     // (page, block id) -> block text
    var refCount: ((String, String) -> Int)?        // (page, block id) -> number of references
    var completions: ((String, String) -> [Completion])?   // ("link" or "tag", typed text) -> suggestions
    var runQuery: ((String) -> QueryResult)?               // the text inside {{query …}} -> its results
    private var hasQueries = false                         // some line carries live results, so line heights need checking
    var onOpenBlock: ((String, String) -> Void)?           // (note name, line) to jump to
    var onPasteFiles: (([URL]) -> Bool)?                   // files copied in Finder; true when they were attached
    var onPastePicture: ((Data, String) -> Bool)?          // picture data and its file extension; true when it was stored
    var baseLevel = 0                               // indent levels hidden while zoomed into a block
    var onZoomIn: ((Int) -> Void)?
    var onZoomOut: (() -> Void)?
    var onFoldChange: (() -> Void)?
    var foldsReadOnly = false       // a read-only list (references) whose bullets still collapse on a click
    private var lastCaret = 0
    private var activeRange: NSRange?               // the line(s) being edited, where raw markdown shows
    private var completion: (kind: String, start: Int)?
    private var dismissedStart: Int?
    private var accepting = false
    private var revealed: NSRange?
    private var applying = false

    /// Room on the left for the collapse arrows. The page sets it and moves the view left by as much, so text stays where it was.
    var gutter: CGFloat = 0 { didSet { textContainerInset = NSSize(width: 6 + gutter, height: 2) } }
    private var nestCache: [Int: Bool] = [:]    // line start -> something is nested under it; emptied when the text changes

    /// Where the collapse arrow of the line starting at `loc` goes. Nil when the line has nothing nested under it.
    private func foldArrowRect(lineAt loc: Int) -> NSRect? {
        guard gutter > 0, let lm = layoutManager, let ts = textStorage, loc < ts.length else { return nil }
        if ts.attribute(.olFolded, at: loc, effectiveRange: nil) != nil { return nil }      // inside a collapsed block
        let nested: Bool
        if let known = nestCache[loc] { nested = known } else { nested = foldRange(at: loc) != nil; nestCache[loc] = nested }
        guard nested else { return nil }
        // A hidden character has no glyph of its own, so measure from the first shown one on the line.
        let s = ts.string as NSString
        let info = lineInfo(s, loc)
        var c = loc + (info.lead as NSString).length
        let end = NSMaxRange(info.content)
        let active = activeRange.map { NSLocationInRange(loc, $0) } ?? false
        while c < end, c < ts.length - 1, Theme.livePreview, !active, ts.attribute(.olHidden, at: c, effectiveRange: nil) != nil { c += 1 }
        let g = lm.glyphIndexForCharacter(at: min(c, ts.length - 1))
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let at = lm.location(forGlyphAt: g)
        let origin = textContainerOrigin
        // Level with the middle of the line's letters, whatever space the line has above it (a heading has plenty).
        let font = ts.attribute(.font, at: min(c, ts.length - 1), effectiveRange: nil) as? NSFont ?? Theme.font
        return NSRect(x: origin.x + frag.minX + at.x - 16, y: origin.y + frag.minY + at.y - font.xHeight / 2 - 7, width: 12, height: 14)
    }

    /// Test hook: the middle of the collapse arrow of the line containing this text, in window coordinates.
    func arrowPoint(lineContaining text: String) -> NSPoint? {
        let s = string as NSString
        let r = s.range(of: text)
        guard r.location != NSNotFound, let box = foldArrowRect(lineAt: s.lineRange(for: r).location) else { return nil }
        return convert(NSPoint(x: box.midX, y: box.midY), to: nil)
    }

    static func make() -> OutlineTextView {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        let v = OutlineTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 24), textContainer: container)
        storage.delegate = v
        manager.delegate = v
        v.isRichText = false
        v.allowsUndo = true
        v.drawsBackground = false
        v.isVerticallyResizable = false
        v.isHorizontallyResizable = false
        v.textContainerInset = NSSize(width: 6, height: 2)
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.isAutomaticLinkDetectionEnabled = false
        v.isContinuousSpellCheckingEnabled = false
        v.font = Theme.font
        v.textColor = Theme.text
        v.insertionPointColor = Theme.text
        v.typingAttributes = [.font: Theme.font, .foregroundColor: Theme.text]
        return v
    }

    func setText(_ text: String) {
        unit = indentUnit(of: text)
        string = text
        undoManager?.removeAllActions()
    }

    func fittingHeight() -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 24 }
        lm.ensureLayout(for: tc)
        return max(24, ceil(lm.usedRect(for: tc).height) + textContainerInset.height * 2)
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        if editedMask.contains(.editedCharacters) {
            nestCache = [:]
            restyle(textStorage, editedRange, zoom: baseLevel)
            applyRefs(editedRange)
            applyQueries(editedRange)
        }
    }

    // MARK: Live preview

    /// Raw markdown shows on the line with the caret; everywhere else the marks are hidden.
    private func updateActive() {
        var now: NSRange?
        if isEditable, window?.firstResponder === self, let ts = textStorage, ts.length > 0 {
            let s = ts.string as NSString
            let sel = selectedRange()
            let loc = min(sel.location, s.length)
            now = s.lineRange(for: NSRange(location: loc, length: min(sel.length, s.length - loc)))
        }
        guard now != activeRange else { return }
        let old = activeRange
        activeRange = now
        guard let ts = textStorage else { return }
        for r in [old, now] {
            guard let r = r else { continue }
            let clipped = NSIntersectionRange(r, NSRange(location: 0, length: ts.length))
            if clipped.length > 0 { refreshGlyphs(clipped) }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.updateActive() }
        return ok
    }

    // MARK: Collapse, zoom, move

    private func refreshGlyphs(_ range: NSRange) {
        layoutManager?.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
        layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        needsDisplay = true
    }

    /// The hidden part of a collapsed block: everything nested under it.
    private func foldRange(at loc: Int) -> NSRange? {
        let s = string as NSString
        guard let b = blockRanges(s, loc), b.subEnd > b.ownEnd else { return nil }
        // From the first nested line through the last one's line break. A hidden line is one
        // whose line break is hidden; the block's own line break stays, so the block stays.
        let start = NSMaxRange(s.lineRange(for: NSRange(location: b.ownEnd, length: 0)))
        let end = NSMaxRange(s.lineRange(for: NSRange(location: b.subEnd, length: 0)))
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    func isFolded(at loc: Int) -> Bool {
        guard let ts = textStorage, let r = foldRange(at: loc), r.location < ts.length else { return false }
        // A block inside a collapsed parent is hidden, not collapsed itself.
        if r.location > 0, ts.attribute(.olFolded, at: r.location - 1, effectiveRange: nil) != nil { return false }
        return ts.attribute(.olFolded, at: r.location, effectiveRange: nil) != nil
    }

    func setFold(at loc: Int, folded: Bool?, notify: Bool = true) {
        guard let ts = textStorage, let r = foldRange(at: loc) else { return }
        let was = ts.attribute(.olFolded, at: r.location, effectiveRange: nil) != nil
        let now = folded ?? !was
        guard now != was else { return }
        ts.beginEditing()
        if now { ts.addAttribute(.olFolded, value: true, range: r) } else { ts.removeAttribute(.olFolded, range: r) }
        ts.endEditing()
        refreshGlyphs(r)
        let sel = selectedRange()
        if now && sel.location >= r.location && sel.location < NSMaxRange(r) { setSelectedRange(NSRange(location: max(0, r.location - 1), length: 0)) }
        if notify { onFoldChange?() }
    }

    /// First lines of the collapsed blocks, so they can be collapsed again next time the note opens.
    func foldedLines() -> [String] {
        guard let ts = textStorage, ts.length > 0 else { return [] }
        let s = ts.string as NSString
        var out: [String] = []
        var loc = 0
        while loc < s.length {
            let info = lineInfo(s, loc)
            if isFolded(at: loc) { out.append(s.substring(with: info.content).trimmingCharacters(in: .whitespaces)) }
            loc = NSMaxRange(info.range)
            if info.range.length == 0 { break }
        }
        return out
    }

    func restoreFolds(_ lines: Set<String>) {
        guard !lines.isEmpty else { return }
        let s = string as NSString
        var loc = 0
        while loc < s.length {
            let info = lineInfo(s, loc)
            if lines.contains(s.substring(with: info.content).trimmingCharacters(in: .whitespaces)) { setFold(at: loc, folded: true, notify: false) }
            loc = NSMaxRange(info.range)
            if info.range.length == 0 { break }
        }
    }

    /// Collapses every outermost block that has something nested under it.
    func foldAll() {
        let s = string as NSString
        var loc = 0
        while loc < s.length {
            let info = lineInfo(s, loc)
            var next = NSMaxRange(info.range)
            if let r = foldRange(at: loc) {
                setFold(at: loc, folded: true, notify: false)
                next = max(next, NSMaxRange(r))
            }
            if next <= loc { break }
            loc = next
        }
        onFoldChange?()
    }

    func unfoldAll() {
        guard let ts = textStorage, ts.length > 0 else { return }
        let all = NSRange(location: 0, length: ts.length)
        ts.beginEditing()
        ts.removeAttribute(.olFolded, range: all)
        ts.endEditing()
        refreshGlyphs(all)
    }

    // MARK: Formatting

    private func format(_ open: String, _ close: String? = nil) {
        guard isEditable else { return }
        apply(wrapEdit(string as NSString, sel: selectedRange(), open: open, close: close ?? open), scroll: false)
    }
    @objc func formatBold(_ sender: Any?) { format("**") }
    @objc func formatItalic(_ sender: Any?) { format("*") }
    @objc func formatStrike(_ sender: Any?) { format("~~") }
    @objc func formatHighlight(_ sender: Any?) { format("==") }
    @objc func formatCode(_ sender: Any?) { format("`") }
    @objc func formatLink(_ sender: Any?) { format("[[", "]]") }
    @objc func formatCheckbox(_ sender: Any?) {
        guard isEditable else { return }
        apply(taskEdit(string as NSString, sel: selectedRange()), scroll: false)
    }

    /// The little bar over selected text. It follows the selection and goes when there is none.
    func refreshFormatBar() {
        let bar = FormatBar.shared
        let sel = selectedRange()
        guard isEditable, sel.length > 0, window?.firstResponder === self, !CompletionPopup.shared.isVisible(for: self) else {
            if bar.isVisible(for: self) { bar.hide() }
            return
        }
        bar.show(over: firstRect(forCharacterRange: sel, actualRange: nil), owner: self)
    }

    @objc func collapseBlock(_ sender: Any?) { setFold(at: selectedRange().location, folded: true) }
    @objc func expandBlock(_ sender: Any?) { setFold(at: selectedRange().location, folded: false) }
    @objc func zoomIntoBlock(_ sender: Any?) { onZoomIn?(selectedRange().location) }
    @objc func zoomOutOfBlock(_ sender: Any?) { onZoomOut?() }
    @objc func moveBlockUp(_ sender: Any?) { moveBlock(-1) }
    @objc func moveBlockDown(_ sender: Any?) { moveBlock(1) }

    private func moveBlock(_ dir: Int) {
        guard isEditable else { return }
        if let e = moveEdit(string as NSString, sel: selectedRange(), dir: dir) { apply(e) } else { NSSound.beep() }
    }

    // MARK: Autocomplete

    /// What is being typed at the caret: a `[[link` or a `#tag`, and where its text starts.
    private func completionContext() -> (kind: String, start: Int, query: String)? {
        guard isEditable, window?.firstResponder === self else { return nil }
        let sel = selectedRange()
        guard sel.length == 0 else { return nil }
        let s = string as NSString
        let line = s.lineRange(for: NSRange(location: min(sel.location, s.length), length: 0))
        let before = s.substring(with: NSRange(location: line.location, length: sel.location - line.location)) as NSString
        let open = before.range(of: "[[", options: .backwards)
        if open.location != NSNotFound {
            let q = before.substring(from: NSMaxRange(open))
            if !q.contains("]") && !q.contains("|") && !q.contains("#") && !q.contains("[") && q.count <= 60 {
                return ("link", line.location + NSMaxRange(open), q)
            }
        }
        let paren = before.range(of: "((", options: .backwards)
        if paren.location != NSNotFound {
            let q = before.substring(from: NSMaxRange(paren))
            if !q.contains(")") && !q.contains("(") && q.count <= 80 { return ("block", line.location + NSMaxRange(paren), q) }
        }
        if let m = RX.slashAtEnd.firstMatch(in: before as String, range: NSRange(location: 0, length: before.length)) {
            return ("slash", line.location + m.range(at: 1).location, before.substring(with: m.range(at: 1)))
        }
        if let m = RX.tagAtEnd.firstMatch(in: before as String, range: NSRange(location: 0, length: before.length)) {
            return ("tag", line.location + m.range(at: 1).location, before.substring(with: m.range(at: 1)))
        }
        return nil
    }

    // MARK: Slash commands

    private static let commands: [(key: String, detail: String, wholeLine: Bool)] = [
        ("todo", "Task checkbox", false), ("done", "Finished task", false),
        ("idea", "Idea marker [I]", false), ("question", "Question marker [?]", false), ("reminder", "Reminder marker [*]", false),
        ("today", "Link to today", false), ("tomorrow", "Link to tomorrow", false), ("yesterday", "Link to yesterday", false),
        ("time", "Current time", false),
        ("link", "Link to a note", false), ("ref", "Reference a block", false), ("tag", "Tag", false),
        ("query", "Live list of matching blocks", false),
        ("h1", "Large heading", false), ("h2", "Medium heading", false), ("h3", "Small heading", false),
        ("callout", "Callout box", true), ("quote", "Quote", true), ("code", "Code block", true), ("divider", "Horizontal rule", true),
    ]

    private func slashItems(_ query: String, start: Int) -> [Completion] {
        let s = string as NSString
        let li = lineInfo(s, start)
        let rest = s.substring(with: li.content).replacingOccurrences(of: "/" + query, with: "")
        let emptyLine = !li.isItem && rest.trimmingCharacters(in: .whitespaces).isEmpty
        let q = query.lowercased()
        return OutlineTextView.commands
            .filter { (q.isEmpty || $0.key.hasPrefix(q)) && (!$0.wholeLine || emptyLine) }
            .prefix(10)
            .map { Completion(title: "/" + $0.key, detail: $0.detail, insert: $0.key) }
    }

    private func runSlash(_ key: String, slashAt: Int) {
        let sel = selectedRange()
        guard slashAt >= 0, slashAt <= sel.location else { return }
        accepting = true
        apply(Edit(range: NSRange(location: slashAt, length: sel.location - slashAt), text: "", select: NSRange(location: slashAt, length: 0)))
        accepting = false
        let s = string as NSString
        let li = lineInfo(s, slashAt)
        let lineStart = li.content.location + (li.lead as NSString).length
        func insert(_ text: String, at loc: Int, caret: Int) {
            apply(Edit(range: NSRange(location: loc, length: 0), text: text, select: NSRange(location: caret, length: 0)))
        }
        func typed(_ text: String) { insertText(text, replacementRange: selectedRange()) }
        let marks = ["todo": " ", "done": "x", "idea": "I", "question": "?", "reminder": "*"]
        if let mark = marks[key] {
            if li.isItem, li.task != nil {
                let box = NSRange(location: lineStart + (li.marker as NSString).length, length: 3)
                apply(Edit(range: box, text: "[\(mark)]", select: NSRange(location: slashAt, length: 0)))
            } else if li.isItem {
                insert("[\(mark)] ", at: li.textStart, caret: slashAt + (slashAt >= li.textStart ? 4 : 0))
            } else {
                insert("- [\(mark)] ", at: lineStart, caret: slashAt + 6)
            }
            return
        }
        switch key {
        case "today": typed("[[" + isoDay(offset: 0) + "]]")
        case "tomorrow": typed("[[" + isoDay(offset: 1) + "]]")
        case "yesterday": typed("[[" + isoDay(offset: -1) + "]]")
        case "time":
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            typed(f.string(from: Date()))
        case "link": typed("[[")
        case "ref": typed("((")
        case "tag": typed("#")
        case "query": insert("{{query }}", at: slashAt, caret: slashAt + 8)
        case "h1", "h2", "h3":
            let prefix = String(repeating: "#", count: Int(key.dropFirst()) ?? 2) + " "
            insert(prefix, at: li.isItem ? li.textStart : lineStart, caret: slashAt + (prefix as NSString).length)
        case "callout": insert("> [!note] \n> ", at: slashAt, caret: slashAt + 10)
        case "quote": insert("> ", at: slashAt, caret: slashAt + 2)
        case "code": insert("```\n\n```", at: slashAt, caret: slashAt + 4)
        case "divider": insert("___\n", at: slashAt, caret: slashAt + 4)
        default: break
        }
    }

    /// Opens the suggestion list only after typing; moving the caret can keep or close it.
    private func refreshCompletion(open: Bool) {
        guard let provider = completions, !accepting else { return }
        let popup = CompletionPopup.shared
        guard let ctx = completionContext() else {
            dismissedStart = nil
            if popup.isVisible(for: self) { popup.hide() }
            return
        }
        if ctx.start == dismissedStart || (!open && !popup.isVisible(for: self)) { return }
        let items = ctx.kind == "slash" ? slashItems(ctx.query, start: ctx.start) : provider(ctx.kind, ctx.query)
        guard !items.isEmpty else { popup.hide(); return }
        completion = (ctx.kind, ctx.start)
        let caret = firstRect(forCharacterRange: NSRange(location: ctx.start, length: 0), actualRange: nil)
        popup.show(items, at: caret, owner: self) { [weak self] item in self?.accept(item) }
    }

    private func accept(_ item: Completion) {
        guard let c = completion else { return }
        if c.kind == "slash" {
            CompletionPopup.shared.hide()
            completion = nil
            runSlash(item.insert, slashAt: c.start - 1)
            return
        }
        if c.kind == "block" {
            // The chosen block may need an id written into its own note first, possibly this one.
            accepting = true
            CompletionPopup.shared.hide()
            completion = nil
            let link = item.action?()
            defer { accepting = false }
            guard let text = link, let ctx = completionContext(), ctx.kind == "block" else { NSSound.beep(); return }
            let str = string as NSString
            let caret = selectedRange().location
            var end = caret
            if end + 2 <= str.length, str.substring(with: NSRange(location: end, length: 2)) == "))" { end += 2 }
            apply(Edit(range: NSRange(location: ctx.start - 2, length: end - (ctx.start - 2)), text: text,
                       select: NSRange(location: ctx.start - 2 + (text as NSString).length, length: 0)))
            return
        }
        let s = string as NSString
        let sel = selectedRange()
        guard c.start <= sel.location, sel.location <= s.length else { return }
        let range = NSRange(location: c.start, length: sel.location - c.start)
        accepting = true
        CompletionPopup.shared.hide()
        let length = (item.insert as NSString).length
        if c.kind == "link" {
            let closed = sel.location + 2 <= s.length && s.substring(with: NSRange(location: sel.location, length: 2)) == "]]"
            apply(Edit(range: range, text: item.insert + (closed ? "" : "]]"),
                       select: NSRange(location: c.start + length + 2, length: 0)))
            accepting = false
        } else {
            apply(Edit(range: range, text: item.insert, select: NSRange(location: c.start + length, length: 0)))
            accepting = false
            insertText(" ", replacementRange: selectedRange())
        }
        completion = nil
    }

    override func didChangeText() {
        super.didChangeText()
        refreshCompletion(open: true)
    }

    override func keyDown(with event: NSEvent) {
        let popup = CompletionPopup.shared
        if popup.isVisible(for: self) {
            switch event.keyCode {
            case 125: popup.move(1); return
            case 126: popup.move(-1); return
            case 36, 76, 48:
                if let item = popup.selected { accept(item) }
                return
            case 53:
                dismissedStart = completion?.start
                popup.hide()
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        if CompletionPopup.shared.isVisible(for: self) { CompletionPopup.shared.hide() }
        if FormatBar.shared.isVisible(for: self) { FormatBar.shared.hide() }
        let ok = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.updateActive() }
        return ok
    }

    // MARK: Block references

    /// Marks `[[Page#^id]]` so it is drawn as the referenced block's text, unless the caret is
    /// inside it (then the raw link shows, for editing). Also marks blocks that are referenced.
    func applyRefs(_ range: NSRange) {
        guard let ts = textStorage, ts.length > 0 else { return }
        let s = ts.string as NSString
        let loc = min(range.location, s.length)
        let full = s.lineRange(for: NSRange(location: loc, length: min(range.length, s.length - loc)))
        guard full.length > 0 else { return }
        let sel = selectedRange()
        ts.removeAttribute(.olRef, range: full)
        ts.removeAttribute(.olRefText, range: full)
        ts.removeAttribute(.olRefCount, range: full)
        for m in RX.blockRef.matches(in: ts.string, range: full) {
            let r = m.range
            if isEditable && sel.location >= r.location && sel.location <= NSMaxRange(r) { continue }
            let page = s.substring(with: m.range(at: 1))
            let name = page.trimmingCharacters(in: .whitespaces).isEmpty ? pageName : linkTarget(page)
            guard let text = resolve?(name, s.substring(with: m.range(at: 2))), !text.isEmpty else { continue }
            let shown = text.count > 60 ? String(text.prefix(59)) + "…" : text
            ts.addAttributes([.olRef: 1, .olRefText: shown], range: NSRange(location: r.location, length: 1))
            ts.addAttribute(.olRef, value: 2, range: NSRange(location: r.location + 1, length: r.length - 1))
        }
        guard let count = refCount else { return }
        for m in rx("(?m)[ \\t]\\^([A-Za-z0-9-]+)[ \\t]*$").matches(in: ts.string, range: full) {
            let id = s.substring(with: m.range(at: 1))
            let n = count(pageName, id)
            if n > 0 {
                ts.addAttributes([.olRefCount: n, .olLink: "refs:\(pageName)#^\(id)", .cursor: NSCursor.pointingHand], range: m.range)
            }
        }
    }

    func refreshRefs() {
        guard let ts = textStorage, ts.length > 0 else { return }
        ts.beginEditing()
        applyRefs(NSRange(location: 0, length: ts.length))
        applyQueries(NSRange(location: 0, length: ts.length))
        ts.endEditing()
        onFoldChange?()     // query results can change the page's height
    }

    // MARK: Query blocks

    /// Runs each `{{query …}}` on the given lines and reserves room under the line for its results.
    func applyQueries(_ range: NSRange) {
        guard let ts = textStorage, ts.length > 0, let run = runQuery else { return }
        let s = ts.string as NSString
        hasQueries = s.range(of: "{{query").location != NSNotFound || s.range(of: ".base").location != NSNotFound
        guard hasQueries else { return }
        let loc = min(range.location, s.length)
        let full = s.lineRange(for: NSRange(location: loc, length: min(range.length, s.length - loc)))
        guard full.length > 0 else { return }
        ts.removeAttribute(.olQuery, range: full)
        for m in RX.query.matches(in: ts.string, range: full) {
            let result = run(s.substring(with: m.range(at: 1)))
            ts.addAttributes([.olQuery: result, .foregroundColor: Theme.muted, .font: Theme.small], range: m.range)
        }
        // An embedded base lists its notes under the line the same way; the link itself still opens the full table.
        for m in RX.baseEmbed.matches(in: ts.string, range: full) {
            let result = run("base:" + s.substring(with: m.range(at: 1)))
            ts.addAttribute(.olQuery, value: result, range: m.range)
        }
    }

    /// Where each result row of every visible query is drawn, for both drawing and clicking.
    private func queryGeometry(in chars: NSRange) -> [(rect: NSRect, row: QueryRow?, label: String)] {
        guard let lm = layoutManager, let ts = textStorage, ts.length > 0 else { return [] }
        let s = ts.string as NSString
        let origin = textContainerOrigin
        var out: [(NSRect, QueryRow?, String)] = []
        ts.enumerateAttribute(.olQuery, in: chars) { value, range, _ in
            guard let result = value as? QueryResult, ts.attribute(.olFolded, at: range.location, effectiveRange: nil) == nil else { return }
            let info = lineInfo(s, range.location)
            let lastChar = max(info.content.location, NSMaxRange(info.content) - 1)
            let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: min(lastChar, ts.length - 1)), effectiveRange: nil)
            let ps = ts.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let x = origin.x + (ps?.headIndent ?? 0) + 4
            var y = origin.y + frag.maxY - result.height + 2
            let width = self.bounds.width - x - origin.x
            if result.rows.isEmpty { out.append((NSRect(x: x, y: y, width: width, height: 22), nil, "No matches")); return }
            for row in result.rows {
                out.append((NSRect(x: x, y: y, width: width, height: 22), row, ""))
                y += 22
            }
            if result.total > result.rows.count {
                out.append((NSRect(x: x, y: y, width: width, height: 22), nil, "… and \(result.total - result.rows.count) more"))
            }
        }
        return out
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting { refreshCompletion(open: false) }
        if !stillSelecting { DispatchQueue.main.async { [weak self] in self?.refreshFormatBar() } }
        if !stillSelecting && !applying { updateActive() }
        // Keep the caret out of text hidden by a collapsed block.
        if !stillSelecting, !applying, let ts = textStorage {
            let sel = selectedRange()
            if sel.length == 0, sel.location < ts.length {
                var r = NSRange()
                if ts.attribute(.olFolded, at: sel.location, longestEffectiveRange: &r, in: NSRange(location: 0, length: ts.length)) != nil {
                    let target = lastCaret < r.location ? NSMaxRange(r) : max(0, r.location - 1)
                    super.setSelectedRanges([NSValue(range: NSRange(location: target, length: 0))], affinity: affinity, stillSelecting: false)
                }
            }
            lastCaret = selectedRange().location
        }
        guard !stillSelecting, !applying, isEditable, let ts = textStorage, ts.length > 0 else { return }
        let s = ts.string as NSString
        let sel = selectedRange()
        let line = s.lineRange(for: NSRange(location: min(sel.location, s.length), length: 0))
        var now: NSRange?
        for m in RX.blockRef.matches(in: ts.string, range: line)
        where sel.location >= m.range.location && sel.location <= NSMaxRange(m.range) {
            now = m.range
        }
        let hiddenUnderCaret = now.map { $0.location < ts.length && ts.attribute(.olRef, at: $0.location, effectiveRange: nil) != nil } ?? false
        guard now != revealed || hiddenUnderCaret else { return }
        let old = revealed
        revealed = now
        applying = true
        ts.beginEditing()
        if let o = old, o.location < s.length { applyRefs(NSRange(location: o.location, length: 0)) }
        applyRefs(line)
        ts.endEditing()
        applying = false
        if let o = old, o.location < s.length { refreshGlyphs(s.lineRange(for: NSRange(location: o.location, length: 0))) }
        refreshGlyphs(line)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let ts = layoutManager.textStorage else { return 0 }
        let str = ts.string as NSString
        var changed: [NSLayoutManager.GlyphProperty]?
        var run = NSRange(location: 0, length: 0)        // the attributes are looked up once per run, not once per glyph
        var folded = false, hidden = false
        var role: Int?
        let live = Theme.livePreview
        let active = activeRange ?? NSRange(location: NSNotFound, length: 0)
        for i in 0..<glyphRange.length {
            let c = charIndexes[i]
            guard c < ts.length else { continue }
            if !NSLocationInRange(c, run) {
                let all = ts.attributes(at: c, effectiveRange: &run)
                folded = all[.olFolded] != nil
                role = all[.olRef] as? Int
                hidden = all[.olHidden] != nil
            }
            var property: NSLayoutManager.GlyphProperty?
            if folded {
                // Collapsed lines keep their line breaks and are given no height instead.
                let ch = str.character(at: c)
                if ch != 10 && ch != 13 { property = .null }
            } else if let role = role {
                property = role == 1 ? .controlCharacter : .null
            } else if live, hidden, !NSLocationInRange(c, active) {
                property = .null
            }
            guard let p = property else { continue }
            if changed == nil { changed = Array(UnsafeBufferPointer(start: props, count: glyphRange.length)) }
            changed![i] = p
        }
        guard let out = changed else { return 0 }
        layoutManager.setGlyphs(glyphs, properties: out, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard let ts = layoutManager.textStorage, glyphRange.length > 0 else { return false }
        let c = layoutManager.characterIndexForGlyph(at: glyphRange.location)
        guard c < ts.length else { return false }
        if ts.attribute(.olFolded, at: c, effectiveRange: nil) != nil {
            lineFragmentRect.pointee.size.height = 0
            lineFragmentUsedRect.pointee.size.height = 0
            baselineOffset.pointee = 0
            return true
        }
        // Room for a query's results under the last line of its paragraph. Paragraph spacing cannot carry this:
        // when the next line starts with hidden marks (a heading, a divider) it is laid out on the end of this
        // fragment, and the spacing after this paragraph is then never asked for.
        guard hasQueries else { return false }
        let chars = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let s = ts.string as NSString
        var extra: CGFloat = 0
        var p = chars.location
        while p < NSMaxRange(chars), p < s.length {
            let line = s.lineRange(for: NSRange(location: p, length: 0))
            if NSLocationInRange(NSMaxRange(line) - 1, chars) {
                ts.enumerateAttribute(.olQuery, in: line) { value, _, _ in
                    if let result = value as? QueryResult { extra += result.height }
                }
            }
            p = NSMaxRange(line)
        }
        guard extra > 0 else { return false }
        lineFragmentRect.pointee.size.height += extra
        return true
    }

    private func spacing(_ layoutManager: NSLayoutManager, _ glyphIndex: Int, before: Bool) -> CGFloat {
        guard let ts = layoutManager.textStorage, ts.length > 0 else { return 0 }
        let c = min(layoutManager.characterIndexForGlyph(at: glyphIndex), ts.length - 1)
        if ts.attribute(.olFolded, at: c, effectiveRange: nil) != nil { return 0 }
        let ps = ts.attribute(.paragraphStyle, at: c, effectiveRange: nil) as? NSParagraphStyle
        return (before ? ps?.paragraphSpacingBefore : ps?.paragraphSpacing) ?? 0
    }

    func layoutManager(_ layoutManager: NSLayoutManager, paragraphSpacingAfterGlyphAt glyphIndex: Int,
                       withProposedLineFragmentRect rect: NSRect) -> CGFloat {
        spacing(layoutManager, glyphIndex, before: false)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, paragraphSpacingBeforeGlyphAt glyphIndex: Int,
                       withProposedLineFragmentRect rect: NSRect) -> CGFloat {
        spacing(layoutManager, glyphIndex, before: true)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        if let ts = layoutManager.textStorage, charIndex < ts.length,
           ts.attribute(.olRef, at: charIndex, effectiveRange: nil) as? Int == 1 {
            return .whitespace
        }
        return action
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                       for textContainer: NSTextContainer, proposedLineFragment proposedRect: NSRect,
                       glyphPosition: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let text = (layoutManager.textStorage?.attribute(.olRefText, at: charIndex, effectiveRange: nil) as? String) ?? ""
        return NSRect(x: glyphPosition.x, y: glyphPosition.y, width: Theme.width(text) + 6, height: proposedRect.height)
    }

    /// Gives the block under the caret an id if it has none and returns a link to it.
    func makeBlockReference(embed: Bool) -> String? {
        guard isEditable else { return nil }
        let s = string as NSString
        var info = lineInfo(s, selectedRange().location)
        guard !info.isBlank else { return nil }
        if !info.isItem {   // a paragraph's id belongs at the end of its last line
            while NSMaxRange(info.range) < s.length {
                let next = lineInfo(s, NSMaxRange(info.range))
                if next.isBlank || next.isItem || next.range.length == 0 { break }
                info = next
            }
        }
        let line = s.substring(with: info.content)
        let id: String
        if let m = RX.blockId.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
            id = (line as NSString).substring(with: m.range(at: 1))
        } else {
            id = randomBlockId()
            let caret = selectedRange()
            apply(Edit(range: NSRange(location: NSMaxRange(info.content), length: 0), text: " ^" + id, select: caret))
        }
        return (embed ? "!" : "") + "[[\(pageName)#^\(id)]]"
    }

    @objc func copyBlockReference(_ sender: Any?) { copyReference(embed: false) }
    @objc func copyBlockEmbed(_ sender: Any?) { copyReference(embed: true) }

    private func copyReference(embed: Bool) {
        guard let link = makeBlockReference(embed: embed) else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }

    /// Gives the line that reads `raw` a block id (keeping the caret where it is) and returns the id.
    func ensureBlockId(lineReading raw: String) -> String? {
        guard isEditable, let result = Lapa.ensureBlockId(in: string, raw: raw) else { return nil }
        guard result.text != string else { return result.id }
        let s = string as NSString
        var loc = 0
        while loc < s.length {
            let info = lineInfo(s, loc)
            if s.substring(with: info.content).trimmingCharacters(in: .whitespaces) == raw {
                let at = NSMaxRange(info.content)
                let sel = selectedRange()
                let added = " ^" + result.id
                let shift = sel.location >= at ? (added as NSString).length : 0
                apply(Edit(range: NSRange(location: at, length: 0), text: added,
                           select: NSRange(location: sel.location + shift, length: sel.length)))
                return result.id
            }
            loc = NSMaxRange(info.range)
            if info.range.length == 0 { break }
        }
        return nil
    }

    func reveal(text: String) {
        unfoldAll()
        let s = string as NSString
        let r = s.range(of: text)
        guard r.location != NSNotFound else { return }
        let info = lineInfo(s, r.location)
        setSelectedRange(NSRange(location: info.content.location, length: 0))
        scrollRangeToVisible(info.content)
        showFindIndicator(for: info.content)
    }

    func reveal(blockId: String) {
        unfoldAll()
        let s = string as NSString
        let re = rx("(?m)[ \\t]\\^" + NSRegularExpression.escapedPattern(for: blockId) + "[ \\t]*$")
        guard let m = re.firstMatch(in: string, range: NSRange(location: 0, length: s.length)) else { return }
        let info = lineInfo(s, m.range.location)
        setSelectedRange(NSRange(location: info.content.location, length: 0))
        scrollRangeToVisible(info.content)
        showFindIndicator(for: info.content)
    }

    /// `scroll: false` is for an edit made by clicking somewhere other than the caret (a checkbox),
    /// which must leave the view where the click happened.
    func apply(_ e: Edit, scroll: Bool = true) {
        guard shouldChangeText(in: e.range, replacementString: e.text) else { return }
        textStorage?.replaceCharacters(in: e.range, with: e.text)
        didChangeText()
        setSelectedRange(e.select)
        if scroll { scrollRangeToVisible(e.select) }
    }

    /// Ticks or unticks the checkbox drawn at this character. The caret and the scroll position stay put.
    @discardableResult
    func toggleTask(at i: Int) -> Bool {
        var r = NSRange()
        guard isEditable, let ts = textStorage, i < ts.length,
              ts.attribute(.olTask, at: i, effectiveRange: &r) != nil, r.length == 3 else { return false }
        let mark = (ts.string as NSString).substring(with: NSRange(location: r.location + 1, length: 1))
        guard mark == " " || mark.lowercased() == "x" else { return false }
        apply(Edit(range: r, text: mark == " " ? "[x]" : "[ ]", select: selectedRange()), scroll: false)
        return true
    }

    override func insertNewline(_ sender: Any?) {
        // Enter at the end of a collapsed block starts its next sibling, not a hidden child.
        let s = string as NSString
        let sel = selectedRange()
        if sel.length == 0, let ts = textStorage, let b = blockRanges(s, sel.location), b.line.isItem,
           sel.location == NSMaxRange(lineInfo(s, sel.location).content), sel.location <= b.ownEnd,
           isFolded(at: sel.location), let fold = foldRange(at: sel.location) {
            var r = NSRange()
            _ = ts.attribute(.olFolded, at: fold.location, longestEffectiveRange: &r, in: NSRange(location: 0, length: ts.length))
            let bullet = b.line.lead + b.line.marker + (b.line.task != nil ? "[ ] " : "")
            let endsWithBreak = NSMaxRange(r) > 0 && [10, 13].contains(s.character(at: NSMaxRange(r) - 1))
            let text = endsWithBreak ? bullet + "\n" : "\n" + bullet
            let at = NSRange(location: NSMaxRange(r), length: 0)
            let added = NSRange(location: at.location, length: (text as NSString).length)
            guard shouldChangeText(in: at, replacementString: text) else { return }
            // The new line must not inherit "hidden" from the collapsed text it follows.
            ts.beginEditing()
            ts.replaceCharacters(in: at, with: text)
            ts.removeAttribute(.olFolded, range: added)
            ts.endEditing()
            didChangeText()
            refreshGlyphs(added)
            setSelectedRange(NSRange(location: at.location + (endsWithBreak ? 0 : 1) + (bullet as NSString).length, length: 0))
            scrollRangeToVisible(selectedRange())
            return
        }
        if let e = enterEdit(string as NSString, sel: selectedRange(), unit: unit, bullets: Settings.shared.isOn("bulletLines")) { apply(e) } else { super.insertNewline(sender) }
    }

    override func insertTab(_ sender: Any?) {
        if lineInfo(string as NSString, selectedRange().location).isItem {
            if let e = indentEdit(string as NSString, sel: selectedRange(), dir: 1, unit: unit) { apply(e) }
        } else {
            super.insertTab(sender)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        if let e = indentEdit(string as NSString, sel: selectedRange(), dir: -1, unit: unit) { apply(e) }
    }

    private func charIndex(at point: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return nil }
        let q = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let g = lm.glyphIndex(for: q, in: tc)
        guard lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(q) else { return nil }
        return lm.characterIndexForGlyph(at: g)
    }

    /// Pasting a picture or a copied file stores it in the attachments folder and embeds it; text pastes as before.
    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if isEditable {
            if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty,
               onPasteFiles?(urls) == true { return }
            if board.string(forType: .string) == nil {
                if let png = board.data(forType: .png), onPastePicture?(png, "png") == true { return }
                if let tiff = board.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
                   onPastePicture?(png, "png") == true { return }
            }
        }
        super.paste(sender)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if gutter > 0, isEditable || foldsReadOnly, let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 {
            let q = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
            let c = lm.characterIndexForGlyph(at: lm.glyphIndex(for: q, in: tc))
            let start = (ts.string as NSString).lineRange(for: NSRange(location: min(c, ts.length - 1), length: 0)).location
            if let arrow = foldArrowRect(lineAt: start), arrow.insetBy(dx: -4, dy: -3).contains(p) {
                setFold(at: start, folded: nil)
                return
            }
        }
        if let ts = textStorage, ts.length > 0,
           let hit = queryGeometry(in: NSRange(location: 0, length: ts.length)).first(where: { $0.row != nil && $0.rect.contains(p) }),
           let row = hit.row {
            onOpenBlock?(row.note, row.raw)
            return
        }
        if !event.modifierFlags.contains(.option), let i = charIndex(at: p), let ts = textStorage {
            if let target = ts.attribute(.olLink, at: i, effectiveRange: nil) as? String {
                onLink?(target)
                return
            }
            if isEditable || foldsReadOnly, ts.attribute(.olBullet, at: i, effectiveRange: nil) != nil {
                if event.modifierFlags.contains(.command), isEditable { onZoomIn?(i) } else { setFold(at: i, folded: nil) }
                return
            }
            if toggleTask(at: i) { return }
        }
        super.mouseDown(with: event)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return }
        let origin = textContainerOrigin
        let s = ts.string as NSString
        let everything = NSRange(location: 0, length: ts.length)
        let glyphs = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let lines = s.lineRange(for: chars)
        let centre = Theme.dashW / 2
        let width = bounds.width - origin.x * 2
        func collapsedAway(_ loc: Int) -> Bool { loc < ts.length && ts.attribute(.olFolded, at: loc, effectiveRange: nil) != nil }
        func editing(_ loc: Int) -> Bool { activeRange.map { NSLocationInRange(loc, $0) } ?? false }
        func fragment(_ loc: Int) -> NSRect {
            // A hidden character has no glyph of its own, so measure from the first shown one on its line.
            var c = min(loc, ts.length - 1)
            let end = NSMaxRange(lineInfo(s, c).content)
            while c < end, c < ts.length - 1, Theme.livePreview, ts.attribute(.olHidden, at: c, effectiveRange: nil) != nil, !editing(c) { c += 1 }
            return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: c), effectiveRange: nil)
        }
        func indent(_ loc: Int) -> CGFloat {
            (ts.attribute(.paragraphStyle, at: loc, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0
        }

        Theme.guide.setFill()
        ts.enumerateAttribute(.olLevel, in: lines) { value, range, _ in
            guard let level = value as? Int, level > 0 else { return }
            let box = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: tc)
            for k in 0..<level {
                NSRect(x: origin.x + CGFloat(k) * Theme.tab + centre - 0.5, y: origin.y + box.minY, width: 1, height: box.height).fill()
            }
        }
        ts.enumerateAttribute(.olQuote, in: lines) { value, range, _ in
            guard value != nil, !collapsedAway(range.location) else { return }
            let top = fragment(range.location), bottom = fragment(NSMaxRange(range) - 1)
            NSRect(x: origin.x + indent(range.location) - 14, y: origin.y + top.minY + 1, width: 2,
                   height: bottom.maxY - top.minY - 7).fill()
        }
        ts.enumerateAttribute(.olRule, in: lines) { value, range, _ in
            guard value != nil, !collapsedAway(range.location), !editing(range.location) else { return }
            Theme.guide.setFill()
            NSRect(x: origin.x, y: origin.y + fragment(range.location).midY, width: width, height: 1).fill()
        }
        ts.enumerateAttribute(.olCallout, in: lines) { value, range, _ in
            guard let type = value as? String, !collapsedAway(range.location) else { return }
            var whole = NSRange()
            _ = ts.attribute(.olCallout, at: range.location, longestEffectiveRange: &whole, in: everything)
            let first = fragment(whole.location), last = fragment(NSMaxRange(whole) - 1)
            let raw = editing(whole.location)       // the title line is being edited as markdown
            let left = origin.x + max(0, indent(whole.location) - 16)
            let top = origin.y + (raw ? first.minY : first.midY)
            let frame = NSRect(x: left + 0.5, y: top, width: width - (left - origin.x) - 1, height: origin.y + last.maxY - top - 3)
            let color = Callout.color(type)
            color.withAlphaComponent(0.55).setStroke()
            let path = NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5)
            path.lineWidth = 1
            path.stroke()
            guard !raw, let title = ts.attribute(.olCalloutTitle, at: whole.location, effectiveRange: nil) as? String else { return }
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .bold), .foregroundColor: color, .kern: 1.1]
            let label = title.uppercased() as NSString
            let size = label.size(withAttributes: attrs)
            let patch = NSRect(x: frame.minX + 14, y: frame.minY - 9, width: size.width + 36, height: 18)
            NSColor.textBackgroundColor.setFill()
            patch.fill()
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium).applying(.init(paletteColors: [color]))
            if let icon = NSImage(systemSymbolName: Callout.symbol(type), accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                icon.draw(in: NSRect(x: patch.minX + 6, y: patch.midY - 7.5, width: 15, height: 15), from: .zero,
                          operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            label.draw(at: NSPoint(x: patch.minX + 27, y: patch.midY - size.height / 2), withAttributes: attrs)
        }
        for item in queryGeometry(in: lines) {
            let textAttrs: [NSAttributedString.Key: Any] = [.font: Theme.small, .foregroundColor: item.row == nil ? Theme.muted : Theme.text]
            guard let row = item.row else {
                (item.label as NSString).draw(at: NSPoint(x: item.rect.minX + 16, y: item.rect.minY + 2), withAttributes: textAttrs)
                continue
            }
            Theme.muted.setFill()
            NSBezierPath(ovalIn: NSRect(x: item.rect.minX + 3, y: item.rect.midY - 2, width: 4, height: 4)).fill()
            if row.noteFirst {
                let nameAttrs: [NSAttributedString.Key: Any] = [.font: Theme.small, .foregroundColor: Theme.link]
                (row.note as NSString).draw(at: NSPoint(x: item.rect.minX + 16, y: item.rect.minY + 2), withAttributes: nameAttrs)
                let nameWidth = (row.note as NSString).size(withAttributes: nameAttrs).width
                var rest = row.text
                let room = max(40, item.rect.width - nameWidth - 44)
                while rest.count > 8, (rest as NSString).size(withAttributes: textAttrs).width > room { rest = String(rest.dropLast(4)) + "…" }
                (rest as NSString).draw(at: NSPoint(x: item.rect.minX + 16 + nameWidth + 14, y: item.rect.minY + 2),
                                        withAttributes: [.font: Theme.small, .foregroundColor: Theme.muted])
                continue
            }
            let noteAttrs: [NSAttributedString.Key: Any] = [.font: Theme.named(bold: false, size: 11), .foregroundColor: Theme.link]
            let noteWidth = min(220, (row.note as NSString).size(withAttributes: noteAttrs).width)
            let room = max(60, item.rect.width - noteWidth - 40)
            var shown = row.text
            while shown.count > 8, (shown as NSString).size(withAttributes: textAttrs).width > room { shown = String(shown.dropLast(4)) + "…" }
            (shown as NSString).draw(at: NSPoint(x: item.rect.minX + 16, y: item.rect.minY + 2), withAttributes: textAttrs)
            let textWidth = (shown as NSString).size(withAttributes: textAttrs).width
            (row.note as NSString).draw(at: NSPoint(x: item.rect.minX + 16 + textWidth + 12, y: item.rect.minY + 4), withAttributes: noteAttrs)
        }
        ts.enumerateAttribute(.olRefText, in: lines) { value, range, _ in
            guard let text = value as? String, !collapsedAway(range.location) else { return }
            let g = lm.glyphIndexForCharacter(at: range.location)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let loc = lm.location(forGlyphAt: g)
            let at = NSPoint(x: origin.x + frag.minX + loc.x + 3, y: origin.y + frag.minY + loc.y - Theme.font.ascender)
            (text as NSString).draw(at: at, withAttributes: [
                .font: Theme.font, .foregroundColor: Theme.link,
                .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Theme.guide,
            ])
        }
        ts.enumerateAttribute(.olRefCount, in: lines) { value, range, _ in
            guard let n = value as? Int, !collapsedAway(range.location) else { return }
            let box = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: tc)
            let label = "\(n)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Theme.link]
            let size = label.size(withAttributes: attrs)
            let badge = NSRect(x: origin.x + box.maxX + 6, y: origin.y + box.midY - 10, width: max(20, size.width + 10), height: 17)
            Theme.link.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: badge, xRadius: 8, yRadius: 8).fill()
            label.draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2), withAttributes: attrs)
        }
        ts.enumerateAttribute(.olTask, in: lines) { value, range, _ in
            guard let mark = value as? String, !collapsedAway(range.location) else { return }
            let g = lm.glyphIndexForCharacter(at: range.location)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let loc = lm.location(forGlyphAt: g)
            let box = NSRect(x: origin.x + frag.minX + loc.x + 2, y: origin.y + frag.minY + loc.y - Theme.font.capHeight / 2 - 7, width: 14, height: 14)
            let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
            if mark.lowercased() == "x" {
                Theme.link.setFill()
                path.fill()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: box.minX + 3.2, y: box.midY + 0.4))
                tick.line(to: NSPoint(x: box.minX + 6, y: box.maxY - 3.8))
                tick.line(to: NSPoint(x: box.maxX - 3, y: box.minY + 3.8))
                tick.lineWidth = 1.7
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                NSColor.white.setStroke()
                tick.stroke()
            } else {
                Theme.muted.setStroke()
                path.lineWidth = 1.2
                path.stroke()
                if mark != " " {    // custom markers such as [I] [?] [*] keep their letter
                    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9.5, weight: .bold), .foregroundColor: Theme.muted]
                    let size = (mark as NSString).size(withAttributes: attrs)
                    (mark as NSString).draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2), withAttributes: attrs)
                }
            }
        }
        // A small arrow in front of every line that has something nested under it: down when open, right when collapsed.
        var lineAt = lines.location
        while gutter > 0, lineAt < NSMaxRange(lines) {
            let whole = s.lineRange(for: NSRange(location: lineAt, length: 0))
            if let box = foldArrowRect(lineAt: lineAt) {
                let shut = isFolded(at: lineAt)
                let arrow = NSBezierPath()
                if shut {
                    arrow.move(to: NSPoint(x: box.midX - 2, y: box.midY - 4))
                    arrow.line(to: NSPoint(x: box.midX + 3, y: box.midY))
                    arrow.line(to: NSPoint(x: box.midX - 2, y: box.midY + 4))
                } else {
                    arrow.move(to: NSPoint(x: box.midX - 4, y: box.midY - 2))
                    arrow.line(to: NSPoint(x: box.midX + 4, y: box.midY - 2))
                    arrow.line(to: NSPoint(x: box.midX, y: box.midY + 3))
                }
                arrow.close()
                (shut ? Theme.muted : Theme.faint.withAlphaComponent(0.55)).setFill()
                arrow.fill()
            }
            if whole.length == 0 { break }
            lineAt = NSMaxRange(whole)
        }
        Theme.bullet.setFill()
        ts.enumerateAttribute(.olBullet, in: lines) { value, range, _ in
            guard value != nil, !collapsedAway(range.location) else { return }
            let g = lm.glyphIndexForCharacter(at: range.location)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let loc = lm.location(forGlyphAt: g)
            let x = origin.x + frag.minX + loc.x + centre
            let y = origin.y + frag.minY + loc.y - Theme.font.xHeight / 2
            if self.isFolded(at: range.location) {      // a ring marks a collapsed block
                Theme.guide.setFill()
                NSBezierPath(ovalIn: NSRect(x: x - 7, y: y - 7, width: 14, height: 14)).fill()
                Theme.bullet.setFill()
            }
            NSBezierPath(ovalIn: NSRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)).fill()
        }
    }
}

// MARK: - Page properties

/// A property's value field. It says when it takes the keyboard, so suggestions can open before anything is typed.
final class PropField: NSTextField {
    var onFocus: (() -> Void)?
    /// Parts of the shown value that open something when clicked: where each sits in the text, and what it opens.
    var targets: [(range: NSRange, open: () -> Void)] = [] { didSet { window?.invalidateCursorRects(for: self) } }

    private func spans() -> [(rect: NSRect, open: () -> Void)] {
        guard currentEditor() == nil, !targets.isEmpty, let font = font else { return [] }
        let text = stringValue as NSString
        func width(_ to: Int) -> CGFloat { (text.substring(to: min(to, text.length)) as NSString).size(withAttributes: [.font: font]).width }
        return targets.map { t in
            let x0 = 2 + width(t.range.location), x1 = 2 + width(NSMaxRange(t.range))
            return (NSRect(x: x0, y: 0, width: min(x1, bounds.width) - x0, height: bounds.height), t.open)
        }.filter { $0.rect.width > 0 }
    }

    /// A click on a link or a date opens it. A click anywhere else in the field edits the value, as before.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let hit = spans().first(where: { $0.rect.contains(p) }) { hit.open(); return }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for span in spans() { addCursorRect(span.rect, cursor: .pointingHand) }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in self?.onFocus?() } }
        return ok
    }
}

final class PropsView: NSView, NSTextFieldDelegate {
    override var isFlipped: Bool { true }
    var suggest: ((Prop, String, Set<String>) -> [Completion])?     // property, typed part, values already in the field
    var isLinkProp: ((Prop) -> Bool)?
    var isDateProp: ((Prop) -> Bool)?
    var onOpenLink: ((String) -> Void)?         // a `[[link]]` in a value was clicked: its target
    var onOpenDay: ((String) -> Bool)?          // a date was clicked; false when there is no daily note to go to
    var canOpenDay = false
    var suggestNames: ((String, [String]) -> [Completion])?         // typed part, names this note already has
    private static let nameTag = -1                                 // the "Add property" name field
    private var datePopover: NSPopover?
    private var dateRow = 0
    private var arrowed = false                 // the list was moved through with the arrow keys
    var props: [Prop] = [] { didSet { stale = true } }
    var collapsible = false
    var collapsed = false
    var checkboxKeys: Set<String> = []
    var onSet: ((Prop, String) -> Void)?
    var onAdd: ((String) -> Bool)?              // a new property's name; false when it was refused
    var onRename: ((Prop, String) -> Bool)?
    var onRemove: ((Prop) -> Void)?
    var onResize: (() -> Void)?
    private var adding = false                  // the name field for a new property is showing
    private var focusKey: String?               // put the caret in this property's value after the next layout
    private var stale = true
    private var builtWidth: CGFloat = 0
    private var builtHeight: CGFloat = 0

    func layout(width: CGFloat) -> CGFloat {
        if !stale && width == builtWidth { return builtHeight }
        stale = false
        builtWidth = width
        subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        defer { builtHeight = y }
        guard !(props.isEmpty && collapsible) else { return 0 }
        if collapsible {
            let b = NSButton(title: (collapsed ? "▸" : "▾") + "  Properties (\(props.count))", target: self, action: #selector(toggle))
            b.isBordered = false
            b.font = Theme.small
            b.contentTintColor = Theme.muted
            b.alignment = .left
            b.frame = NSRect(x: 0, y: y, width: 240, height: 22)
            addSubview(b)
            y += 26
            if collapsed { return y }
        }
        for (i, p) in props.enumerated() {
            let key = NSTextField(string: p.key)        // the name can be edited too: that renames the property
            key.font = Theme.small
            key.textColor = Theme.muted
            key.isBordered = false
            key.drawsBackground = false
            key.focusRingType = .none
            key.lineBreakMode = .byTruncatingTail
            key.toolTip = "Click to rename this property"
            key.tag = i
            key.target = self
            key.action = #selector(renamed(_:))
            let keyW = min(170, (width * 0.36).rounded())      // narrower in the side panel
            key.frame = NSRect(x: 4, y: y + 2, width: keyW, height: 22)
            addSubview(key)
            let remove = NSButton(title: "×", target: self, action: #selector(removed(_:)))
            remove.isBordered = false
            remove.font = Theme.small
            remove.contentTintColor = Theme.faint
            remove.toolTip = "Remove this property"
            remove.tag = i
            remove.frame = NSRect(x: width - 20, y: y + 2, width: 20, height: 22)
            addSubview(remove)
            let dated = p.editable && (isDateProp?(p) ?? false)
            let frame = NSRect(x: keyW + 14, y: y + 2, width: max(60, width - keyW - (dated ? 62 : 38)), height: 22)
            if dated, let image = NSImage(systemSymbolName: "calendar", accessibilityDescription: "Pick a date") {
                let pick = NSButton(image: image, target: self, action: #selector(pickDate(_:)))
                pick.isBordered = false
                pick.contentTintColor = Theme.faint
                pick.toolTip = "Pick a date"
                pick.tag = i
                pick.frame = NSRect(x: width - 44, y: y + 2, width: 22, height: 22)
                addSubview(pick)
            }
            let lower = p.value.lowercased()
            if p.list == nil && p.editable && (checkboxKeys.contains(p.key) || lower == "true" || lower == "false") {
                let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(ticked(_:)))
                box.state = lower == "true" ? .on : .off
                box.tag = i
                box.frame = NSRect(x: keyW + 14, y: y + 2, width: 24, height: 22)
                addSubview(box)
            } else {
                let field = PropField(string: PropsView.display(p))
                field.font = Theme.small
                field.delegate = self
                field.onFocus = { [weak self, weak field] in if let f = field, f.stringValue.isEmpty { self?.refreshSuggestions(f) } }
                if p.list != nil { field.textColor = Theme.link }
                // Links in the value open their note, and a date opens that day.
                let shown = PropsView.display(p)
                let whole = shown as NSString
                var targets: [(range: NSRange, open: () -> Void)] = []
                for m in RX.link.matches(in: shown, range: NSRange(location: 0, length: whole.length)) {
                    let target = whole.substring(with: m.range(at: 1))
                    targets.append((m.range, { [weak self] in self?.onOpenLink?(target) }))
                }
                if targets.isEmpty, canOpenDay, whole.length >= 10,
                   let d = RX.isoDate.firstMatch(in: shown, range: NSRange(location: 0, length: whole.length)), d.range.location == 0 {
                    let day = whole.substring(with: d.range)
                    targets.append((d.range, { [weak self] in if self?.onOpenDay?(day) != true { NSSound.beep() } }))
                }
                field.targets = targets
                if !targets.isEmpty {
                    field.textColor = Theme.link
                    field.toolTip = "Click to open. Click beside the value to edit it."
                }
                field.isBordered = false
                field.drawsBackground = false
                field.focusRingType = .none
                field.isEditable = p.editable || p.list != nil
                field.placeholderString = dated ? "Empty — type a day (tomorrow, 15 dec) or pick one" : "Empty"
                if dated, !p.value.isEmpty { field.toolTip = friendlyDay(p.value) + (targets.isEmpty ? "" : ". Click to open that day; click beside it to edit.") }
                field.lineBreakMode = .byTruncatingTail
                field.tag = i
                field.target = self
                field.action = #selector(edited(_:))
                field.frame = frame
                addSubview(field)
                if p.key == focusKey {
                    focusKey = nil
                    DispatchQueue.main.async { [weak field] in field?.window?.makeFirstResponder(field) }
                }
            }
            y += 26
        }
        if adding {
            let name = PropField(string: "")
            name.font = Theme.small
            name.tag = PropsView.nameTag
            name.delegate = self
            name.onFocus = { [weak self, weak name] in if let f = name { self?.refreshSuggestions(f) } }
            name.placeholderString = "Pick a property or type a new name"
            name.focusRingType = .none
            name.target = self
            name.action = #selector(named(_:))
            name.frame = NSRect(x: 4, y: y + 2, width: min(240, width - 8), height: 22)
            addSubview(name)
            DispatchQueue.main.async { [weak name] in name?.window?.makeFirstResponder(name) }
        } else {
            let add = NSButton(title: "+  Add property", target: self, action: #selector(startAdding))
            add.isBordered = false
            add.font = Theme.small
            add.contentTintColor = Theme.faint
            add.alignment = .left
            add.frame = NSRect(x: 2, y: y + 2, width: 140, height: 22)
            addSubview(add)
        }
        y += 26
        return y
    }

    @objc private func startAdding() {
        adding = true
        stale = true
        onResize?()
    }

    /// Test hook: clicks "Add property", types, and presses Return. Returns what the list offered.
    func nameTest(typed: String) -> [String] {
        startAdding()
        _ = layout(width: builtWidth)
        guard let field = subviews.compactMap({ $0 as? PropField }).first(where: { $0.tag == PropsView.nameTag }),
              field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() as? NSTextView else { return ["(no name field)"] }
        editor.string = typed
        field.stringValue = typed
        refreshSuggestions(field)
        let popup = CompletionPopup.shared
        let shown = popup.isVisible(for: field) ? popup.items.map { $0.title + " (" + $0.detail + ")" } : ["(popup closed)"]
        _ = control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        named(field)
        return shown
    }

    @objc private func named(_ sender: NSTextField) {
        CompletionPopup.shared.hide()
        let name = sender.stringValue.trimmingCharacters(in: .whitespaces)
        adding = false
        stale = true
        if !name.isEmpty {
            focusKey = name
            if onAdd?(name) != true { focusKey = nil; NSSound.beep() }
        }
        onResize?()
    }

    @objc private func renamed(_ sender: NSTextField) {
        guard sender.tag < props.count else { return }
        let old = props[sender.tag]
        let name = sender.stringValue.trimmingCharacters(in: .whitespaces)
        guard name != old.key else { return }
        if name.isEmpty || onRename?(old, name) != true {       // refused (taken or not a usable name): put the old name back
            sender.stringValue = old.key
            NSSound.beep()
        }
    }

    @objc private func removed(_ sender: NSButton) {
        guard sender.tag < props.count else { return }
        let p = props[sender.tag]
        if !PropsView.display(p).isEmpty {      // a value would be lost: ask first
            let alert = NSAlert()
            alert.messageText = "Remove “\(p.key)” from this note?"
            alert.informativeText = "Its value, “\(PropsView.display(p))”, is removed with it."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        onRemove?(p)
    }

    /// Opens a small calendar next to a date property. A click on a day writes it.
    @objc private func pickDate(_ sender: NSButton) {
        guard sender.tag < props.count else { return }
        dateRow = sender.tag
        let picker = NSDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.isBordered = false
        picker.drawsBackground = false
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        picker.dateValue = f.date(from: String(props[sender.tag].value.prefix(10))) ?? Date()
        picker.target = self
        picker.action = #selector(datePicked(_:))
        picker.sizeToFit()
        let holder = NSViewController()
        holder.view = NSView(frame: NSRect(x: 0, y: 0, width: picker.frame.width + 20, height: picker.frame.height + 20))
        picker.setFrameOrigin(NSPoint(x: 10, y: 10))
        holder.view.addSubview(picker)
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = holder
        pop.contentSize = holder.view.frame.size
        datePopover = pop
        pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @objc private func datePicked(_ sender: NSDatePicker) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        datePopover?.close()
        datePopover = nil
        guard dateRow < props.count else { return }
        onSet?(props[dateRow], f.string(from: sender.dateValue))
    }

    @objc private func toggle() {
        collapsed.toggle()
        stale = true
        onResize?()
    }

    @objc private func ticked(_ sender: NSButton) {
        guard sender.tag < props.count else { return }
        onSet?(props[sender.tag], sender.state == .on ? "true" : "false")
    }

    static func display(_ p: Prop) -> String { p.list?.joined(separator: ", ") ?? p.value }

    // MARK: Suggestions for a value

    /// Test hook: a mouse click on the first link or date of that property's value, found and delivered the way the window does it.
    func clickTest(key: String) -> Bool {
        guard let field = subviews.compactMap({ $0 as? PropField }).first(where: { $0.tag >= 0 && $0.tag < props.count && props[$0.tag].key == key }),
              !field.targets.isEmpty, let window = window else { return false }
        let p = field.convert(NSPoint(x: 14, y: field.bounds.midY), to: nil)
        guard let under = window.contentView?.superview?.hitTest(p) ?? window.contentView?.hitTest(p),
              let e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return false }
        print("click lands on:", type(of: under))
        under.mouseDown(with: e)
        return true
    }

    /// Test hook: clicks into a property, types, and presses Return. Returns what the list offered.
    func typeTest(key: String, typed: String) -> [String] {
        guard let field = subviews.compactMap({ $0 as? PropField }).first(where: { $0.tag >= 0 && $0.tag < props.count && props[$0.tag].key == key }),
              field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() as? NSTextView else { return ["(no such field)"] }
        editor.string = field.stringValue + typed
        field.stringValue = editor.string
        refreshSuggestions(field)
        let popup = CompletionPopup.shared
        let shown = popup.isVisible(for: field) ? popup.items.map { $0.title + " → " + $0.insert } : ["(popup closed)"]
        if !control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))) { edited(field) }
        return shown
    }

    /// Opens the list under a value field with what fits the part being typed; closes it when nothing fits.
    func refreshSuggestions(_ field: NSTextField) {
        let popup = CompletionPopup.shared
        if field.tag == PropsView.nameTag {
            let items = suggestNames?(field.stringValue, props.map { $0.key }) ?? []
            guard !items.isEmpty, let window = field.window, field.currentEditor() != nil else { popup.hide(); return }
            arrowed = false
            let box = window.convertToScreen(field.convert(field.bounds, to: nil))
            popup.show(items, at: NSRect(x: box.minX + 10, y: box.minY, width: 1, height: box.height), owner: field) { [weak self, weak field] item in
                guard let self = self, let f = field else { return }
                self.accept(item, in: f)
                self.named(f)           // a clicked name is added at once
            }
            return
        }
        guard field.tag >= 0, field.tag < props.count, field.isEditable, let window = field.window, field.currentEditor() != nil else { popup.hide(); return }
        let typed = field.stringValue
        let seg = propSegment(typed)
        let before = (typed as NSString).substring(to: seg.start)
        let taken = Set(listValues(before).values.map { $0.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "").lowercased() })
        let items = suggest?(props[field.tag], seg.query, taken) ?? []
        guard !items.isEmpty else { popup.hide(); return }
        arrowed = false
        let box = window.convertToScreen(field.convert(field.bounds, to: nil))
        popup.show(items, at: NSRect(x: box.minX + 10, y: box.minY, width: 1, height: box.height), owner: field) { [weak self, weak field] item in
            guard let self = self, let f = field else { return }
            self.accept(item, in: f)
            if f.tag < self.props.count, self.isDateProp?(self.props[f.tag]) ?? false { self.edited(f) }      // a clicked day is saved at once
        }
    }

    /// Puts the chosen value in place of the part being typed. Values before it stay.
    func accept(_ item: Completion, in field: NSTextField) {
        let typed = field.stringValue
        let new = field.tag == PropsView.nameTag ? item.insert : (typed as NSString).substring(to: propSegment(typed).start) + item.insert
        field.stringValue = new
        if let editor = field.currentEditor() {
            editor.string = new
            editor.selectedRange = NSRange(location: (new as NSString).length, length: 0)
        }
        CompletionPopup.shared.hide()
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? PropField { refreshSuggestions(field) }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let field = obj.object as? PropField, CompletionPopup.shared.isVisible(for: field) { CompletionPopup.shared.hide() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let popup = CompletionPopup.shared
        guard let field = control as? PropField, popup.isVisible(for: field) else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): popup.move(1); arrowed = true; return true
        case #selector(NSResponder.moveUp(_:)): popup.move(-1); arrowed = true; return true
        case #selector(NSResponder.cancelOperation(_:)): popup.hide(); return true
        case #selector(NSResponder.insertTab(_:)):
            if let item = popup.selected { accept(item, in: field) }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            // Return takes the suggestion for a property of links (or after the arrow keys), then saves as usual.
            // For free text it saves exactly what was typed.
            if field.tag == PropsView.nameTag {     // the first choice is an existing name whenever one fits
                if let item = popup.selected, arrowed || !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { accept(item, in: field) } else { popup.hide() }
                return false
            }
            let linky = field.tag < props.count && (isLinkProp?(props[field.tag]) ?? false)
            let dated = field.tag < props.count && (isDateProp?(props[field.tag]) ?? false)
            let typedSomething = !propSegment(field.stringValue).query.isEmpty
            if ((linky || dated) && typedSomething) || arrowed, let item = popup.selected { accept(item, in: field) } else { popup.hide() }
            return false
        default: return false
        }
    }

    @objc private func edited(_ sender: NSTextField) {
        guard sender.tag >= 0, sender.tag < props.count, sender.stringValue != PropsView.display(props[sender.tag]) else { return }
        onSet?(props[sender.tag], sender.stringValue)
    }
}

// MARK: - Autocomplete popup

/// One result of a `{{query …}}` block.
final class QueryRow: NSObject {
    let text: String
    let note: String
    let raw: String
    var noteFirst = false       // a base row: the note's name leads, its column values follow
    init(text: String, note: String, raw: String) {
        self.text = text
        self.note = note
        self.raw = raw
    }
}

final class QueryResult: NSObject {
    let rows: [QueryRow]
    let total: Int
    init(rows: [QueryRow], total: Int) {
        self.rows = rows
        self.total = total
    }
    /// Space the results need under the query line.
    var height: CGFloat { CGFloat(max(rows.count, 1) + (total > rows.count ? 1 : 0)) * 22 + 10 }
}

struct Completion {
    let title: String
    let detail: String
    let insert: String
    var action: (() -> String?)? = nil      // builds the text to insert when it is not known up front
}

/// The bar of formatting buttons shown over selected text. It never takes keyboard focus, so the selection stays.
final class FormatBar: NSObject {
    static let shared = FormatBar()
    private let panel: NSPanel
    private weak var owner: OutlineTextView?
    private static let items: [(symbol: String, tip: String, action: Selector)] = [
        ("bold", "Bold (⌘B)", #selector(OutlineTextView.formatBold(_:))),
        ("italic", "Italic (⌘I)", #selector(OutlineTextView.formatItalic(_:))),
        ("strikethrough", "Strikethrough (⇧⌘X)", #selector(OutlineTextView.formatStrike(_:))),
        ("highlighter", "Highlight (⇧⌘H)", #selector(OutlineTextView.formatHighlight(_:))),
        ("chevron.left.forwardslash.chevron.right", "Code (⌘E)", #selector(OutlineTextView.formatCode(_:))),
        ("link", "Link to a note (⌘K)", #selector(OutlineTextView.formatLink(_:))),
        ("checkmark.square", "Checkbox: to do, done, none (⌘↩)", #selector(OutlineTextView.formatCheckbox(_:))),
    ]

    override init() {
        let width = CGFloat(FormatBar.items.count) * 30 + 8
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 32),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.level = .popUpMenu
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.becomesKeyOnlyIfNeeded = true
        let box = NSVisualEffectView(frame: panel.contentView!.bounds)
        box.material = .menu
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.masksToBounds = true
        box.autoresizingMask = [.width, .height]
        for (i, item) in FormatBar.items.enumerated() {
            let image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.tip)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)) ?? NSImage()
            let b = NSButton(image: image, target: self, action: #selector(pressed(_:)))
            b.isBordered = false
            b.refusesFirstResponder = true
            b.toolTip = item.tip
            b.tag = i
            b.contentTintColor = .labelColor
            b.frame = NSRect(x: 4 + CGFloat(i) * 30, y: 3, width: 30, height: 26)
            box.addSubview(b)
        }
        panel.contentView = box
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSScrollView.willStartLiveScrollNotification, object: nil)
    }

    var contentView: NSView? { panel.contentView }
    func isVisible(for view: NSView) -> Bool { panel.isVisible && owner === view }

    @objc private func pressed(_ sender: NSButton) {
        guard let view = owner, FormatBar.items.indices.contains(sender.tag) else { return }
        _ = view.perform(FormatBar.items[sender.tag].action, with: nil)
    }

    @objc private func scrolled() { hide() }

    /// Test hook: presses the bar's button with this tooltip start ("Strikethrough"), as a click does.
    func press(_ name: String) -> Bool {
        guard panel.isVisible, let b = panel.contentView?.subviews.compactMap({ $0 as? NSButton }).first(where: { ($0.toolTip ?? "").hasPrefix(name) }) else { return false }
        b.performClick(nil)
        return true
    }

    /// `rect` is the selection on screen. The bar sits just above it, or below when there is no room.
    func show(over rect: NSRect, owner: OutlineTextView) {
        self.owner = owner
        let size = panel.frame.size
        var origin = NSPoint(x: rect.minX, y: rect.maxY + 6)
        if let screen = owner.window?.screen?.visibleFrame {
            if origin.y + size.height > screen.maxY { origin.y = rect.minY - size.height - 6 }
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
        }
        panel.setFrameOrigin(origin)
        if !panel.isVisible, let window = owner.window { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

/// The suggestion list under the caret. It never takes keyboard focus, so typing continues.
final class CompletionPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = CompletionPopup()
    private(set) var items: [Completion] = []
    private let panel: NSPanel
    private let table = NSTableView()
    private weak var owner: NSView?
    private var onPick: ((Completion) -> Void)?
    private let rowHeight: CGFloat = 28
    private let width: CGFloat = 460

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.level = .popUpMenu
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let box = NSVisualEffectView(frame: panel.contentView!.bounds)
        box.material = .menu
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.masksToBounds = true
        box.autoresizingMask = [.width, .height]
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        column.width = width - 12
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = rowHeight
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.frame = box.bounds.insetBy(dx: 6, dy: 6)
        table.autoresizingMask = [.width, .height]
        box.addSubview(table)
        panel.contentView = box
    }

    var contentView: NSView? { panel.contentView }
    var selected: Completion? { items.indices.contains(table.selectedRow) ? items[table.selectedRow] : items.first }
    func isVisible(for view: NSView) -> Bool { panel.isVisible && owner === view }

    func show(_ items: [Completion], at caret: NSRect, owner: NSView, onPick: @escaping (Completion) -> Void) {
        self.items = items
        self.owner = owner
        self.onPick = onPick
        let height = CGFloat(items.count) * rowHeight + 12
        var origin = NSPoint(x: caret.minX - 10, y: caret.minY - height - 4)
        if let screen = owner.window?.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = caret.maxY + 4 }
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - width - 4)
        }
        table.reloadData()      // before resizing: a resize lays the table out against the new rows
        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: width, height: height), display: false)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        if !panel.isVisible, let window = owner.window {
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        let row = (max(table.selectedRow, 0) + delta + items.count) % items.count
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked() {
        if items.indices.contains(table.clickedRow) { onPick?(items[table.clickedRow]) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let field = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        guard items.indices.contains(row) else { return field }
        let item = items[row]
        let text = NSMutableAttributedString(string: item.title, attributes: [.font: Theme.small, .foregroundColor: NSColor.labelColor])
        if !item.detail.isEmpty {
            text.append(NSAttributedString(string: "   " + item.detail,
                                           attributes: [.font: Theme.named(bold: false, size: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        field.attributedStringValue = text
        return field
    }
}
