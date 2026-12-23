import AppKit
import ApplicationServices

// Reads the front window as a short text list through macOS accessibility, so the model needs no picture.
// The idea (a compact, numbered element list with stable ids, and pictures only on demand) comes from the
// open source projects Tandem and Glidepath (both MIT). This is Tayyar's own code.

/// One thing on the screen.
struct El {
    let id: Int
    let ax: AXUIElement
    let role: String          // short name: button, link, field, text, ...
    let label: String
    let value: String
    let frame: CGRect         // global top-left points
    let state: [String]       // focused, disabled, selected, on, off
    let secure: Bool
    let interactive: Bool

    var centre: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    var line: String {
        var s = "e\(id) \(role)"
        if !label.isEmpty { s += " \"\(label)\"" }
        if !value.isEmpty { s += " = \"\(value)\"" }
        for t in state { s += " " + t }
        if interactive { s += " @\(Int(frame.midX)),\(Int(frame.midY))" }
        return s
    }
}

struct Win {
    let id: Int
    let ax: AXUIElement
    let pid: pid_t
    let app: String
    let title: String
    let front: Bool
}

struct Snapshot {
    var app = "", bundle = "", title = "", url = ""
    var pid: pid_t = 0
    var windowFrame = CGRect.zero
    var windows: [Win] = []
    var els: [El] = []
    var below = 0                 // things in the window that are scrolled out of view
    var truncated = false
    var loading = false
    var ms = 0
    var at = Date()
    var raw: String?              // tests: a ready listing

    var meaningful: Int { els.filter { !$0.label.isEmpty || !$0.value.isEmpty }.count }

    var header: String {
        var s = "app \(app) | window \"\(title)\""
        if !url.isEmpty { s += " | url \(url)" }
        if loading { s += " | still loading" }
        if windows.count > 1 {
            s += "\nwindows: " + windows.prefix(14).map { "w\($0.id) \($0.app)" + ($0.title.isEmpty ? "" : " \"\($0.title.prefix(50))\"") + ($0.front ? "*" : "") }.joined(separator: ", ")
        }
        return s
    }

    var footer: String {
        var s = ""
        if below > 0 { s += "\n(\(below) more things are out of view; scroll or use find)" }
        if truncated { s += "\n(the list is cut; use find for anything that is missing)" }
        return s
    }

    var listing: String { raw ?? ScreenReader.neutral(whole) }
    private var whole: String { header + "\n" + els.map(\.line).joined(separator: "\n") + footer }

    /// Keeps the listing short: first long texts get shorter, then plain texts in the middle go. Things to press always stay.
    mutating func fit(_ limit: Int = 9000) {
        func size() -> Int { els.reduce(0) { $0 + $1.line.count + 1 } }
        for cut in [110, 60] where size() > limit {
            els = els.map { e in
                guard !e.interactive, e.label.count > cut else { return e }
                return El(id: e.id, ax: e.ax, role: e.role, label: String(e.label.prefix(cut)) + "…", value: e.value, frame: e.frame, state: e.state, secure: e.secure, interactive: false)
            }
            truncated = true
        }
        // A browser with many tabs: the open tab and its neighbours are enough; find reaches the others.
        let tabs = els.indices.filter { els[$0].role == "tab" }
        if tabs.count > 24 {
            let at = tabs.firstIndex { els[$0].state.contains("selected") } ?? 0
            let keep = Set(tabs[max(0, min(at - 12, tabs.count - 24))..<min(tabs.count, max(24, at + 12))])
            let cut = Set(tabs).subtracting(keep)
            els = els.enumerated().filter { !cut.contains($0.offset) }.map(\.element); truncated = true
        }
        for cut in [80, 48] where size() > limit * 3 / 2 {
            els = els.map { e in
                guard e.interactive, e.label.count > cut else { return e }
                return El(id: e.id, ax: e.ax, role: e.role, label: String(e.label.prefix(cut)) + "…", value: e.value, frame: e.frame, state: e.state, secure: e.secure, interactive: true)
            }
            truncated = true
        }
        var over = size() - limit
        guard over > 0 else { return }
        // Plain text nearest to the middle of the list goes first: the ends hold titles and the newest lines.
        let mid = els.count / 2
        var drop = Set<Int>()
        for i in els.indices.sorted(by: { abs($0 - mid) < abs($1 - mid) }) where !els[i].interactive && over > 0 { drop.insert(i); over -= els[i].line.count + 1 }
        els = els.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }

    /// A value that changes when the visible screen changes.
    var signature: Int {
        var h = Hasher()
        h.combine(app); h.combine(title); h.combine(url)
        for e in els { h.combine(e.line) }
        return h.finalize()
    }

    /// Only what changed since `old`, when the window is the same and most of it stayed. Else the full listing.
    func update(since old: Snapshot?) -> String {
        guard let old, old.pid == pid, old.app == app else { return listing }
        let was = Dictionary(old.els.map { ($0.id, $0.line) }, uniquingKeysWith: { a, _ in a })
        let now = Set(els.map(\.id))
        let changed = els.filter { was[$0.id] != $0.line }
        let gone = old.els.filter { !now.contains($0.id) }.map { "e\($0.id)" }
        if changed.isEmpty && gone.isEmpty { return ScreenReader.neutral(header) + "\n(nothing changed in this window)" }
        guard changed.count * 2 < els.count else { return listing }
        var s = header + "\nchanged or new (all other lines are as before):\n" + changed.map(\.line).joined(separator: "\n")
        if !gone.isEmpty { s += "\ngone: " + (gone.count > 60 ? "\(gone.count) lines" : gone.joined(separator: " ")) }
        return ScreenReader.neutral(s + footer)
    }
}

