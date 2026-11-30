import AppKit

// MARK: - Settings store

/// Everything the user can change. Kept in the app's own preferences (never in notes, never in
/// `.obsidian`). Look settings are shared by all vaults; folder settings are kept per vault.
final class Settings {
    static var shared = Settings(root: URL(fileURLWithPath: "/"))

    let root: URL
    private let defaults = UserDefaults.standard
    /// `--set key=value` on the command line: used for one run, never saved.
    private var overrides: [String: String] = [:]
    private(set) var obsidian = ObsidianConfig()
    /// Every folder of the vault, as paths relative to the vault root. Filled by the vault scan.
    var folders: [String] = []

    static let perVault: Set<String> = ["dailyOn", "dailyFolder", "dailyTemplate", "notesFolder", "templatesFolder", "attachmentsFolder",
                                        "supertagFolder", "hidden", "datePrefix", "blankProps", "linkDaily", "pinned", "lastNote",
                                        "launchNote"]
    static let fallback: [String: String] = [
        "font": "iA Writer Quattro S", "codeFont": "", "size": "15", "lineSpacing": "1.22", "width": "medium", "theme": "system",
        "accent": "", "background": "default", "guides": "normal", "livePreview": "1", "launch": "journal", "autosave": "0.6",
        "showProps": "1", "dailyOn": "1", "datePrefix": "1", "blankProps": "Date, Category, Related", "linkDaily": "1",
    ]

    init(root: URL) {
        self.root = root
        let args = CommandLine.arguments
        for (i, a) in args.enumerated() where a == "--set" && i + 1 < args.count {
            let parts = args[i + 1].split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { overrides[parts[0]] = parts[1] }
        }
        reloadObsidian()
    }

    func reloadObsidian() { obsidian = ObsidianConfig(root: root) }

    private func storeKey(_ key: String) -> String {
        Settings.perVault.contains(key) || key.hasPrefix("tfolder:") ? "set:" + root.path + ":" + key : "set:" + key
    }

    /// The saved value, or nil when the user never set it.
    func saved(_ key: String) -> String? { overrides[key] ?? defaults.string(forKey: storeKey(key)) }

    func get(_ key: String) -> String { saved(key) ?? Settings.fallback[key] ?? "" }

    func set(_ key: String, _ value: String?) {
        overrides[key] = nil
        if let v = value { defaults.set(v, forKey: storeKey(key)) } else { defaults.removeObject(forKey: storeKey(key)) }
    }

    func isOn(_ key: String) -> Bool { get(key) == "1" }

    // MARK: Folders

    enum Source: String { case user = "Set here", obsidian = "From Obsidian", guess = "Found by name", none = "Not set" }

