import AppKit

final class ClosureTarget: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

// MARK: - Toolbar

extension AppController: NSToolbarDelegate, NSToolbarItemValidation {
    private static let specs: [(id: String, symbol: String, label: String, tip: String, action: Selector)] = [
        ("sidebar", "sidebar.left", "Sidebar", "Show or hide the sidebar (⌃⌘S)", #selector(toggleSidebar)),
        ("back", "chevron.left", "Back", "Back (⌘[)", #selector(goBack)),
        ("forward", "chevron.right", "Forward", "Forward (⌘])", #selector(goForward)),
        ("today", "sun.max", "Today", "Open today's daily note, creating it if needed (⇧⌘J)", #selector(openToday)),
        ("calendar", "calendar", "Calendar", "Pick a day", #selector(showCalendar(_:))),
        ("newNote", "square.and.pencil", "New note", "New note (⌘N)", #selector(newNoteCommand)),
        ("template", "doc.on.doc", "Templates", "New note from a template, or insert one here", #selector(newNoteCommand)),
        ("capture", "bolt", "Quick capture", "Add a task, idea, question or reminder to today (⌥⌘N)", #selector(showCapture(_:))),
        ("attach", "paperclip", "Attach", "Attach a file to this note", #selector(attachCommand)),
        ("collapse", "arrow.down.right.and.arrow.up.left", "Collapse all", "Collapse every block", #selector(collapseAll)),
        ("expand", "arrow.up.left.and.arrow.down.right", "Expand all", "Expand every block", #selector(expandAll)),
        ("pin", "pin", "Pin", "Pin this note to the top of the sidebar", #selector(togglePin)),
        ("props", "list.bullet.rectangle", "Properties", "Show or hide the properties panel", #selector(toggleProps)),
        ("side", "sidebar.right", "Side panel", "Open this note in a side panel (⌥⌘S). Control+click a link or a note in the sidebar to open it there", #selector(toggleSide)),
        ("random", "shuffle", "Random note", "Open a random note", #selector(openRandom)),
        ("obsidian", "arrow.up.forward.app", "Open in Obsidian", "Open this note in Obsidian", #selector(openInObsidian)),
        ("settings", "gearshape", "Settings", "Settings (⌥⌘,)", #selector(openSettings)),
        ("more", "ellipsis.circle", "More", "Collapse or expand all blocks, attach a file, random note, open in Obsidian", #selector(newNoteCommand)),
    ]

    func buildToolbar() {
        let toolbar = NSToolbar(identifier: "LapaToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
    }

    /// The buttons that make sense for this vault: ones that need a folder that is not set are left out.
    private var wantedItems: [NSToolbarItem.Identifier] {
        let s = Settings.shared
        // Three groups: getting around and today, making things, and what this note shows. The rest sits under More.
        _ = s
        var ids = ["sidebar", "space", "back", "forward", "space"]
        if vault?.dailyFolder != nil { ids += ["today", "calendar", "capture", "space"] }
        ids.append("newNote")
        if !(vault?.templates.isEmpty ?? true) { ids.append("template") }
        ids += ["flex", "pin", "props", "side", "space", "more", "settings"]
        return ids.map { $0 == "space" ? .space : $0 == "flex" ? .flexibleSpace : NSToolbarItem.Identifier($0) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { wantedItems }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        AppController.specs.map { NSToolbarItem.Identifier($0.id) } + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let spec = AppController.specs.first(where: { $0.id == id.rawValue }) else { return nil }
        let item: NSToolbarItem
        if spec.id == "template" {
            let m = NSMenuToolbarItem(itemIdentifier: id)
            m.showsIndicator = true
            m.menu = templateMenu()
            item = m
        } else if spec.id == "more" {
            let m = NSMenuToolbarItem(itemIdentifier: id)
            m.showsIndicator = false
            m.menu = moreMenu()
            item = m
        } else {
            item = NSToolbarItem(itemIdentifier: id)
            item.target = self
            item.action = spec.action
        }
        item.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.label)
        item.label = spec.label
        item.toolTip = spec.tip
        item.isBordered = true
        if ["sidebar", "back", "forward"].contains(spec.id) { item.isNavigational = true }     // these sit at the leading edge, before the title
        toolbarItems[spec.id] = item
        return item
    }

    /// Adds or removes buttons after a rescan or a settings change, and refreshes the template menu.
    func refreshToolbar() {
        guard let toolbar = window?.toolbar else { return }
        let wanted = wantedItems
        if toolbar.items.map({ $0.itemIdentifier }) != wanted {
            while !toolbar.items.isEmpty { toolbar.removeItem(at: 0) }
            for (i, id) in wanted.enumerated() { toolbar.insertItem(withItemIdentifier: id, at: i) }
        }
        (toolbarItems["template"] as? NSMenuToolbarItem)?.menu = templateMenu()
        (toolbarItems["more"] as? NSMenuToolbarItem)?.menu = moreMenu()
    }

    /// The actions that are used now and then, kept out of the bar itself. Attach is left out when no attachments folder is set.
    private func moreMenu() -> NSMenu {
        let menu = NSMenu(title: "More")
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        }
        add("Rename or Move Note…", "pencil.line", #selector(renameCommand))
        menu.addItem(.separator())
        add("Collapse All Blocks", "arrow.down.right.and.arrow.up.left", #selector(collapseAll))
        add("Expand All Blocks", "arrow.up.left.and.arrow.down.right", #selector(expandAll))
        menu.addItem(.separator())
        if Settings.shared.folder("attachmentsFolder").path != nil { add("Attach a File…", "paperclip", #selector(attachCommand)) }
        add("Random Note", "shuffle", #selector(openRandom))
        add("Open in Obsidian", "arrow.up.forward.app", #selector(openInObsidian))
        return menu
    }

    /// The single note on screen, if that is what is showing (not the journal, tasks or a tag page).
    var currentNote: Note? { pages.count == 1 && !current.isEmpty && tagView == nil && specialView == nil ? pages[0].note : nil }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier.rawValue {
        case "back": return !history.isEmpty
        case "forward": return !future.isEmpty
        case "collapse", "expand": return !pages.isEmpty
        case "attach": return currentNote != nil
        case "obsidian": return currentNote != nil
        case "side": return currentNote != nil || sidePage != nil
        case "pin":
            let pinned = currentNote.map { Settings.shared.pinned.contains($0.name) } ?? false
            item.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: "Pin")
            item.toolTip = pinned ? "Unpin this note" : "Pin this note to the top of the sidebar"
            return currentNote != nil
        case "props":
            let on = Settings.shared.isOn("showProps")
            item.image = NSImage(systemSymbolName: on ? "list.bullet.rectangle.fill" : "list.bullet.rectangle", accessibilityDescription: "Properties")
            item.toolTip = on ? "Hide the properties panel" : "Show the properties panel"
            return true
        default: return true
        }
    }

    // MARK: Settings

    @objc func openSettings() { showSettings(tab: nil) }

    func showSettings(tab: Int?) {
        if settingsWindow == nil { settingsWindow = SettingsWindowController(app: self) }
        settingsWindow?.show(tab: tab)
    }

    /// Applies changed settings to what is on screen. `rescan` when folders or hidden folders changed.
    func settingsChanged(rescan: Bool) {
        allPages.forEach { $0.save() }
        Theme.apply(Settings.shared)
        scroll.backgroundColor = Theme.background
        sideScroll.backgroundColor = Theme.background
        sidebarView.needsDisplay = true
        outline.reloadData()
        if rescan { self.rescan() } else { refreshToolbar() }
        let position = scroll.contentView.bounds.origin
        let side = sidePage?.note.name
        if !current.isEmpty, !current.contains(":"), vault.byName[current.lowercased()] == nil { current = "" }
        if current.isEmpty && vault.dailyFolder == nil { open("tasks:", record: false) } else { open(current, record: false) }
        doc.scroll(position)
        if let name = side, vault.byName[name.lowercased()] != nil { openSide(name) } else if side != nil { closeSide() }
    }

    func openAtLaunch() {
        let s = Settings.shared
        let wanted = s.get("launch") == "last" ? s.get("lastNote") : s.get("launch") == "note" ? s.get("launchNote") : ""
        if !wanted.isEmpty, vault.byName[wanted.lowercased()] != nil { open(wanted, record: true); return }
        if vault.dailyFolder == nil { open("tasks:", record: false) } else { openJournal() }
    }

    @objc func biggerText() { changeSize(1) }
    @objc func smallerText() { changeSize(-1) }

    private func changeSize(_ by: CGFloat) {
        Settings.shared.set("size", String(Int(min(28, max(11, Theme.size + by)))))
        settingsChanged(rescan: false)
        settingsWindow?.rebuild()
    }

    // MARK: Simple buttons

    @objc func openToday() {
        guard vault.dailyFolder != nil else { NSSound.beep(); return }
        let day = AppController.today()
        if vault.byName[day] == nil, !createDaily(day) { return }
        open(day, record: true)
    }

    @objc func collapseAll() { allPages.forEach { $0.text.foldAll() } }

    @objc func expandAll() {
        allPages.forEach { $0.text.unfoldAll(); $0.text.onFoldChange?() }
    }

    @objc func toggleProps() {
        Settings.shared.set("showProps", Settings.shared.isOn("showProps") ? "0" : "1")
        relayout()
    }

    @objc func togglePin() {
        guard let note = currentNote else { NSSound.beep(); return }
        var list = Settings.shared.pinned
        if let i = list.firstIndex(of: note.name) { list.remove(at: i) } else { list.append(note.name) }
        Settings.shared.pinned = list
        outline.reloadData()
        if !pinnedNode.children.isEmpty { outline.expandItem(pinnedNode) }
    }

    @objc func openRandom() {
        let daily = vault.dailyFolder?.standardizedFileURL.path
        let templates = Set(vault.templates.map { $0.url.path })
        let pool = vault.notes.filter { $0.url.deletingLastPathComponent().standardizedFileURL.path != daily && !templates.contains($0.url.path) && $0.name != current }
        guard let pick = pool.randomElement() else { NSSound.beep(); return }
        open(pick.name, record: true)
    }

    @objc func openInObsidian() {
        guard let note = currentNote else { NSSound.beep(); return }
        var parts = URLComponents()
        parts.scheme = "obsidian"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "path", value: note.url.path)]
        if let url = parts.url, !NSWorkspace.shared.open(url) { NSSound.beep() }
    }

    // MARK: Templates

    private func templateMenu() -> NSMenu {
        let menu = NSMenu(title: "Templates")
        let templates = (vault?.templates ?? []).sorted { $0.name < $1.name }
        menu.addItem(withTitle: "New note from…", action: nil, keyEquivalent: "")
        for t in templates {
            let where_ = destination(template: t).name
            let item = menu.addItem(withTitle: "\(t.name)   →   \(where_)", action: #selector(newFromTemplate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = t.name
        }
        menu.addItem(.separator())
        let insert = NSMenu(title: "Insert")
        for t in templates {
            let item = insert.addItem(withTitle: t.name, action: #selector(insertTemplate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = t.name
        }
        let parent = menu.addItem(withTitle: "Insert into this note", action: nil, keyEquivalent: "")
        parent.submenu = insert
        return menu
    }

    @objc func newFromTemplate(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let t = vault.templates.first(where: { $0.name == name }) else { return }
        offerCreate("", template: t)
    }

    /// Puts a template's body (without its properties block) at the caret. Goes through the editor, so it can be undone.
    @objc func insertTemplate(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let t = vault.templates.first(where: { $0.name == name }),
              let page = pages.first, page.text.isEditable else { NSSound.beep(); return }
        let body = splitFront(vault.newNoteText(name: page.note.name, template: t)).body
        page.text.insertText(body.trimmingCharacters(in: .newlines), replacementRange: page.text.selectedRange())
    }

    // MARK: Quick capture

    /// Adds one line to today's daily note, under its "Tasks" heading when it has one. Creates the note if needed.
    @discardableResult
    func capture(_ text: String, mark: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard !clean.isEmpty, vault.dailyFolder != nil else { return false }
        let day = AppController.today()
        if vault.byName[day] == nil, !createDaily(day) { return false }
        guard let note = vault.byName[day] else { return false }
        allPages.filter { $0.note === note }.forEach { $0.save() }
        guard let now = try? String(contentsOf: note.url, encoding: .utf8),
              let changed = insertUnderHeading(now, headings: ["Tasks"], line: "- [\(mark)] \(clean)", appendIfMissing: true) else { return false }
        do { try Data(changed.utf8).write(to: note.url, options: .atomic) } catch { NSAlert(error: error).runModal(); return false }
        allPages.forEach { $0.checkDisk() }
        scheduleReindex()
        return true
    }

    @objc func showCapture(_ sender: Any?) {
        guard vault.dailyFolder != nil else { NSSound.beep(); return }
        let field = NSTextField(string: "")
        field.placeholderString = "Type and press Return"
        field.font = NSFont.systemFont(ofSize: 14)
        let kind = NSSegmentedControl(labels: ["Task", "Idea", "Question", "Reminder"], trackingMode: .selectOne, target: nil, action: nil)
        kind.selectedSegment = 0
        let hint = NSTextField(labelWithString: "Goes into today's daily note, under Tasks.")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [field, kind, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        field.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let pop = present(stack, from: "capture")
        let done = ClosureTarget { [weak self, weak pop] in
            let marks = [" ", "I", "?", "*"]
            if self?.capture(field.stringValue, mark: marks[max(0, kind.selectedSegment)]) == true { pop?.close() } else { NSSound.beep() }
        }
        field.target = done
        field.action = #selector(ClosureTarget.fire)
        objc_setAssociatedObject(field, "done", done, .OBJC_ASSOCIATION_RETAIN)
        pop.contentViewController?.view.window?.makeFirstResponder(field)
    }

    /// Shows a view in a popover hanging from a toolbar button (or the window's top edge when that button is hidden).
    private func present(_ view: NSView, from id: String) -> NSPopover {
        popover?.close()
        let vc = NSViewController()
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        vc.view = view
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.contentSize = view.frame.size
        pop.behavior = .transient
        popover = pop
        if #available(macOS 14.0, *), let item = toolbarItems[id], window.toolbar?.items.contains(item) == true {
            pop.show(relativeTo: item)
        } else if let content = window.contentView {
            pop.show(relativeTo: NSRect(x: content.bounds.midX - 1, y: content.bounds.maxY - 2, width: 2, height: 2), of: content, preferredEdge: .minY)
        }
        return pop
    }

    // MARK: Calendar

    @objc func showCalendar(_ sender: Any?) {
        guard vault.dailyFolder != nil else { NSSound.beep(); return }
        let month = MonthView(frame: NSRect(x: 0, y: 0, width: 266, height: 252))
        let days = Set(vault.dailyNotes(limit: 100_000).map { $0.name })
        month.hasNote = { days.contains($0) }
        let pop = present(month, from: "calendar")
        month.onPick = { [weak self, weak pop] day in
            pop?.close()
            self?.openDay(day)
        }
    }

    // MARK: Attach

    @objc func attachCommand() {
        guard currentNote != nil else { NSSound.beep(); return }
        let panel = NSOpenPanel()
        panel.message = "Choose a file to attach"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if attach(url) == nil { NSSound.beep() }
    }

    /// Copies a file into the attachments folder (never over an existing one) and embeds it at the caret.
    func attach(_ file: URL, to target: PageView? = nil) -> String? {
        store(named: file.lastPathComponent, in: target) { try FileManager.default.copyItem(at: file, to: $0) }
    }

    /// Stores picture data (a pasted screenshot, say) the same way.
    func attachPicture(_ data: Data, ext: String, to target: PageView? = nil) -> String? {
        store(named: "Picture." + ext, in: target) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    /// The page being typed in: the one holding the caret, else the first one shown.
    private var typingPage: PageView? {
        allPages.first { $0.text === window.firstResponder } ?? pages.first
    }

    /// Puts a file into the attachments folder and embeds it at the caret. A picture is named after the note
    /// it goes into; any other file keeps its name. Nothing already in the folder is overwritten.
    private func store(named original: String, in target: PageView?, write: (URL) throws -> Void) -> String? {
        guard let rel = Settings.shared.folder("attachmentsFolder").path, let page = target ?? typingPage, page.text.isEditable else { return nil }
        let folder = vault.root.appendingPathComponent(rel)
        let fm = FileManager.default
        let taken: (String) -> Bool = { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
        let ext = (original as NSString).pathExtension
        let name = pictureExtensions.contains(ext.lowercased()) ? pictureName(note: page.note.name, ext: ext, taken: taken)
                                                               : freeFileName(original, taken: taken)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try write(folder.appendingPathComponent(name))
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
        page.text.insertText("![[\(name)]]", replacementRange: page.text.selectedRange())
        return name
    }

    // MARK: Side panel

    @objc func toggleSide() {
        if sidePage != nil { closeSide() } else if let note = currentNote { openSide(note.name) } else { NSSound.beep() }
    }

    func openSide(_ name: String) {
        guard let note = vault.byName[name.lowercased()] else { NSSound.beep(); return }
        sidePage?.save()
        sidePage?.removeFromSuperview()
        let page = PageView(note: note, app: self, journal: false)
        page.side = true
        sidePage = page
        sideDoc.addSubview(page)
        page.loadReferences()
        if sideScroll.isHidden {
            sideScroll.isHidden = false
            split.adjustSubviews()
            split.layoutSubtreeIfNeeded()
            let place = { [weak self] in
                guard let self = self, !self.sideScroll.isHidden else { return }
                self.split.setPosition(max(self.split.bounds.width * 0.5, self.split.bounds.width - 440), ofDividerAt: 1)
                self.relayout()
            }
            place()
            DispatchQueue.main.async(execute: place)     // once more after the split has laid itself out
        }
        relayout()
        sideDoc.scroll(.zero)
    }

    @objc func closeSide() {
        sidePage?.save()
        sidePage?.removeFromSuperview()
        sidePage = nil
        sideScroll.isHidden = true
        split.adjustSubviews()
        relayout()
    }

    func layoutSide() {
        guard let page = sidePage, !sideScroll.isHidden else { return }
        let w = sideScroll.contentSize.width
        let column = max(200, min(Theme.column, w - 48))
        sideClose.frame = NSRect(x: 24, y: 12, width: sideClose.frame.width, height: 22)
        let h = page.layout(width: column)
        page.frame = NSRect(x: 24, y: 48, width: column, height: h)
        sideDoc.frame = NSRect(x: 0, y: 0, width: w, height: max(h + 120, sideScroll.contentSize.height))
    }
}

// MARK: - Month grid

/// One month, Monday first. Days that have a daily note carry a dot; clicking a day picks it.
final class MonthView: NSView {
    override var isFlipped: Bool { true }
    var hasNote: (String) -> Bool = { _ in false }
    var onPick: ((String) -> Void)?
    private var month: Date
    private var calendar = Calendar(identifier: .gregorian)
    private let cell = CGSize(width: 34, height: 30)
    private let left: CGFloat = 14
    private let top: CGFloat = 64

    override init(frame: NSRect) {
        calendar.firstWeekday = 2
        month = calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? Date()
        super.init(frame: frame)
        for (title, x, step) in [("‹", CGFloat(196), -1), ("›", CGFloat(226), 1)] {
            let b = NSButton(title: title, target: self, action: step < 0 ? #selector(previous) : #selector(next))
            b.isBordered = false
            b.font = NSFont.systemFont(ofSize: 18)
            b.frame = NSRect(x: x, y: 10, width: 26, height: 24)
            addSubview(b)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func previous() { shift(-1) }
    @objc private func next() { shift(1) }

    private func shift(_ by: Int) {
        month = calendar.date(byAdding: .month, value: by, to: month) ?? month
        needsDisplay = true
    }

    private func iso(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The date shown in each of the 42 cells; nil for cells outside this month.
    private var cells: [Date?] {
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        let lead = (calendar.component(.weekday, from: month) + 5) % 7      // Monday = 0
        return (0..<42).map { i in i >= lead && i < lead + count ? calendar.date(byAdding: .day, value: i - lead, to: month) : nil }
    }

    override func draw(_ dirtyRect: NSRect) {
        let title = DateFormatter()
        title.dateFormat = "MMMM yyyy"
        (title.string(from: month) as NSString).draw(at: NSPoint(x: left + 4, y: 12),
                                                     withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor])
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.tertiaryLabelColor]
        for (i, d) in ["M", "T", "W", "T", "F", "S", "S"].enumerated() {
            let size = (d as NSString).size(withAttributes: small)
            (d as NSString).draw(at: NSPoint(x: left + CGFloat(i) * cell.width + (cell.width - size.width) / 2, y: 44), withAttributes: small)
        }
        let today = iso(Date())
        for (i, date) in cells.enumerated() {
            guard let date = date else { continue }
            let day = iso(date)
            let box = NSRect(x: left + CGFloat(i % 7) * cell.width, y: top + CGFloat(i / 7) * cell.height, width: cell.width, height: cell.height)
            if day == today {
                Theme.link.withAlphaComponent(0.18).setFill()
                NSBezierPath(roundedRect: box.insetBy(dx: 3, dy: 2), xRadius: 6, yRadius: 6).fill()
            }
            let noted = hasNote(day)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: day == today ? .semibold : .regular),
                                                        .foregroundColor: noted || day == today ? NSColor.labelColor : NSColor.secondaryLabelColor]
            let text = String(calendar.component(.day, from: date)) as NSString
            let size = text.size(withAttributes: attrs)
            text.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.minY + 4), withAttributes: attrs)
            if noted {
                Theme.link.setFill()
                NSBezierPath(ovalIn: NSRect(x: box.midX - 2, y: box.maxY - 8, width: 4, height: 4)).fill()
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard p.y >= top, p.x >= left else { return }
        let i = Int((p.y - top) / cell.height) * 7 + Int((p.x - left) / cell.width)
        guard Int((p.x - left) / cell.width) < 7, cells.indices.contains(i), let date = cells[i] else { return }
        onPick?(iso(date))
    }
}