/// An AXUIElement as a dictionary key. CFEqual means: the same thing on the screen.
struct AXKey: Hashable {
    let el: AXUIElement
    static func == (a: AXKey, b: AXKey) -> Bool { CFEqual(a.el, b.el) }
    func hash(into h: inout Hasher) { h.combine(CFHash(el)) }
}

/// All calls run on one queue: accessibility calls block, so they stay off the main thread.
final class ScreenReader {
    let queue = DispatchQueue(label: "ai.suheil.tayyar.ax", qos: .userInteractive)
    private var ids: [AXKey: Int] = [:]
    private var nextID = 1
    private var winIDs: [AXKey: Int] = [:]
    private var nextWin = 1
    private var awake: Set<pid_t> = []

    static let names: [CFString] = [
        kAXRoleAttribute as CFString, kAXSubroleAttribute as CFString, kAXTitleAttribute as CFString,
        kAXDescriptionAttribute as CFString, kAXValueAttribute as CFString, kAXPlaceholderValueAttribute as CFString,
        kAXEnabledAttribute as CFString, kAXFocusedAttribute as CFString, kAXSelectedAttribute as CFString,
        kAXPositionAttribute as CFString, kAXSizeAttribute as CFString, kAXChildrenAttribute as CFString,
        kAXHelpAttribute as CFString,
    ]

    /// Attributes of one element, read in one call.
    struct Node {
        var role = "", subrole = "", title = "", desc = "", placeholder = "", help = ""
        var value: Any?
        var enabled = true, focused = false, selected = false
        var frame = CGRect.null
        var kids: [AXUIElement] = []
        var valueText: String {
            if let s = value as? String { return s }
            if let n = value as? NSNumber { return n.stringValue }
            return ""
        }
    }