    private func exists(_ rel: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(rel).path, isDirectory: &isDir) && isDir.boolValue
    }

    private func clean(_ path: String) -> String { path.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }

    /// Where a kind of note lives: the user's choice, else Obsidian's own setting, else a folder found by its name.
    func folder(_ key: String) -> (path: String?, source: Source) {
        if let s = saved(key), !s.isEmpty { return (clean(s), .user) }
        func named(_ test: (String) -> Bool) -> String? { folders.first { test(($0.components(separatedBy: "/").last ?? "").lowercased()) } }
        switch key {
        case "dailyFolder":
            if let f = obsidian.dailyFolder, exists(f) { return (f, .obsidian) }
            if let f = folders.first(where: { !$0.contains("/") && ($0.lowercased().contains("daily notes") || ["daily", "journal", "journals"].contains($0.lowercased())) }) {
                return (f, .guess)
            }
        case "notesFolder":
            if let f = obsidian.newNotesFolder, exists(f) { return (f, .obsidian) }
            if let f = folders.first(where: { !$0.contains("/") && $0.lowercased().hasSuffix("notes")
                && !$0.lowercased().contains("daily") && !$0.lowercased().contains("meeting") }) { return (f, .guess) }
        case "templatesFolder":
            if let f = obsidian.templatesFolder, exists(f) { return (f, .obsidian) }
            if let f = named({ $0 == "templates" }) { return (f, .guess) }
        case "attachmentsFolder":
            if let f = obsidian.attachmentsFolder { return (f, .obsidian) }      // Obsidian creates it on first use, and so do we
        case "supertagFolder":
            if let f = named({ $0 == "supertags" }) { return (f, .guess) }
        default: break
        }
        return (nil, .none)
    }

    var dailyFolder: String? { isOn("dailyOn") ? folder("dailyFolder").path : nil }

    /// The daily template as a path inside the vault, with where it came from.
    var dailyTemplate: (path: String?, source: Source) {
        func file(_ p: String) -> String? {
            let rel = clean(p.hasSuffix(".md") ? p : p + ".md")
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(rel).path) ? rel : nil
        }
        if let s = saved("dailyTemplate"), !s.isEmpty, let f = file(s) { return (f, .user) }
        if let t = obsidian.dailyTemplate, let f = file(t) { return (f, .obsidian) }
        return (nil, .none)
    }

    var hidden: (paths: [String], source: Source) {
        if let s = saved("hidden") { return (s.components(separatedBy: "\n").map(clean).filter { !$0.isEmpty }, .user) }
        return obsidian.ignored.isEmpty ? ([], .none) : (obsidian.ignored, .obsidian)
    }

    func isHidden(_ rel: String) -> Bool { hidden.paths.contains { rel == $0 || rel.hasPrefix($0 + "/") } }

    /// Which folder a note made from this template is filed into, as a path inside the vault ("" is the vault root).
    func folder(forTemplate name: String?) -> (path: String, source: Source) {
        if let name = name {
            if let s = saved("tfolder:" + name) { return (clean(s), .user) }
            if let g = guessTemplateFolder(template: name, folders: folders) { return (g, .guess) }
        }
        let notes = folder("notesFolder")
        return (notes.path ?? "", notes.source)
    }

    var pinned: [String] {
        get { get("pinned").components(separatedBy: "\n").filter { !$0.isEmpty } }
        set { set("pinned", newValue.isEmpty ? nil : newValue.joined(separator: "\n")) }
    }

    /// Carries the vault path and collapsed blocks over from the app's earlier name, once.
    static func migrateFromOutliner() {
        let d = UserDefaults.standard
        guard d.string(forKey: "vault") == nil, !d.bool(forKey: "migratedFromOutliner"),
              let old = d.persistentDomain(forName: "local.outliner") else { return }
        for (key, value) in old where key == "vault" || key.hasPrefix("folds:") { d.set(value, forKey: key) }
        d.set(true, forKey: "migratedFromOutliner")
    }
}

/// What Obsidian itself is set up to do in this vault. Read only; nothing is ever written back.
struct ObsidianConfig {
    var dailyFolder: String?
    var dailyTemplate: String?
    var dailyFormat: String?
    var templatesFolder: String?
    var attachmentsFolder: String?
    var newNotesFolder: String?
    var ignored: [String] = []

    init() {}

    init(root: URL) {
        func json(_ rel: String) -> [String: Any]? {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(rel)) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        func path(_ v: Any?) -> String? {
            guard let s = (v as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), !s.isEmpty, s != "." else { return nil }
            return s.hasPrefix("./") ? nil : s      // "./x" means "next to the note", which is not one folder
        }
        if let daily = json(".obsidian/daily-notes.json") {
            dailyFolder = path(daily["folder"])
            dailyTemplate = path(daily["template"])
            dailyFormat = (daily["format"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        templatesFolder = path(json(".obsidian/plugins/templater-obsidian/data.json")?["templates_folder"])
            ?? path(json(".obsidian/templates.json")?["folder"])
        if let app = json(".obsidian/app.json") {
            attachmentsFolder = path(app["attachmentFolderPath"])
            if (app["newFileLocation"] as? String) == "folder" { newNotesFolder = path(app["newFileFolderPath"]) }
            ignored = ((app["userIgnoreFilters"] as? [String]) ?? [])
                .filter { !($0.count >= 3 && $0.hasPrefix("/") && $0.hasSuffix("/") && $0.dropFirst().dropLast().contains(where: { "\\^$*+?[(|".contains($0) })) }   // skip /regex/ filters
                .compactMap { path($0) }
        }
    }
}

// MARK: - Settings window

private final class Act: NSObject {
    let run: (Any?) -> Void
    init(_ run: @escaping (Any?) -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run(sender) }
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
    weak var app: AppController?
    let window: NSWindow
    private let tabs = NSTabView()
    private var acts: [Act] = []
    private var s: Settings { Settings.shared }

    init(app: AppController) {
        self.app = app
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 600, height: 420)
        tabs.frame = window.contentView!.bounds.insetBy(dx: 12, dy: 12)
        tabs.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(tabs)
        rebuild()
        window.center()
    }

    func show(tab: Int? = nil) {
        if let t = tab, t >= 0, t < tabs.numberOfTabViewItems { tabs.selectTabViewItem(at: t) }
        window.makeKeyAndOrderFront(nil)
    }

    /// Draws every tab again from the saved values, keeping the tab that was open.
    func rebuild() {
        let selected = tabs.selectedTabViewItem.map { tabs.indexOfTabViewItem($0) } ?? 0
        acts = []
        tabs.tabViewItems.forEach { tabs.removeTabViewItem($0) }
        for (title, rows) in [("General", general()), ("Appearance", appearance()), ("Folders", folders()), ("New notes", newNotes())] {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            item.view = page(rows)
            tabs.addTabViewItem(item)
        }
        if selected < tabs.numberOfTabViewItems { tabs.selectTabViewItem(at: selected) }
    }

    // MARK: Building blocks

    private enum Row {
        case header(String)
        case field(String, String?, [NSView])       // label, small hint under it, controls
        case note(String)
    }

    private func page(_ rows: [Row]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 22, bottom: 22, right: 22)
        for row in rows {
            switch row {
            case .header(let title):
                let l = NSTextField(labelWithString: title.uppercased())
                l.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
                l.textColor = .secondaryLabelColor
                stack.addArrangedSubview(l)
                stack.setCustomSpacing(6, after: l)
                if stack.arrangedSubviews.count > 1 { stack.setCustomSpacing(20, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2]) }
            case .field(let title, let hint, let controls):
                let label = NSTextField(labelWithString: title)
                label.font = NSFont.systemFont(ofSize: 13)
                let left = NSStackView(views: [label])
                left.orientation = .vertical
                left.alignment = .leading
                left.spacing = 1
                if let h = hint {
                    let small = NSTextField(labelWithString: h)
                    small.font = NSFont.systemFont(ofSize: 11)
                    small.textColor = .secondaryLabelColor
                    left.addArrangedSubview(small)
                }
                left.widthAnchor.constraint(equalToConstant: 250).isActive = true
                let right = NSStackView(views: controls)
                right.orientation = .horizontal
                right.spacing = 8
                let line = NSStackView(views: [left, right])
                line.orientation = .horizontal
                line.alignment = .centerY
                line.spacing = 10
                stack.addArrangedSubview(line)
            case .note(let text):
                let l = NSTextField(wrappingLabelWithString: text)
                l.font = NSFont.systemFont(ofSize: 11.5)
                l.textColor = .secondaryLabelColor
                l.preferredMaxLayoutWidth = 620
                stack.addArrangedSubview(l)
            }
        }
        let doc = FlippedView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        doc.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor), stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor), stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        return scroll
    }

    private func act(_ run: @escaping (Any?) -> Void) -> Act {
        let a = Act(run)
        acts.append(a)
        return a
    }

    /// Saves a look setting and redraws the open note with it.
    private func look(_ key: String, _ value: String?) {
        s.set(key, value)
        app?.settingsChanged(rescan: false)
    }

    /// Saves a folder setting, reads the vault again and redraws this window.
    private func structure(_ key: String, _ value: String?) {
        s.set(key, value)
        app?.settingsChanged(rescan: true)
        rebuild()
    }

    private func popup(_ titles: [String], values: [String], current: String, width: CGFloat = 220, _ changed: @escaping (String) -> Void) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.addItems(withTitles: titles)
        if let i = values.firstIndex(of: current) { p.selectItem(at: i) }
        let a = act { sender in
            guard let b = sender as? NSPopUpButton, values.indices.contains(b.indexOfSelectedItem) else { return }
            changed(values[b.indexOfSelectedItem])
        }
        p.target = a
        p.action = #selector(Act.fire(_:))
        p.widthAnchor.constraint(equalToConstant: width).isActive = true
        return p
    }

    private func segments(_ titles: [String], values: [String], current: String, _ changed: @escaping (String) -> Void) -> NSSegmentedControl {
        let a = act { sender in
            guard let c = sender as? NSSegmentedControl, values.indices.contains(c.selectedSegment) else { return }
            changed(values[c.selectedSegment])
        }
        let c = NSSegmentedControl(labels: titles, trackingMode: .selectOne, target: a, action: #selector(Act.fire(_:)))
        c.selectedSegment = values.firstIndex(of: current) ?? -1
        return c
    }

    private func toggle(_ key: String, structural: Bool) -> NSSwitch {
        let sw = NSSwitch()
        sw.state = s.isOn(key) ? .on : .off
        let a = act { [weak self] sender in
            let on = (sender as? NSSwitch)?.state == .on
            if structural { self?.structure(key, on ? "1" : "0") } else { self?.look(key, on ? "1" : "0") }
        }
        sw.target = a
        sw.action = #selector(Act.fire(_:))
        return sw
    }

    private func button(_ title: String, _ run: @escaping () -> Void) -> NSButton {
        let a = act { _ in run() }
        let b = NSButton(title: title, target: a, action: #selector(Act.fire(_:)))
        b.bezelStyle = .rounded
        return b
    }

    private func tag(_ text: String, good: Bool) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: 11)
        l.textColor = good ? .systemGreen : .secondaryLabelColor
        return l
    }

    private func pathLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: 12)
        l.lineBreakMode = .byTruncatingMiddle
        l.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        return l
    }

    /// A row for one folder: where the value came from, the folder, and buttons to choose or go back to automatic.
    private func folderRow(_ title: String, hint: String?, key: String, unset: String) -> Row {
        let found = s.folder(key)
        var controls: [NSView] = []
        if found.source != .user && found.source != .none { controls.append(tag(found.source.rawValue, good: found.source == .obsidian)) }
        controls.append(found.path.map { pathLabel($0.isEmpty ? "Vault root" : $0) } ?? tag(unset, good: false))
        controls.append(button("Choose…") { [weak self] in
            guard let self = self, let rel = self.pickFolder() else { return }
            self.structure(key, rel)
        })
        if found.source == .user { controls.append(button("Reset") { [weak self] in self?.structure(key, nil) }) }
        return .field(title, hint, controls)
    }

    /// Asks for a folder inside the vault and returns it as a path relative to the vault root.
    private func pickFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = s.root
        panel.message = "Choose a folder inside your vault"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return relative(url)
    }

    private func relative(_ url: URL) -> String? {
        let base = s.root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path == base || path.hasPrefix(base + "/") else {
            let alert = NSAlert()
            alert.messageText = "That is outside your vault"
            alert.informativeText = "Pick a folder or file inside \(s.root.lastPathComponent)."
            alert.runModal()
            return nil
        }
        return String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: Tabs

    private func general() -> [Row] {
        let noteNames = (app?.vault.notes.map { $0.name } ?? []).sorted()
        let chosen = s.get("launchNote")
        var rows: [Row] = [
            .header("When the app opens"),
            .field("Show", nil, [popup(["Journal", "The note I had open last", "A note I choose"], values: ["journal", "last", "note"],
                                       current: s.get("launch")) { [weak self] v in self?.s.set("launch", v); self?.rebuild() }]),
        ]
        if s.get("launch") == "note" {
            rows.append(.field("Note", nil, [popup(noteNames.isEmpty ? ["No notes"] : noteNames, values: noteNames, current: chosen, width: 300) { [weak self] v in
                self?.s.set("launchNote", v)
            }]))
        }
        rows += [
            .header("Saving"),
            .field("Save after I stop typing", nil, [popup(["Straight away (0.3 s)", "Quickly (0.6 s)", "After 1 second", "After 2 seconds"],
                                                           values: ["0.3", "0.6", "1", "2"], current: s.get("autosave")) { [weak self] v in self?.s.set("autosave", v) }]),
            .header("Vault"),
            .field("Vault folder", nil, [pathLabel(s.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")),
                                         button("Change…") { [weak self] in self?.changeVault() }]),
            .note("These settings are stored by the app. Nothing here is written into your notes or into Obsidian's own settings."),
        ]
        return rows
    }

    private func changeVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder that holds your notes"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: "vault")
        let alert = NSAlert()
        alert.messageText = "Vault changed"
        alert.informativeText = "Quit and open the app again to use \(url.lastPathComponent)."
        alert.runModal()
    }

    private func appearance() -> [Row] {
        let fm = NSFontManager.shared
        let all = fm.availableFontFamilies.filter { !$0.hasPrefix(".") }
        let favourites = ["iA Writer Quattro S", "Bear Sans UI", "Avenir Next", "Helvetica Neue", "Charter", "Georgia", "New York"].filter { all.contains($0) }
        let families = ["System"] + favourites + all.filter { !favourites.contains($0) }
        let monos = ["SF Mono", "Menlo", "Monaco", "JetBrains Mono", "Fira Code", "iA Writer Mono S", "Courier New"].filter { all.contains($0) }
        let size = Int(Theme.size)
        let sizeLabel = NSTextField(labelWithString: "\(size) pt")
        let stepper = NSStepper()
        stepper.minValue = 11
        stepper.maxValue = 28
        stepper.integerValue = size
        let stepAct = act { [weak self] sender in
            guard let st = sender as? NSStepper else { return }
            sizeLabel.stringValue = "\(st.integerValue) pt"
            self?.look("size", String(st.integerValue))
        }
        stepper.target = stepAct
        stepper.action = #selector(Act.fire(_:))
        let spacing = NSSlider(value: Double(Theme.lineHeight), minValue: 1.0, maxValue: 1.8, target: nil, action: nil)
        spacing.isContinuous = false
        let spaceAct = act { [weak self] sender in
            guard let sl = sender as? NSSlider else { return }
            self?.look("lineSpacing", String(format: "%.2f", sl.doubleValue))
        }
        spacing.target = spaceAct
        spacing.action = #selector(Act.fire(_:))
        spacing.widthAnchor.constraint(equalToConstant: 180).isActive = true

        func swatches(_ key: String, presets: [(String, String, NSColor)], fallbackWell: NSColor) -> [NSView] {
            let current = s.get(key)
            var views: [NSView] = presets.map { name, value, color in
                let b = SwatchButton(color: color, selected: current == value)
                b.toolTip = name
                let a = act { [weak self] _ in self?.look(key, value.isEmpty ? nil : value); self?.rebuild() }
                b.target = a
                b.action = #selector(Act.fire(_:))
                return b
            }
            let well = NSColorWell()
            well.color = Theme.color(hex: current) ?? fallbackWell
            well.toolTip = "Custom colour"
            let a = act { [weak self] sender in
                guard let w = sender as? NSColorWell else { return }
                self?.look(key, Theme.hex(w.color))
            }
            well.target = a
            well.action = #selector(Act.fire(_:))
            well.widthAnchor.constraint(equalToConstant: 40).isActive = true
            well.heightAnchor.constraint(equalToConstant: 24).isActive = true
            views.append(well)
            return views
        }
        func c(_ hex: String) -> NSColor { Theme.color(hex: hex) ?? .gray }
        return [
            .header("Text"),
            .field("Font", nil, [popup(families, values: families, current: s.get("font")) { [weak self] v in self?.look("font", v) }]),
            .field("Code font", nil, [popup(["System mono"] + monos, values: [""] + monos, current: s.get("codeFont")) { [weak self] v in self?.look("codeFont", v) }]),
            .field("Size", "Also ⌘+ and ⌘−", [sizeLabel, stepper]),
            .field("Line spacing", nil, [spacing]),
            .field("Text width", "How wide the column is", [segments(["Narrow", "Medium", "Wide", "Full"], values: ["narrow", "medium", "wide", "full"],
                                                                     current: s.get("width")) { [weak self] v in self?.look("width", v) }]),
            .field("Hide markdown symbols", "They show on the line you are editing", [toggle("livePreview", structural: false)]),
            .header("Colours"),
            .field("Theme", nil, [segments(["Light", "Dark", "Match the Mac"], values: ["light", "dark", "system"], current: s.get("theme")) { [weak self] v in
                self?.look("theme", v)
            }]),
            .field("Accent", "Links, tags, highlights", swatches("accent", presets: [
                ("Default", "", Theme.defaultLink), ("Blue", "#2f6fde", c("2f6fde")), ("Red", "#d1453b", c("d1453b")),
                ("Orange", "#d98a1c", c("d98a1c")), ("Green", "#2a8a4a", c("2a8a4a")), ("Purple", "#7a52c7", c("7a52c7"))], fallbackWell: Theme.defaultLink)),
            .field("Background", nil, swatches("background", presets: [
                ("Default", "default", .textBackgroundColor), ("Warm", "warm", c("faf6ee")), ("Grey", "grey", c("f1f1f1"))], fallbackWell: .textBackgroundColor)),
            .field("Bullets and guide lines", nil, [segments(["Faint", "Normal", "Strong"], values: ["faint", "normal", "strong"], current: s.get("guides")) { [weak self] v in
                self?.look("guides", v)
            }]),
            .note("Changes apply straight away to the note behind this window."),
        ]
    }

    private func folders() -> [Row] {
        var rows: [Row] = [
            .header("Daily notes"),
            .field("Use daily notes", "Turns the Journal, Today and the calendar on", [toggle("dailyOn", structural: true)]),
        ]
        if s.isOn("dailyOn") {
            rows.append(folderRow("Folder", hint: nil, key: "dailyFolder", unset: "Not set: the Journal stays hidden"))
            let template = s.dailyTemplate
            var controls: [NSView] = []
            if template.source == .obsidian { controls.append(tag("From Obsidian", good: true)) }
            controls.append(template.path.map { pathLabel(($0 as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "")) }
                            ?? tag("None: new days start empty", good: false))
            controls.append(button("Choose…") { [weak self] in
                guard let self = self else { return }
                let panel = NSOpenPanel()
                panel.directoryURL = self.s.root
                panel.allowedFileTypes = ["md"]
                guard panel.runModal() == .OK, let url = panel.url, let rel = self.relative(url) else { return }
                self.structure("dailyTemplate", rel)
            })
            if template.source == .user { controls.append(button("Reset") { [weak self] in self?.structure("dailyTemplate", nil) }) }
            rows.append(.field("Template", nil, controls))
            let format = s.obsidian.dailyFormat ?? "YYYY-MM-DD"
            rows.append(.field("File name", nil, [tag(format == "YYYY-MM-DD" ? "2026-11-30 (year-month-day)"
                                                      : "Obsidian uses “\(format)”. This app only reads days named like 2026-11-30.", good: false)]))
        }
        rows += [
            .header("Other folders"),
            folderRow("New notes go to", hint: nil, key: "notesFolder", unset: "Vault root"),
            folderRow("Templates", hint: "Offered when you make a note", key: "templatesFolder", unset: "Not set: no template menu"),
            folderRow("Attachments", hint: "Files added with Attach", key: "attachmentsFolder", unset: "Not set: Attach is off"),
            folderRow("New supertag definitions", hint: "Definitions are read from anywhere", key: "supertagFolder", unset: "A “Supertags” folder in the vault root"),
        ]
        let hidden = s.hidden
        let field = NSTextField(string: hidden.paths.joined(separator: ", "))
        field.placeholderString = "Folder paths, separated by commas"
        field.widthAnchor.constraint(equalToConstant: 250).isActive = true
        let hideAct = act { [weak self] sender in
            guard let f = sender as? NSTextField else { return }
            let list = f.stringValue.components(separatedBy: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }.filter { !$0.isEmpty }
            self?.structure("hidden", list.joined(separator: "\n"))
        }
        field.target = hideAct
        field.action = #selector(Act.fire(_:))
        var hideControls: [NSView] = []
        if hidden.source == .obsidian { hideControls.append(tag("From Obsidian", good: true)) }
        hideControls.append(field)
        if hidden.source == .user { hideControls.append(button("Reset") { [weak self] in self?.structure("hidden", nil) }) }
        rows.append(.field("Hidden folders", "Left out of the sidebar and search", hideControls))

        let templates = (app?.vault.templates ?? []).sorted { $0.name < $1.name }
        if !templates.isEmpty {
            rows.append(.header("Where each template files its notes"))
            let all = s.folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for t in templates {
                let now = s.folder(forTemplate: t.name)
                let isDefault = s.saved("tfolder:" + t.name) == nil && now.source != .guess
                let titles = ["New notes folder"] + all
                let values = ["\u{0}default"] + all
                var controls: [NSView] = []
                if s.saved("tfolder:" + t.name) == nil && now.source == .guess { controls.append(tag("Found by name", good: false)) }
                controls.append(popup(titles, values: values, current: isDefault ? "\u{0}default" : now.path, width: 260) { [weak self] v in
                    self?.structure("tfolder:" + t.name, v == "\u{0}default" ? nil : v)
                })
                rows.append(.field(t.name, nil, controls))
            }
        }
        rows.append(.note("“From Obsidian” means the app read it from the vault's own settings. “Found by name” is a guess you can change. "
                          + "A folder that is not set switches off the feature that needs it."))
        return rows
    }

    private func newNotes() -> [Row] {
        let props = NSTextField(string: s.get("blankProps"))
        props.placeholderString = "None"
        props.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let a = act { [weak self] sender in
            guard let f = sender as? NSTextField else { return }
            self?.s.set("blankProps", f.stringValue)
        }
        props.target = a
        props.action = #selector(Act.fire(_:))
        return [
            .header("Name"),
            .field("Start the name with today's date", "2026-11-30 My note", [toggle("datePrefix", structural: false)]),
            .header("A blank note"),
            .field("Properties it starts with", "Commas between them, Return to save", [props]),
            .header("Daily note"),
            .field("Link each new note from today", "Under its “Todays notes” heading", [toggle("linkDaily", structural: false)]),
            .note("Notes made from a template are an exact copy of the template. Only {{title}}, {{date}} and {{time}} are filled in."),
        ]
    }
}

/// A round colour button for the accent and background rows.
final class SwatchButton: NSButton {
    private let color: NSColor
    private let selected: Bool

    init(color: NSColor, selected: Bool) {
        self.color = color
        self.selected = selected
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        title = ""
        isBordered = false
        widthAnchor.constraint(equalToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        color.setFill()
        circle.fill()
        NSColor.separatorColor.setStroke()
        circle.stroke()
        if selected {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            NSColor.labelColor.setStroke()
            ring.stroke()
        }
    }
}