    static func node(_ el: AXUIElement) -> Node? {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(), &out) == .success,
              let v = out as? [Any], v.count == names.count else { return nil }
        var n = Node()
        n.role = v[0] as? String ?? ""; n.subrole = v[1] as? String ?? ""
        n.title = v[2] as? String ?? ""; n.desc = v[3] as? String ?? ""
        // A password field's value never leaves this function.
        if n.subrole != "AXSecureTextField", !isAXError(v[4]) { n.value = v[4] }
        n.placeholder = v[5] as? String ?? ""
        n.enabled = v[6] as? Bool ?? true; n.focused = v[7] as? Bool ?? false; n.selected = v[8] as? Bool ?? false
        var p = CGPoint.zero, s = CGSize.zero
        if let pv = axValue(v[9]), let sv = axValue(v[10]), AXValueGetValue(pv, .cgPoint, &p), AXValueGetValue(sv, .cgSize, &s) {
            n.frame = CGRect(origin: p, size: s)
        }
        n.kids = v[11] as? [AXUIElement] ?? []
        n.help = v[12] as? String ?? ""
        return n
    }

    static func axValue(_ a: Any) -> AXValue? {
        let c = a as CFTypeRef
        return CFGetTypeID(c) == AXValueGetTypeID() ? (c as! AXValue) : nil
    }
    static func isAXError(_ a: Any) -> Bool { axValue(a).map { AXValueGetType($0) == .axError } ?? false }

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var r: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &r) == .success ? r : nil
    }
    static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let r = attr(el, name), CFGetTypeID(r) == AXUIElementGetTypeID() else { return nil }
        return (r as! AXUIElement)
    }
    static func text(_ el: AXUIElement, _ name: String) -> String { attr(el, name) as? String ?? "" }

    // MARK: web and Electron apps

    static func isChromium(_ app: NSRunningApplication) -> Bool {
        let b = app.bundleIdentifier ?? ""
        return ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser", "org.chromium", "com.vivaldi", "com.operasoftware", "com.openai.atlas"]
            .contains { b.hasPrefix($0) }
    }
    static func isElectron(_ app: NSRunningApplication) -> Bool {
        guard let u = app.bundleURL else { return false }
        return FileManager.default.fileExists(atPath: u.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
    }

    /// Browsers and Electron apps build their element list only when an assistive app asks. Ask once per app.
    func wake(_ app: NSRunningApplication) {
        queue.async { [self] in
            guard AXIsProcessTrusted(), !awake.contains(app.processIdentifier) else { return }
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.5)
            if ScreenReader.isElectron(app) {
                AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                awake.insert(app.processIdentifier)
            } else if ScreenReader.isChromium(app) {
                AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                awake.insert(app.processIdentifier)
            }
        }
    }

    /// Some browsers animate or refuse window moves while this flag is on. Turn it off for a moment.
    func withoutEnhancedUI<T>(_ pid: pid_t, _ work: () -> T) -> T {
        let el = AXUIElementCreateApplication(pid)
        let on = (ScreenReader.attr(el, "AXEnhancedUserInterface") as? Bool) ?? false
        if on { AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        defer { if on { AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) } }
        return work()
    }

    // MARK: snapshot

    func snapshot(budget: Double = 0.35, cap: Int = 650, of app: NSRunningApplication? = nil) async -> Snapshot {
        let front = await MainActor.run { app ?? NSWorkspace.shared.frontmostApplication }
        let regular = await MainActor.run { NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden } }
        return await withCheckedContinuation { c in
            queue.async { c.resume(returning: self.read(front, regular, budget: budget, cap: cap)) }
        }
    }

    func id(for el: AXUIElement) -> Int {
        let k = AXKey(el: el)
        if let i = ids[k] { return i }
        let i = nextID; nextID += 1; ids[k] = i
        return i
    }

    /// New conversation: small ids again.
    func reset() { queue.async { self.ids = [:]; self.nextID = 1; self.winIDs = [:]; self.nextWin = 1 } }

    static let interactiveRoles: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXTextField": "field", "AXTextArea": "textarea", "AXComboBox": "combo",
        "AXSearchField": "field", "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXPopUpButton": "popup", "AXMenuButton": "menubutton",
        "AXMenuItem": "menuitem", "AXSlider": "slider", "AXIncrementor": "stepper", "AXDisclosureTriangle": "disclosure",
        "AXSwitch": "switch", "AXDockItem": "dockitem", "AXColorWell": "colorwell", "AXDateField": "field",
    ]
    static let rowRoles: Set<String> = ["AXRow", "AXCell", "AXOutlineRow"]
    static let listRoles: Set<String> = ["AXTable", "AXOutline", "AXList", "AXBrowser", "AXContentList"]

    /// Text from apps and pages gets round brackets. Square ones belong only to the app's own [screen] and [text] marks,
    /// so no text on the screen can open or close them, however it is split or hidden.
    static func neutral(_ s: String) -> String {
        var v = String.UnicodeScalarView()
        for c in s.unicodeScalars { v.append(c == "[" ? "(" : c == "]" ? ")" : c) }
        return String(v)
    }

    static func clean(_ s: String, _ max: Int) -> String {
        var t = String(String.UnicodeScalarView(s.unicodeScalars.prefix(4000))).components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\u{200e}", with: "").replacingOccurrences(of: "\u{200f}", with: "").replacingOccurrences(of: "\u{fffc}", with: "")
        while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
        t = neutral(t).trimmingCharacters(in: .whitespaces)       // last, on the text as the model sees it
        return t.count > max ? String(t.prefix(max)) + "…" : t
    }

    /// The text under an element, for a button or a row with no label of its own.
    static func innerText(_ n: Node, limit: Int = 160, depth: Int = 0, budget: inout Int) -> String {
        guard depth < 7, budget > 0 else { return "" }
        var out = ""
        for k in n.kids.prefix(24) {
            budget -= 1
            guard budget > 0, let c = node(k) else { break }
            var t = c.role == "AXStaticText" ? (c.valueText.isEmpty ? c.title : c.valueText) : (c.title.isEmpty ? c.desc : c.title)
            if t.isEmpty { t = innerText(c, limit: limit, depth: depth + 1, budget: &budget) }
            if !t.isEmpty, !out.contains(t) { out += (out.isEmpty ? "" : " ") + t }
            if out.count > limit { break }
        }
        return out
    }

    private func read(_ front: NSRunningApplication?, _ regular: [NSRunningApplication], budget: Double, cap: Int) -> Snapshot {
        let t0 = Date()
        var s = Snapshot()
        guard let app = front else { return s }
        s.app = app.localizedName ?? ""; s.bundle = app.bundleIdentifier ?? ""; s.pid = app.processIdentifier
        let ax = AXUIElementCreateApplication(s.pid)
        AXUIElementSetMessagingTimeout(ax, 0.4)
        let win = ScreenReader.element(ax, kAXFocusedWindowAttribute as String) ?? ScreenReader.element(ax, kAXMainWindowAttribute as String)
        s.windows = windowList(regular, front: s.pid, focused: win)
        if let win {
            AXUIElementSetMessagingTimeout(win, 0.4)
            s.title = ScreenReader.clean(ScreenReader.text(win, kAXTitleAttribute as String), 100)
            if let n = ScreenReader.node(win) { s.windowFrame = n.frame }
        }
        let clip = s.windowFrame.isEmpty ? CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5) : s.windowFrame
        let deadline = t0.addingTimeInterval(budget)
        var walk = Walk(clip: clip, deadline: deadline, cap: cap)
        // Open menus come first: they are what the user looks at.
        if let kids = ScreenReader.attr(ax, kAXChildrenAttribute as String) as? [AXUIElement] {
            for k in kids {
                let r = ScreenReader.text(k, kAXRoleAttribute as String)
                if r == "AXMenu" { visit(k, &walk, parent: "", depth: 0, clip: CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)) }
            }
        }
        if let win { visit(win, &walk, parent: "", depth: 0, clip: clip) }
        s.els = walk.els; s.below = walk.below; s.truncated = walk.cut; s.url = walk.url; s.loading = walk.loading
        s.fit()
        s.ms = Int(Date().timeIntervalSince(t0) * 1000); s.at = Date()
        return s
    }

    private struct Walk {
        let clip: CGRect, deadline: Date, cap: Int
        var els: [El] = []
        var below = 0, cut = false, url = "", loading = false
        var seenText: Set<String> = []
        init(clip: CGRect, deadline: Date, cap: Int) { self.clip = clip; self.deadline = deadline; self.cap = cap }
        var full: Bool { els.count >= cap || Date() > deadline }
    }

    private func visit(_ el: AXUIElement, _ w: inout Walk, parent: String, depth: Int, clip: CGRect) {
        if w.full { w.cut = true; return }
        guard depth < 60, let n = ScreenReader.node(el) else { return }
        let hasFrame = !n.frame.isNull && n.frame.width > 0 && n.frame.height > 0
        if depth > 0, hasFrame, !n.frame.intersects(clip) {
            if n.frame.minY >= clip.maxY || n.frame.maxY <= clip.minY { w.below += 1 }
            return
        }
        var clipNow = clip
        if hasFrame, n.role == "AXScrollArea" || n.role == "AXWebArea" { let i = clip.intersection(n.frame); if !i.isNull { clipNow = i } }
        if n.role == "AXWebArea" {
            if w.url.isEmpty, let u = ScreenReader.attr(el, "AXURL") as? URL { w.url = ScreenReader.clean(u.absoluteString, 160) }
            if let l = ScreenReader.attr(el, "AXLoaded") as? Bool, !l { w.loading = true }
        }
        if n.role == "AXMenuBar" { return }

        var kids = n.kids
        if ScreenReader.listRoles.contains(n.role), kids.count > 60 {
            if let v = ScreenReader.attr(el, "AXVisibleRows") as? [AXUIElement], !v.isEmpty { kids = v }
            else if let v = ScreenReader.attr(el, "AXVisibleChildren") as? [AXUIElement], !v.isEmpty { kids = v }
        }
        if n.role == "AXTabGroup", kids.count > 40 { kids = Array(kids.prefix(40)); w.cut = true }

        var role = ScreenReader.interactiveRoles[n.role]
        if n.subrole == "AXTabButton" || n.role == "AXTab" { role = "tab" }
        if n.subrole == "AXSwitch" || n.subrole == "AXToggle" { role = "switch" }
        if n.subrole == "AXSearchField" { role = "searchfield" }
        if ["AXCloseButton", "AXMinimizeButton", "AXFullScreenButton", "AXZoomButton"].contains(n.subrole) { return }
        let row = ScreenReader.rowRoles.contains(n.role)
        if row { role = "row" }
        var label = ScreenReader.clean(!n.title.isEmpty ? n.title : !n.desc.isEmpty ? n.desc : n.placeholder.isEmpty ? n.help : n.placeholder, 140)

        if let role {
            let isText = ["field", "textarea", "combo", "searchfield"].contains(role)
            if label.isEmpty && !isText {
                var b = row ? 40 : 14
                label = ScreenReader.clean(ScreenReader.innerText(n, budget: &b), 140)
            }
            var value = "", state: [String] = []
            let secure = n.subrole == "AXSecureTextField"
            if secure { state.append("password") }
            else if isText || role == "popup" || role == "slider" || role == "stepper" { value = ScreenReader.clean(n.valueText, isText ? 220 : 60) }
            else if role == "checkbox" || role == "switch" || role == "radio" || role == "tab" {
                if let v = n.value as? NSNumber { if role == "checkbox" || role == "switch" { state.append(v.intValue != 0 ? "on" : "off") } else if v.intValue != 0 { state.append("selected") } }
            }
            if n.focused { state.append("focused") }
            if n.selected && !state.contains("selected") { state.append("selected") }
            if !n.enabled { state.append("disabled") }
            // A row or a button with no text at all still shows if it has a size; the model can use its place.
            if hasFrame, !(row && (label.isEmpty || parent.contains(label.replacingOccurrences(of: "…", with: "")))), n.frame.width >= 3, n.frame.height >= 3, !(label.isEmpty && !isText && !["checkbox", "radio", "switch", "slider"].contains(role) && n.frame.width < 8) {
                w.els.append(El(id: id(for: el), ax: el, role: role, label: label, value: value, frame: n.frame.intersection(clipNow).isNull ? n.frame : n.frame.intersection(clipNow),
                                state: state, secure: secure, interactive: true))
            }
            if isText || role == "popup" || role == "slider" { return }
            for k in kids { visit(k, &w, parent: label.isEmpty ? parent : label, depth: depth + 1, clip: clipNow) }
            return
        }

        if n.role == "AXStaticText" || n.role == "AXHeading" {
            let t = ScreenReader.clean(n.valueText.isEmpty ? (n.title.isEmpty ? n.desc : n.title) : n.valueText, 200)
            // Pieces of one line of text (a bold word, a link's end) become one line here too.
            if n.role == "AXStaticText", let l = w.els.last, l.role == "text", l.label.count + t.count < 190, abs(l.frame.midY - n.frame.midY) < 4, n.frame.minX >= l.frame.minX {
                w.els[w.els.count - 1] = El(id: l.id, ax: l.ax, role: "text", label: l.label + " " + t, value: "", frame: l.frame.union(n.frame), state: [], secure: false, interactive: false)
                return
            }
            if !t.isEmpty, !(parent.contains(t)), t.count > 1 || t.first?.isLetter == true || t.first?.isNumber == true {
                w.els.append(El(id: id(for: el), ax: el, role: n.role == "AXHeading" ? "heading" : "text", label: t, value: "", frame: n.frame, state: [], secure: false, interactive: false))
            }
            if n.role == "AXHeading" { for k in kids { visit(k, &w, parent: t, depth: depth + 1, clip: clipNow) } }
            return
        }
        // Clickable pictures and boxes that carry a name.
        if n.role == "AXImage", !label.isEmpty, hasFrame, !parent.contains(label) {
            w.els.append(El(id: id(for: el), ax: el, role: "image", label: label, value: "", frame: n.frame, state: [], secure: false, interactive: true))
        } else if n.role == "AXGroup", !label.isEmpty, hasFrame, n.frame.height < 90, kids.count < 12, !parent.contains(label) {
            w.els.append(El(id: id(for: el), ax: el, role: "item", label: label, value: "", frame: n.frame, state: n.selected ? ["selected"] : [], secure: false, interactive: true))
            for k in kids { visit(k, &w, parent: label, depth: depth + 1, clip: clipNow) }
            return
        }
        for k in kids { visit(k, &w, parent: parent, depth: depth + 1, clip: clipNow) }
    }

    private func windowList(_ apps: [NSRunningApplication], front: pid_t, focused: AXUIElement?) -> [Win] {
        // Screen order from the window server; titles from accessibility. Only apps that have a window on screen.
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var pids: [pid_t] = []
        for w in info where (w[kCGWindowLayer as String] as? Int) == 0 {
            if let p = w[kCGWindowOwnerPID as String] as? pid_t, !pids.contains(p) { pids.append(p) }
        }
        var out: [Win] = []
        for p in pids.prefix(9) {
            guard let a = apps.first(where: { $0.processIdentifier == p }) else { continue }
            let ax = AXUIElementCreateApplication(p)
            AXUIElementSetMessagingTimeout(ax, 0.1)
            guard let list = ScreenReader.attr(ax, kAXWindowsAttribute as String) as? [AXUIElement] else { continue }
            for w in list.prefix(5) {
                let title = ScreenReader.clean(ScreenReader.text(w, kAXTitleAttribute as String), 60)
                if title.isEmpty && list.count > 1 { continue }
                let k = AXKey(el: w)
                let i = winIDs[k] ?? { let n = nextWin; nextWin += 1; winIDs[k] = n; return n }()
                out.append(Win(id: i, ax: w, pid: p, app: a.localizedName ?? "", title: title, front: p == front && focused.map { CFEqual($0, w) } ?? false))
            }
        }
        return out
    }

    // MARK: deep search and full text

    /// Searches the whole front window, also what is scrolled away.
    func find(_ query: String, pid: pid_t, limit: Int = 14) async -> [El] {
        await withCheckedContinuation { c in
            queue.async {
                var hits: [El] = []
                let q = query.lowercased()
                let end = Date().addingTimeInterval(2.5)
                self.everything(pid: pid, until: end) { el, n in
                    let t = [n.title, n.desc, n.subrole == "AXSecureTextField" ? "" : n.valueText].first { $0.lowercased().contains(q) }
                    guard let t else { return true }
                    var label = t
                    if t.count > 160, let r = t.lowercased().range(of: q) {       // show the part around the match
                        let from = t.index(r.lowerBound, offsetBy: -60, limitedBy: t.startIndex) ?? t.startIndex
                        label = String(t[from...])
                    }
                    let role = ScreenReader.interactiveRoles[n.role] ?? (n.role == "AXStaticText" ? "text" : n.role.replacingOccurrences(of: "AX", with: "").lowercased())
                    let e = El(id: self.id(for: el), ax: el, role: role, label: ScreenReader.clean(label, 160), value: "", frame: n.frame, state: [], secure: false, interactive: true)
                    if let l = hits.last, l.label == e.label, e.role == "text" { return true }      // the text inside the button just found
                    hits.append(e)
                    return hits.count < limit
                }
                c.resume(returning: hits)
            }
        }
    }

    /// The parts of a long text that have the most of the asked words, in reading order.
    static func passages(_ text: String, about: String, piece: Int = 420, keep: Int = 8) -> String {
        let small: Set<String> = ["the", "and", "for", "how", "what", "who", "when", "where", "many", "much", "was", "were", "are", "did", "does", "has", "had", "with", "this", "that", "from", "page"]
        let asked: [String] = about.lowercased().split { !$0.isLetter && !$0.isNumber }.map { String($0) }
        var words: [String] = []
        for w in asked where w.count > 1 && !small.contains(w) {
            let stem = w.count > 5 && w.hasSuffix("s") ? String(w.dropLast()) : w
            if !words.contains(stem) { words.append(stem) }
        }
        guard !words.isEmpty else { return "" }
        let all = Array(text.replacingOccurrences(of: "\n", with: " "))
        var parts: [(Int, String, Int)] = [], i = 0
        while i < all.count {
            // pieces overlap, so a sentence on a border is whole in one of them
            let p = String(all[i..<min(all.count, i + piece + 140)]), low = p.lowercased()
            parts.append((i, p, words.filter { low.contains($0) }.count)); i += piece
        }
        let ranked = parts.filter { $0.2 > 0 }.sorted { a, b in a.2 != b.2 ? a.2 > b.2 : a.0 < b.0 }
        let best = Array(ranked.prefix(keep))
        guard let top = best.first?.2 else { return "" }
        return best.filter { $0.2 * 2 >= top }.sorted { $0.0 < $1.0 }.map { "… " + $0.1 + " …" }.joined(separator: "\n")
    }

    /// The web page in the front window: from the focus up, else a short search down.
    private func webArea(_ pid: pid_t) -> AXUIElement? {
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        var a = ScreenReader.element(ax, kAXFocusedUIElementAttribute as String)
        for _ in 0..<40 {
            guard let x = a else { break }
            if ScreenReader.text(x, kAXRoleAttribute as String) == "AXWebArea" { return x }
            a = ScreenReader.element(x, kAXParentAttribute as String)
        }
        guard let win = ScreenReader.element(ax, kAXFocusedWindowAttribute as String) else { return nil }
        var row = [win], seen = 0
        while !row.isEmpty, seen < 300 {
            let x = row.removeFirst(); seen += 1
            guard let n = ScreenReader.node(x) else { continue }
            if n.role == "AXWebArea" { return x }
            row.append(contentsOf: n.kids.prefix(40))
        }
        return nil
    }

    struct Page { var host = "", loaded = false }
    func page(pid: pid_t) async -> Page? {
        await onQueue { [self] in
            guard let w = webArea(pid) else { return nil }
            let done = (ScreenReader.attr(w, "AXLoaded") as? Bool) ?? false
            let part = (ScreenReader.attr(w, "AXLoadingProgress") as? Double) ?? 0
            return Page(host: (ScreenReader.attr(w, "AXURL") as? URL)?.host ?? "", loaded: done || part >= 0.95)
        }
    }

    /// The text of a web page in one call, where the browser offers it.
    private func pageText(_ pid: pid_t) -> String? {
        guard let w = webArea(pid) else { return nil }
        var range: CFTypeRef?, str: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(w, "AXTextMarkerRangeForUIElement" as CFString, w, &range) == .success, let range,
              AXUIElementCopyParameterizedAttributeValue(w, "AXStringForTextMarkerRange" as CFString, range, &str) == .success,
              let s = str as? String, s.count > 200 else { return nil }
        return s
    }

    /// The text of the whole front window, in reading order.
    func readAll(pid: pid_t, max: Int = 14_000) async -> String {
        await withCheckedContinuation { c in
            queue.async {
                let t0 = Date()
                if let s = self.pageText(pid) {
                    Log.write("page text in one call: \(s.count) characters, \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
                    c.resume(returning: ScreenReader.neutral(String(s.prefix(max)))); return
                }
                var out = "", last = ""
                self.everything(pid: pid, until: Date().addingTimeInterval(2.5)) { _, n in
                    guard n.subrole != "AXSecureTextField" else { return true }
                    var t = ""
                    if n.role == "AXStaticText" || n.role == "AXTextArea" || n.role == "AXTextField" { t = n.valueText.isEmpty ? n.title : n.valueText }
                    else if n.role == "AXImage" { t = n.desc }
                    t = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty, t != last { out += t + "\n"; last = t }
                    return out.count < max
                }
                c.resume(returning: ScreenReader.neutral(String(out.prefix(max))))
            }
        }
    }

    /// Depth-first over the front window with no cut at the visible edge. `body` returns false to stop.
    private func everything(pid: pid_t, until: Date, _ body: (AXUIElement, Node) -> Bool) {
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.4)
        guard let win = ScreenReader.element(ax, kAXFocusedWindowAttribute as String) else { return }
        var stack = [win]
        while let el = stack.popLast(), Date() < until {
            guard let n = ScreenReader.node(el) else { continue }
            if n.role == "AXMenuBar" { continue }
            if !body(el, n) { return }
            stack.append(contentsOf: n.kids.reversed())
        }
    }

    /// The people in the one open Gmail message of the front window, as Gmail shows them: one text for each chip, from To, Cc and Bcc.
    /// Nil when there is no such message, more than one, a half-typed name, or a part that cannot be read.
    func recipients(pid: pid_t) async -> [String]? { await message(pid: pid, by: nil) }

    /// How a message would be sent now: with a press on this element, a click at this point, or cmd+return.
    enum SendBy { case press(AXUIElement), point(CGPoint), focused, shortcut }
    /// The people in the message, and nil also when `by` would not send this message.
    func message(pid: pid_t, by: SendBy?) async -> [String]? {
        await onQueue {
            let ax = AXUIElementCreateApplication(pid), end = Date().addingTimeInterval(2.5)
            AXUIElementSetMessagingTimeout(ax, 0.4)
            guard let win = ScreenReader.element(ax, kAXFocusedWindowAttribute as String) else { return nil }
            // From the window down to each Subject field, with everything above it.
            var found: [[AXUIElement]] = [], stack: [(AXUIElement, [AXUIElement])] = [(win, [])]
            while let (el, up) = stack.popLast() {
                guard Date() < end else { return nil }
                guard let n = ScreenReader.node(el) else { continue }
                if n.role == "AXMenuBar" { continue }
                if n.role == "AXTextField", n.title == "Subject" || n.desc == "Subject" { found.append(up); continue }
                stack.append(contentsOf: n.kids.map { ($0, up + [el]) })
            }
            guard found.count == 1 else { return nil }
            // The smallest part that holds the Subject field and the Send button is the message.
            for box in found[0].reversed() {
                var chips: [String] = [], typed = false, unread = false, subject = false, send: [AXUIElement] = []
                func walk(_ el: AXUIElement) {
                    guard Date() < end, let n = ScreenReader.node(el) else { unread = true; return }
                    if n.role == "AXTextField", n.title == "Subject" || n.desc == "Subject" { subject = true; return }
                    if n.role == "AXButton", n.title.hasPrefix("Send") || n.desc.hasPrefix("Send") { send.append(el) }
                    if !subject {
                        if n.role == "AXLink" { return }                              // the names of the rows
                        if n.role == "AXComboBox", !n.valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { typed = true }
                        if n.role == "AXStaticText" || n.role == "AXButton" {
                            let t = (n.valueText.isEmpty ? n.title.isEmpty ? n.desc : n.title : n.valueText).trimmingCharacters(in: CharacterSet(charactersIn: ", \n\u{200B}\u{00A0}"))
                            if !t.isEmpty { chips.append(t) }
                            return
                        }
                    }
                    n.kids.forEach(walk)
                }
                walk(box)
                if subject && !send.isEmpty {
                    guard !typed, !unread, send.count == 1 else { return nil }
                    return by == nil || ScreenReader.sends(by!, ax: ax, box: box, button: send[0]) ? chips : nil
                }
            }
            return nil
        }
    }

    private static func sends(_ by: SendBy, ax: AXUIElement, box: AXUIElement, button: AXUIElement) -> Bool {
        func inside(_ el: AXUIElement?, _ goal: AXUIElement, _ n: Int) -> Bool {
            var a = el
            for _ in 0..<n { guard let x = a else { return false }; if CFEqual(x, goal) { return true }; a = element(x, kAXParentAttribute as String) }
            return false
        }
        switch by {
        case .press(let el): return CFEqual(el, button)
        case .point(let p):
            var top: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &top) == .success else { return false }
            return inside(top, button, 8)
        case .focused: return inside(element(ax, kAXFocusedUIElementAttribute as String), button, 1)
        case .shortcut: return inside(element(ax, kAXFocusedUIElementAttribute as String), box, 40)
        }
    }

    /// The name and the kind of the thing that has the focus.
    func focusName(pid: pid_t) async -> (role: String, name: String) {
        await onQueue {
            let ax = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(ax, 0.4)
            guard let f = ScreenReader.element(ax, kAXFocusedUIElementAttribute as String), let n = ScreenReader.node(f) else { return ("", "") }
            return (n.role, n.title.isEmpty ? n.desc : n.title)
        }
    }

    // MARK: small reads for the action code

    func onQueue<T>(_ f: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: f()) } }
    }

    /// Cheap value that changes when the focus, the window or its title changes.
    func pulse(pid: pid_t) async -> Int {
        await onQueue {
            var h = Hasher()
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.2)
            if let w = ScreenReader.element(ax, kAXFocusedWindowAttribute as String) {
                h.combine(CFHash(w)); h.combine(ScreenReader.text(w, kAXTitleAttribute as String))
            }
            if let f = ScreenReader.element(ax, kAXFocusedUIElementAttribute as String) { h.combine(CFHash(f)) }
            return h.finalize()
        }
    }

    struct Focus { var role = "", secure = false, value = "", label = "", frame = CGRect.zero }
    func focus(pid: pid_t) async -> Focus? {
        await onQueue {
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.25)
            guard let f = ScreenReader.element(ax, kAXFocusedUIElementAttribute as String), let n = ScreenReader.node(f) else { return nil }
            return Focus(role: n.role, secure: n.subrole == "AXSecureTextField", value: n.valueText, label: n.title.isEmpty ? n.desc : n.title, frame: n.frame.isNull ? .zero : n.frame)
        }
    }

    /// The frame now, after bringing the element into view if it is scrolled away. Nil if it is gone.
    func locate(_ el: El, window: CGRect) async -> CGRect? {
        await onQueue {
            guard var n = ScreenReader.node(el.ax), !n.frame.isNull else { return nil }
            let c = CGPoint(x: n.frame.midX, y: n.frame.midY)
            if !window.isEmpty && !window.insetBy(dx: 1, dy: 1).contains(c) {
                AXUIElementPerformAction(el.ax, "AXScrollToVisible" as CFString)
                for _ in 0..<12 {
                    usleep(30_000)
                    let was = n.frame
                    if let m = ScreenReader.node(el.ax) { n = m }
                    if n.frame == was && window.contains(CGPoint(x: n.frame.midX, y: n.frame.midY)) { break }
                }
            }
            return n.frame
        }
    }

    /// True when the thing at `p` on the screen is `el`, or is inside it, or holds it: a click there reaches it.
    func hits(_ el: AXUIElement, at p: CGPoint) async -> Bool {
        await onQueue {
            var top: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &top) == .success, let top else { return true }
            var a: AXUIElement? = top
            for _ in 0..<14 { guard let x = a else { break }; if CFEqual(x, el) { return true }; a = ScreenReader.element(x, kAXParentAttribute as String) }
            a = el
            for _ in 0..<14 { guard let x = a else { break }; if CFEqual(x, top) { return true }; a = ScreenReader.element(x, kAXParentAttribute as String) }
            return false
        }
    }

    /// The names of what is under a point: the thing itself and the buttons or links around it.
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    /// True when this place is in a field for text.
    func isText(at p: CGPoint) async -> Bool {
        await onQueue {
            var a: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &a) == .success else { return false }
            for _ in 0..<5 { guard let x = a, let n = ScreenReader.node(x) else { return false }; if ScreenReader.textRoles.contains(n.role) { return true }; if ["AXButton", "AXLink", "AXWindow", "AXWebArea"].contains(n.role) { return false }; a = ScreenReader.element(x, kAXParentAttribute as String) }
            return false
        }
    }
    func isEnabled(_ x: AXUIElement) async -> Bool { await onQueue { (ScreenReader.attr(x, kAXEnabledAttribute as String) as? Bool) ?? false } }
    /// A plain address. One with a query or a # can do something, so it does not count.
    static func opensPage(_ u: URL?) -> Bool { guard let u, ["http", "https"].contains(u.scheme ?? ""), u.query == nil, u.fragment == nil else { return false }; return u.path.count > 1 }
    func labels(at p: CGPoint) async -> [Guard.Seen] {
        await onQueue {
            var top: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &top) == .success else { return [] }
            var out: [Guard.Seen] = [], a = top
            for i in 0..<7 {
                guard let x = a, let n = ScreenReader.node(x) else { break }
                if ["AXWindow", "AXWebArea", "AXScrollArea"].contains(n.role) { break }
                // A field named "Post text" or "Send a message" is a place to write. A click in it sends nothing.
                if ScreenReader.textRoles.contains(n.role) { out.removeAll { !$0.button }; break }
                let acts = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton"].contains(n.role)
                if i == 0 || acts {
                    var b = 12
                    let l = !n.title.isEmpty ? n.title : !n.desc.isEmpty ? n.desc : n.role == "AXStaticText" ? n.valueText : acts ? ScreenReader.innerText(n, budget: &b) : ""
                    let page = n.role == "AXLink" && ScreenReader.opensPage(ScreenReader.attr(x, "AXURL") as? URL)
                    if page { out.removeAll { !$0.button } }      // the words inside the link are the link
                    if !l.isEmpty { out.append(.init(text: ScreenReader.clean(l, 100), button: acts && n.role != "AXLink", page: page)) }
                }
                a = ScreenReader.element(x, kAXParentAttribute as String)
            }
            return out
        }
    }

    func value(_ el: AXUIElement) async -> String { await onQueue { ScreenReader.node(el)?.valueText ?? "" } }

    /// The items of the menu that this pop-up has open now, with their real names. Empty when it is closed.
    func openMenu(of el: AXUIElement, at p: CGPoint) async -> [(AXUIElement, String)] {
        await onQueue {
            func items(_ menu: AXUIElement) -> [(AXUIElement, String)] {
                (ScreenReader.node(menu)?.kids ?? []).compactMap { k in
                    guard let n = ScreenReader.node(k), n.role == "AXMenuItem", n.enabled else { return nil }
                    let t = (n.title.isEmpty ? n.desc : n.title).trimmingCharacters(in: .whitespacesAndNewlines)
                    return t.isEmpty ? nil : (k, t)
                }
            }
            // The open menu lies over its button, so the thing under the pointer is one of its items.
            var top: AXUIElement?
            if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &top) == .success {
                var a = top
                for _ in 0..<4 {
                    guard let x = a else { break }
                    if ScreenReader.text(x, kAXRoleAttribute as String) == "AXMenu" { return items(x) }
                    a = ScreenReader.element(x, kAXParentAttribute as String)
                }
            }
            for k in ScreenReader.node(el)?.kids ?? [] where ScreenReader.text(k, kAXRoleAttribute as String) == "AXMenu" { return items(k) }
            return []
        }
    }

    /// The real length of a field's text now.
    func valueLength(_ el: AXUIElement) async -> Int {
        await onQueue { (ScreenReader.attr(el, kAXNumberOfCharactersAttribute as String) as? Int) ?? ScreenReader.node(el)?.valueText.count ?? 0 }
    }

    /// The web address of the front page, or "".
    func address(pid: pid_t) async -> String {
        await onQueue {
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.25)
            var a = ScreenReader.element(ax, kAXFocusedUIElementAttribute as String)
            for _ in 0..<40 {
                guard let x = a else { break }
                if ScreenReader.text(x, kAXRoleAttribute as String) == "AXWebArea" { return (ScreenReader.attr(x, "AXURL") as? URL)?.absoluteString ?? "" }
                a = ScreenReader.element(x, kAXParentAttribute as String)
            }
            return ""
        }
    }

    func press(_ el: AXUIElement) async -> Bool { await onQueue { AXUIElementPerformAction(el, kAXPressAction as CFString) == .success } }

    // MARK: menus

    enum MenuResult { case found(AXUIElement, String), disabled(String), missing([String]) }

    /// Finds an item of the front app's menu bar: "File > Export as PDF". The caller checks its real title, then presses it.
    func menu(_ path: [String], pid: pid_t) async -> MenuResult {
        await onQueue {
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.6)
            guard let bar = ScreenReader.element(ax, kAXMenuBarAttribute as String) else { return .missing([]) }
            func norm(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
            var level = ScreenReader.attr(bar, kAXChildrenAttribute as String) as? [AXUIElement] ?? []
            for (i, want) in path.enumerated() {
                let named = level.map { ($0, ScreenReader.text($0, kAXTitleAttribute as String)) }.filter { !$0.1.isEmpty }
                let q = norm(want)
                guard let hit = named.first(where: { norm($0.1) == q }) ?? named.first(where: { norm($0.1).hasPrefix(q) }) ?? named.first(where: { norm($0.1).contains(q) }) else {
                    return .missing(named.map(\.1))
                }
                if i == path.count - 1 {
                    if let on = ScreenReader.attr(hit.0, kAXEnabledAttribute as String) as? Bool, !on { return .disabled(hit.1) }
                    return .found(hit.0, hit.1)
                }
                let sub = (ScreenReader.attr(hit.0, kAXChildrenAttribute as String) as? [AXUIElement])?.first
                level = sub.flatMap { ScreenReader.attr($0, kAXChildrenAttribute as String) as? [AXUIElement] } ?? []
            }
            return .missing([])
        }
    }

    // MARK: windows

    func place(_ w: Win, _ where_: String, screen v: CGRect) async -> Bool {
        await onQueue { [self] in
            withoutEnhancedUI(w.pid) {
                var r = v
                switch where_ {
                case "left": r.size.width = v.width / 2
                case "right": r.size.width = v.width / 2; r.origin.x = v.midX
                case "top": r.size.height = v.height / 2
                case "bottom": r.size.height = v.height / 2; r.origin.y = v.midY
                case "full": break
                case "min": return AXUIElementSetAttributeValue(w.ax, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
                case "close":
                    guard let b = ScreenReader.element(w.ax, kAXCloseButtonAttribute as String) else { return false }
                    return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
                case "front":
                    AXUIElementSetAttributeValue(w.ax, kAXMainAttribute as CFString, kCFBooleanTrue)
                    return AXUIElementPerformAction(w.ax, kAXRaiseAction as CFString) == .success
                default: return false
                }
                var p = r.origin, s = r.size
                let pv = AXValueCreate(.cgPoint, &p)!, sv = AXValueCreate(.cgSize, &s)!
                AXUIElementSetAttributeValue(w.ax, kAXPositionAttribute as CFString, pv)
                let ok = AXUIElementSetAttributeValue(w.ax, kAXSizeAttribute as CFString, sv) == .success
                AXUIElementSetAttributeValue(w.ax, kAXPositionAttribute as CFString, pv)       // some apps move while they resize
                AXUIElementPerformAction(w.ax, kAXRaiseAction as CFString)
                if !ok {        // a window with a fixed size goes to the middle of its place
                    var size = CGSize.zero
                    guard let sv = ScreenReader.attr(w.ax, kAXSizeAttribute as String), CFGetTypeID(sv) == AXValueGetTypeID(), AXValueGetValue(sv as! AXValue, .cgSize, &size) else { return false }
                    var q = CGPoint(x: r.midX - size.width / 2, y: max(r.minY, r.midY - size.height / 2))
                    return AXUIElementSetAttributeValue(w.ax, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &q)!) == .success
                }
                return ok
            }
        }
    }
}
