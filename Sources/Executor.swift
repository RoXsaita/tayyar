import AppKit
import CoreGraphics
import ScreenCaptureKit
import Carbon

/// Marks every event this app posts, so the Esc watcher can ignore them.
let MAGIC: Int64 = 0x5441_5959

enum ToolOut {
    case text(String)
    case image(String)   // base64 JPEG

    var content: [[String: Any]] {
        switch self {
        case .text(let s): return [["type": "text", "text": s]]
        case .image(let b): return [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": b]]]
        }
    }
}

struct ToolFail: Error { let msg: String; init(_ m: String) { msg = m } }

/// Runs the 17 members of computer_toolset_20260801 on the main display.
/// Claude sees screenshots in logical points (scaled to maxShotWidth), so coordinates map 1:1 or by `k`.
@MainActor final class Executor {
    var dryRun: Bool
    var fakeShots = false          // self-test: no screen capture
    var glideMs: Double
    var stopped = false
    let screen: CGRect             // main display, global points
    let shotW: Int, shotH: Int
    var k: Double { Double(screen.width) / Double(shotW) }
    var mouseIsDown = false
    var trace: [String] = []       // dry-run record
    var onAction: ((String) -> Void)?
    var magic: Magic?                 // the visual layer; never awaited, so it never slows an action
    var lastTravel: CFTimeInterval = 0
    let src = CGEventSource(stateID: .hidSystemState)

    init(cfg: Config) {
        dryRun = cfg.dryRun
        glideMs = cfg.glideMs
        screen = CGDisplayBounds(CGMainDisplayID())
        let w = min(cfg.maxShotWidth, Double(screen.width))
        shotW = Int(w.rounded())
        shotH = Int((Double(screen.height) * w / Double(screen.width)).rounded())
        buildAppIndex()
    }

    // MARK: entry

    func run(_ name: String, _ input: [String: Any]) async throws -> ToolOut {
        if stopped { throw ToolFail("Stopped by the user.") }
        if !["key", "type", "screenshot", "zoom", "wait"].contains(name) { calcHasResult = false }
        let mods = try modFlags(input["text"] as? String, allowed: ["left_click", "right_click", "middle_click", "double_click", "triple_click", "scroll", "left_click_drag"].contains(name))
        switch name {
        case "screenshot":
            note("Looking")
            return .image(try await capture(region: nil))
        case "zoom":
            guard let r = input["region"] as? [Any], r.count == 4,
                  let x0 = num(r[0]), let y0 = num(r[1]), let x1 = num(r[2]), let y1 = num(r[3]),
                  x1 > x0, y1 > y0 else { throw ToolFail("region must be [x0, y0, x1, y1] with x1 > x0 and y1 > y0.") }
            try inside(x0, y0); try inside(x1, y1)
            note("Looking closer")
            return .image(try await capture(region: CGRect(x: x0 * k, y: y0 * k, width: (x1 - x0) * k, height: (y1 - y0) * k)))
        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            let p = try point(input, "coordinate")
            let button: CGMouseButton = name == "right_click" ? .right : name == "middle_click" ? .center : .left
            let count = name == "double_click" ? 2 : name == "triple_click" ? 3 : 1
            note(name == "right_click" ? "Right-click" : count == 2 ? "Double-click" : "Click")
            magic?.say(name == "right_click" ? "Right-click" : count == 2 ? "Double-click" : count == 3 ? "Triple-click" : "Click")
            await click(at: p, button: button, count: count, flags: mods)
            return .text("OK")
        case "left_click_drag":
            guard let a = try point(input, "start_coordinate"), let b = try point(input, "coordinate") else {
                throw ToolFail("left_click_drag needs start_coordinate and coordinate.")
            }
            note("Drag")
            await moveTo(a, dragging: false)
            post(mouse(.leftMouseDown, at: a, flags: mods)); mouseIsDown = true
            await moveTo(b, dragging: true, minSteps: 12)
            post(mouse(.leftMouseUp, at: b, flags: mods)); mouseIsDown = false
            return .text("OK")
        case "mouse_move":
            guard let p = try point(input, "coordinate") else { throw ToolFail("mouse_move needs coordinate.") }
            await moveTo(p, dragging: mouseIsDown)
            return .text("OK")
        case "left_mouse_down":
            post(mouse(.leftMouseDown, at: cursor(), flags: [])); mouseIsDown = true
            return .text("OK")
        case "left_mouse_up":
            post(mouse(.leftMouseUp, at: cursor(), flags: [])); mouseIsDown = false
            return .text("OK")
        case "cursor_position":
            let c = cursor()
            return .text("\(Int(((c.x - screen.minX) / k).rounded())), \(Int(((c.y - screen.minY) / k).rounded()))")
        case "scroll":
            let p = try point(input, "coordinate")
            guard let dir = input["scroll_direction"] as? String else { throw ToolFail("scroll needs scroll_direction.") }
            let amount = Int32(max(1, min(50, num(input["scroll_amount"] ?? 3) ?? 3)))
            note("Scroll \(dir)")
            magic?.say("Scroll " + (["up": "↑", "down": "↓", "left": "←", "right": "→"][dir] ?? dir))
            if let p { await moveTo(p, dragging: false) }
            var dy: Int32 = 0, dx: Int32 = 0
            switch dir {
            case "up": dy = amount * 3
            case "down": dy = -amount * 3
            case "left": dx = amount * 3
            case "right": dx = -amount * 3
            default: throw ToolFail("scroll_direction must be up, down, left or right.")
            }
            let e = CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
            e?.flags = mods
            post(e)
            return .text("OK")
        case "type":
            guard var t = input["text"] as? String, !t.isEmpty else { throw ToolFail("type needs text. Send the full text to type.") }
            let fb = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            if !dryRun { t = Executor.calcFix(t, frontBundle: fb) }
            calcHasResult = fb == "com.apple.calculator" && t.hasSuffix("=")
            note("Typing “\(t.prefix(40))”")
            magic?.say("⌨︎  " + String(t.prefix(60)))
            await typeText(t)
            return .text("OK")
        case "key":
            guard let t = input["text"] as? String, let combos = parseCombo(t).map({ [$0] }) ?? parseKeySequence(t) else {
                throw ToolFail("Unknown key or combo: \(input["text"] ?? ""). Use names like cmd+t, return, tab, escape, up; several keys go in one text, separated by spaces.")
            }
            let n = Int(max(1, min(100, num(input["repeat"] ?? 1) ?? 1)))
            // In Calculator, Return or = after a typed sum that ended in "=" repeats the last operation and spoils the result.
            if calcHasResult, combos.count == 1, combos[0].flags.isEmpty, combos[0].char == "=" || combos[0].code.map({ [36, 76, 24].contains(Int($0)) }) == true,
               NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.calculator" {
                Log.write("key \(t): not pressed, the Calculator sum already has its result")
                return .text("Not pressed: the typed sum ended in = and Calculator already shows the result.")
            }
            calcHasResult = false
            note("Key \(t.prefix(40))")
            magic?.say(combos.count > 1 ? combos.prefix(8).map { prettyKeys($0.label) }.joined(separator: " ") + (combos.count > 8 ? " …" : "") : prettyKeys(t) + (n > 1 ? "  ×\(n)" : ""))
            for _ in 0..<n {
                for c in combos {
                    if stopped { throw ToolFail("Stopped by the user.") }
                    await press(c)
                    if combos.count > 1 && !dryRun { try? await Task.sleep(nanoseconds: 10_000_000) }   // 22 ms a key in a sequence
                }
            }
            if combos.count * n > 1 { Log.write("keys sent: \(combos.count * n) (\(combos.count) x \(n))") }
            // The count stops the model from sending the same keys again when the screen looks the same.
            return .text(combos.count * n > 1 ? "Pressed \(combos.count * n) keys. All of them were sent." : "OK")
        case "hold_key":
            guard let t = input["text"] as? String, let combo = parseCombo(t) else { throw ToolFail("Unknown key: \(input["text"] ?? "")") }
            let d = max(0, min(300, num(input["duration"] ?? 1) ?? 1))
            note("Hold \(t)")
            await press(combo, hold: d)
            return .text("OK")
        case "wait":
            // Waits only until the screen stops changing, at most the asked time (capped at 1.5 s).
            let d = max(0, min(1.5, num(input["duration"] ?? 1) ?? 1))
            note("Waiting")
            if dryRun || fakeShots { try await sleep(min(d, 0.05)) } else { await settle(cap: d) }
            return .text("OK")
        default:
            throw ToolFail("Unknown action \(name).")
        }
    }

    // MARK: helpers

    func note(_ s: String) { onAction?(s) }

    func num(_ a: Any?) -> Double? {
        if let d = a as? Double { return d }
        if let i = a as? Int { return Double(i) }
        if let n = a as? NSNumber { return n.doubleValue }
        if let s = a as? String { return Double(s) }
        return nil
    }

    func inside(_ x: Double, _ y: Double) throws {
        guard x >= 0, y >= 0, x <= Double(shotW), y <= Double(shotH) else {
            throw ToolFail("Point \(Int(x)), \(Int(y)) is outside the screen (\(shotW)x\(shotH)).")
        }
    }

    func point(_ input: [String: Any], _ key: String) throws -> CGPoint? {
        guard var a = input[key] else { return nil }
        // Sonnet sometimes sends the point as text ("[640, 400]" or "640, 400").
        if let t = a as? String {
            let nums = t.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
            if nums.count == 2 { a = nums }
        }
        guard let arr = a as? [Any], arr.count == 2, let x = num(arr[0]), let y = num(arr[1]) else {
            throw ToolFail("\(key) must be [x, y].")
        }
        try inside(x, y)
        return CGPoint(x: screen.minX + x * k, y: screen.minY + y * k)
    }

    func modFlags(_ text: String?, allowed: Bool) throws -> CGEventFlags {
        guard allowed, let t = text, !t.isEmpty else { return [] }
        var f: CGEventFlags = []
        for p in t.split(separator: "+") {
            guard let m = modifierKeys[p.lowercased().trimmingCharacters(in: .whitespaces)] else {
                throw ToolFail("Unknown modifier \(p). Use shift, ctrl, alt or super.")
            }
            f.insert(m.0)
        }
        return f
    }

    func sleep(_ s: Double) async throws {
        var left = s
        while left > 0 {
            if stopped || Task.isCancelled { throw ToolFail("Stopped by the user.") }
            let step = min(left, 0.1)
            try? await Task.sleep(nanoseconds: UInt64(step * 1e9))
            left -= step
        }
    }

    func cursor() -> CGPoint { CGEvent(source: nil)?.location ?? CGPoint(x: screen.midX, y: screen.midY) }

    func post(_ e: CGEvent?) {
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: MAGIC)
        if dryRun { trace.append("event \(e.type.rawValue)"); return }
        if e.type != .keyDown && e.type != .keyUp && e.type != .flagsChanged { magic?.penEnabled(false) }   // never let the pen catch our clicks
        e.post(tap: .cghidEventTap)
        lastInputAt = Date()
    }

    func mouse(_ t: CGEventType, at p: CGPoint, flags: CGEventFlags, button: CGMouseButton = .left, clicks: Int = 1) -> CGEvent? {
        let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: button)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        e?.flags = flags
        return e
    }

    func moveTo(_ p: CGPoint, dragging: Bool, minSteps: Int = 1) async {
        magic?.penEnabled(false)                  // the overlay must not catch our own clicks
        lastTravel = magic?.glide(to: p) ?? 0
        let start = cursor()
        let steps = max(minSteps, glideMs > 0 ? Int(glideMs / 8) : 1)
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let e = 1 - pow(1 - t, 3)                 // ease out
            let q = CGPoint(x: start.x + (p.x - start.x) * e, y: start.y + (p.y - start.y) * e)
            post(mouse(dragging ? .leftMouseDragged : .mouseMoved, at: q, flags: []))
            if steps > 1 && !dryRun { try? await Task.sleep(nanoseconds: 8_000_000) }
        }
    }

    func click(at p: CGPoint?, button: CGMouseButton, count: Int, flags: CGEventFlags) async {
        if let p { await moveTo(p, dragging: false) }
        let loc = cursor()
        if p == nil { magic?.penEnabled(false); lastTravel = magic?.glide(to: loc) ?? 0 }
        magic?.ripple(at: loc, count: count, delay: lastTravel)
        let (down, up): (CGEventType, CGEventType) =
            button == .left ? (.leftMouseDown, .leftMouseUp) :
            button == .right ? (.rightMouseDown, .rightMouseUp) : (.otherMouseDown, .otherMouseUp)
        for i in 1...count {
            post(mouse(down, at: loc, flags: flags, button: button, clicks: i))
            post(mouse(up, at: loc, flags: flags, button: button, clicks: i))
        }
        if dryRun { trace.append("click \(button.rawValue) x\(count)") }
    }

    func keyEvent(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) -> CGEvent? {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
        e?.flags = flags
        return e
    }

    func press(_ c: KeyCombo, hold: Double = 0) async {
        if dryRun { trace.append("key \(c.label)") }
        var flags: CGEventFlags = []
        let pairs = c.modCodes.map { code in (code, modifierKeys.values.first { $0.1 == code }!.0) }
        for (code, f) in pairs { flags.insert(f); post(keyEvent(code, down: true, flags: flags)) }
        if let code = c.code {
            post(keyEvent(code, down: true, flags: flags))
            if hold > 0 { try? await sleep(hold) }
            post(keyEvent(code, down: false, flags: flags))
        } else if let ch = c.char {
            unicode(ch, flags: flags)
        }
        for (code, f) in pairs.reversed() { flags.remove(f); post(keyEvent(code, down: false, flags: flags)) }
        if !dryRun { try? await Task.sleep(nanoseconds: 12_000_000) }
    }

    func unicode(_ s: String, flags: CGEventFlags = []) {
        let u = Array(s.utf16)
        for d in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: d)
            u.withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: $0.baseAddress) }
            e?.flags = flags
            post(e)
        }
    }

    // MARK: apps and links

    /// Installed apps: lower-case name or short name -> bundle URL. Built once, off the main thread.
    var appIndex: [String: URL] = [:]
    var prepared: Set<String> = []

    func buildAppIndex() {
        DispatchQueue.global(qos: .utility).async {
            var idx: [String: URL] = [:]
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                        home + "/Applications", "/System/Library/CoreServices/Applications"]
            for d in dirs {
                for f in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".app") {
                    let name = String(f.dropLast(4)).lowercased()
                    let url = URL(fileURLWithPath: d + "/" + f)
                    if idx[name] == nil { idx[name] = url }
                    for pre in ["google ", "microsoft ", "adobe ", "apple "] where name.hasPrefix(pre) {
                        let short = String(name.dropFirst(pre.count))
                        if short.count >= 4, idx[short] == nil { idx[short] = url }
                    }
                }
            }
            DispatchQueue.main.async { self.appIndex = idx; Log.write("app index: \(idx.count) names") }
        }
    }

    func running(_ url: URL) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL }
    }

    /// The app the words ask to open ("open the calculator", "switch to Chrome"), if it is installed.
    func appNamed(in speech: String) -> (String, URL)? {
        guard !appIndex.isEmpty else { return nil }
        let t = " " + speech.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ") + " "
        for verb in [" open ", " launch ", " start ", " switch to ", " go to ", " bring up ", " show me ", " use "] {
            var from = t.startIndex
            while let r = t.range(of: verb, range: from..<t.endIndex) {
                var rest = String(t[r.upperBound...])
                for art in ["up ", "the ", "my ", "app "] where rest.hasPrefix(art) { rest = String(rest.dropFirst(art.count)) }
                // The longest installed name that starts the rest of the sentence, on a word boundary.
                let hit = appIndex.keys.filter { rest.hasPrefix($0 + " ") }.max { $0.count < $1.count }
                if let hit, let url = appIndex[hit] { return (hit, url) }
                from = r.upperBound
            }
        }
        return nil
    }

    /// While the user still talks: start a named app in the background, without taking the focus.
    /// This only prepares. It is safe to do on words that are not final, because nothing is typed or clicked.
    func prepare(for speech: String) {
        guard !dryRun, !fakeShots, let (name, url) = appNamed(in: speech), !prepared.contains(name) else { return }
        prepared.insert(name)
        guard running(url) == nil else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false; cfg.addsToRecentItems = false
        Log.write("prepare: starting \(name) in the background")
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
            if let err { Log.write("prepare failed: \(err.localizedDescription)") }
        }
    }

    /// Opens or switches to an app by name and returns when it is frontmost and ready for keys (at most 4 s).
    func openApp(_ name: String) async throws -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !n.contains("/") else { throw ToolFail("Give the app name only, e.g. Calculator.") }
        note("Opening \(n)")
        if dryRun { trace.append("open \(n)"); return "\(n) is frontmost (dry run)." }
        let key = n.lowercased().replacingOccurrences(of: ".app", with: "")
        let t0 = Date()
        let byName = NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && ($0.localizedName?.lowercased() ?? "") == key }
        if let url = appIndex[key] ?? byName?.bundleURL {
            // A launch that started while the user talked may still be in progress.
            let before = running(url)
            if let r = before { while !r.isFinishedLaunching && Date().timeIntervalSince(t0) < 4 { try? await Task.sleep(nanoseconds: 10_000_000) } }
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            while Date().timeIntervalSince(t0) < 4 {
                if let f = NSWorkspace.shared.frontmostApplication, f.bundleURL?.standardizedFileURL == url.standardizedFileURL {
                    // A new launch: wait until its window stops drawing, or keys get lost.
                    let age = (app ?? f).launchDate.map { Date().timeIntervalSince($0) } ?? 0
                    if before == nil || age < 1.0 { await settle(cap: 0.8) }
                    Log.write(String(format: "open_app %@: frontmost in %.2fs (was running: %@)", n, Date().timeIntervalSince(t0), before == nil ? "no" : "yes"))
                    return "\(f.localizedName ?? n) is open and frontmost."
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        // Unknown name: let the system find it.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", n]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        while p.isRunning { try? await Task.sleep(nanoseconds: 20_000_000) }
        if p.terminationStatus != 0 { throw ToolFail("No app named \(n) is on this Mac. If it is a website or a web game, use open_url, or switch to the browser tab that shows it. Do not search the App Store and do not install anything.") }
        let t1 = Date()
        while Date().timeIntervalSince(t1) < 4 {
            if let f = NSWorkspace.shared.frontmostApplication,
               (f.localizedName?.lowercased() ?? "").contains(key) || (f.bundleURL?.lastPathComponent.lowercased() ?? "").contains(key) {
                await settle(cap: 0.8)     // a new launch: wait until its window stops drawing, or keys get lost
                return "\(f.localizedName ?? n) is open and frontmost."
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return "\(n) was launched but is not frontmost yet. Take a screenshot to check."
    }

    /// Opens a web address in the default browser (a new tab) and returns when the page has stopped drawing (at most 5 s).
    func openURL(_ text: String) async throws -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Executor.webURL(text) else { throw ToolFail("Give a full https:// address.") }
        note("Opening \(url.host ?? "link")")
        magic?.say("↗︎  " + (url.host ?? "link"))
        if dryRun { trace.append("url \(t)"); return "Opened \(url.host ?? t) (dry run)." }
        let t0 = Date()
        if Executor.gmailCompose(url) { return try await gmailDraft(url, t0: t0) }
        // The browser's window title tells when the new page has arrived; then the screen must stand still.
        let browser = NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { running($0) }
        let before = browser.flatMap { Executor.windowTitle(pid: $0.processIdentifier) }
        guard NSWorkspace.shared.open(url) else { throw ToolFail("The browser did not open this address.") }
        lastInputAt = Date()
        if let b = browser ?? NSWorkspace.shared.urlForApplication(toOpen: url).flatMap({ running($0) }) {
            var changed = false
            while Date().timeIntervalSince(t0) < 4 && !stopped {
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard let now = Executor.windowTitle(pid: b.processIdentifier) else { break }
                if now != before { changed = true }
                if changed && !Executor.loadingTitle(now, host: url.host ?? "") { break }
            }
            Log.write(String(format: "open_url: page title after %.2fs", Date().timeIntervalSince(t0)))
            await settle(cap: 3, frames: 6, minTime: 0.3)
        } else {
            await settle(cap: 5, frames: 4, minTime: 0.5)
        }
        Log.write(String(format: "open_url %@: loaded in %.2fs", url.host ?? "", Date().timeIntervalSince(t0)))
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "the browser"
        return "Opened in \(front). The page has loaded."
    }

    /// True when the active keyboard layout is US or ABC, so US key codes give the right characters.
    func usLayout() -> Bool {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) else { return false }
        let id = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
        return ["com.apple.keylayout.US", "com.apple.keylayout.ABC", "com.apple.keylayout.USExtended",
                "com.apple.keylayout.British", "com.apple.keylayout.British-PC"].contains(id)
    }

    /// Types text one character per key event. On a US/ABC layout, ASCII characters use their real key code
    /// (apps such as Calculator read key codes). The Unicode string is always set too, so other apps get the right character.
    /// False when the words name an app to open and another app is in front: a "DONE" claim is then not believed.
    func frontMatches(speech: String) -> Bool {
        guard !dryRun, !fakeShots, let (_, url) = appNamed(in: speech) else { return true }
        return NSWorkspace.shared.frontmostApplication?.bundleURL?.standardizedFileURL == url.standardizedFileURL
    }

    /// The title of an app's focused window, read through accessibility (nil when the app gives none).
    static func windowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success, let win = w else { return nil }
        var t: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success else { return nil }
        return t as? String
    }

    /// A Gmail compose link fills a full-page message that Gmail does not keep as a draft (seen live, 15 Dec 2026).
    /// So the app opens Gmail's own new-message window instead and types the fields: that window saves itself as a draft.
    /// It types only when the address bar shows that the window exists; else it reports a failure and types nothing.
    func gmailDraft(_ link: URL, t0: Date) async throws -> String {
        let f = Executor.gmailFields(link)
        let target = URL(string: "https://mail.google.com/mail/u/\(f.account)/#inbox?compose=new")!
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: target) else { throw ToolFail("No browser to open Gmail.") }
        guard NSWorkspace.shared.open(target) else { throw ToolFail("The browser did not open Gmail.") }
        lastInputAt = Date()
        var ready = false
        var lastSeen = "", reads = 0
        var b: NSRunningApplication? = nil
        while Date().timeIntervalSince(t0) < 10 && !stopped {
            try? await Task.sleep(nanoseconds: 80_000_000)
            if b == nil { b = running(appURL) }
            guard let pid = b?.processIdentifier, let a = Executor.browserAddress(pid: pid) else { reads += 1; continue }
            lastSeen = a
            // The new-message window is there when the keyboard focus is in its To field (a combo box inside the page).
            if a.contains("mail.google.com"), a.contains("compose="), Executor.focusedRole(pid: pid) == "AXComboBox" { ready = true; break }
        }
        if !ready { Log.write("open_url: address bar last read: \(lastSeen.prefix(90)) (failed reads: \(reads), browser \(b?.localizedName ?? "nil") active=\(b?.isActive ?? false))") }
        guard ready, let br = b, br.isActive, !stopped else {
            Log.write("open_url: Gmail new-message window did not show in time, nothing typed")
            throw ToolFail("Gmail opened, but the new message window did not show in time. Nothing is filled in and nothing is sent. Look at the screen; if the window is there, click its fields and type.")
        }
        await settle(cap: 1.0, frames: 3, minTime: 0.2)
        // The cursor starts in the To field. Tab goes to the subject, then to the text.
        guard let tab = parseCombo("tab"), br.isActive,
              let now = Executor.browserAddress(pid: br.processIdentifier), now.contains("mail.google.com"), now.contains("compose="),
              Executor.focusedRole(pid: br.processIdentifier) == "AXComboBox" else {
            throw ToolFail("Gmail opened a new message window, but it lost the focus. Nothing is filled in. Look at the screen and fill in the fields.")
        }
        // Only a full address is typed: with a bare name, Gmail's suggestion list could put in the wrong person.
        let fullAddress = f.to.contains("@") && !f.to.contains(" ")
        if fullAddress { await typeText(f.to); try? await Task.sleep(nanoseconds: 200_000_000) }
        await press(tab); try? await Task.sleep(nanoseconds: 150_000_000)
        if !f.subject.isEmpty { await typeText(f.subject); try? await Task.sleep(nanoseconds: 100_000_000) }
        await press(tab); try? await Task.sleep(nanoseconds: 150_000_000)
        if !f.body.isEmpty { await typeText(f.body) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        Log.write(String(format: "open_url: Gmail draft typed into the new message window after %.2fs", Date().timeIntervalSince(t0)))
        if f.hasCopies {
            throw ToolFail("Gmail has a new message window with the recipient, subject and text typed in, but Cc and Bcc are NOT filled in. Add them on the screen. Nothing is sent.")
        }
        if !f.to.isEmpty && !fullAddress {
            throw ToolFail("Gmail has a new message window with the subject and text typed in, but the recipient is NOT filled in: \"\(f.to)\" is not a full email address. Ask the user for the address, or pick the person on the screen. Nothing is sent.")
        }
        return "Gmail (\(br.localizedName ?? "browser")) has a new message window. Tayyar typed the recipient, subject and text into it, and Gmail keeps it as a draft by itself. It is not sent."
    }

    struct GmailFields { var to = "", subject = "", body = "", account = "0", hasCopies = false }

    /// The fields of a Gmail compose link. "+" means a space, as in web forms.
    static func gmailFields(_ url: URL) -> GmailFields {
        var f = GmailFields()
        let parts = url.path.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(of: "u"), i + 1 < parts.count, Int(parts[i + 1]) != nil { f.account = parts[i + 1] }
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? [] {
            let v = (item.value ?? "").replacingOccurrences(of: "+", with: "%20").removingPercentEncoding ?? ""
            switch item.name.lowercased() {
            case "to": f.to = v.replacingOccurrences(of: "\n", with: " ")
            case "su", "subject": f.subject = v.replacingOccurrences(of: "\n", with: " ")
            case "body": f.body = v
            case "cc", "bcc": if !v.isEmpty { f.hasCopies = true }
            default: break
            }
        }
        return f
    }

    /// The role of the element that has the keyboard focus in this app.
    static func focusedRole(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f) == .success, let el = f else { return nil }
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el as! AXUIElement, kAXRoleAttribute as CFString, &r) == .success else { return nil }
        return r as? String
    }

    /// The text in the browser's address field: the first text field inside the toolbar of the focused window.
    static func browserAddress(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success, let win = w else { return nil }
        func role(_ e: AXUIElement) -> String {
            var r: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &r) == .success ? (r as? String ?? "") : ""
        }
        func kids(_ e: AXUIElement) -> [AXUIElement] {
            var k: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &k) == .success ? (k as? [AXUIElement] ?? []) : []
        }
        // Level by level to the toolbar (the tab strip can hold hundreds of items), never into the page itself.
        var level: [AXUIElement] = [win as! AXUIElement]
        var toolbars: [AXUIElement] = []
        var seen = 0
        for _ in 0..<9 {
            var next: [AXUIElement] = []
            for e in level {
                seen += 1
                if seen > 1500 { break }
                let r = role(e)
                if r == "AXToolbar" { toolbars.append(e); continue }
                if r == "AXWebArea" || r == "AXTabGroup" || r == "AXOutline" || r == "AXList" { continue }
                next.append(contentsOf: kids(e))
            }
            if !toolbars.isEmpty || next.isEmpty { break }
            level = next
        }
        func field(_ e: AXUIElement, depth: Int) -> String? {
            let r = role(e)
            if r == "AXTextField" || r == "AXComboBox" {
                var v: CFTypeRef?
                if AXUIElementCopyAttributeValue(e, kAXValueAttribute as CFString, &v) == .success, let s = v as? String { return s }
            }
            guard depth < 4 else { return nil }
            for k in kids(e) { if let s = field(k, depth: depth + 1) { return s } }
            return nil
        }
        for t in toolbars { if let s = field(t, depth: 0) { return s } }
        return nil
    }

    /// The one place that reads an address for open_url: trimmed, http or https only, with a host. Nil for anything else.
    static func webURL(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: t), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// True for any Gmail address that carries a query or a compose fragment. Such a link can open (and save) a message,
    /// so it never runs on half a sentence.
    static func gmailAction(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), h == "mail.google.com" || h.hasSuffix(".mail.google.com") else { return false }
        return !(url.query ?? "").isEmpty || (url.fragment ?? "").lowercased().contains("compose")
    }

    /// A Gmail link that opens a new message with fields filled in.
    static func gmailCompose(_ url: URL) -> Bool {
        guard url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "mail.google.com", let q = url.query?.lowercased() else { return false }
        return q.contains("view=cm") || (q.contains("fs=1") && (q.contains("su=") || q.contains("body=") || q.contains("to=")))
    }

    /// True when the app's focused window shows a sheet (for example a save panel).
    static func hasSheet(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success, let win = w else { return false }
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(win as! AXUIElement, kAXRoleAttribute as CFString, &role) == .success, (role as? String) == "AXSheet" { return true }
        var kids: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win as! AXUIElement, kAXChildrenAttribute as CFString, &kids) == .success, let list = kids as? [AXUIElement] else { return false }
        return list.contains { k in
            var r: CFTypeRef?
            return AXUIElementCopyAttributeValue(k, kAXRoleAttribute as CFString, &r) == .success && (r as? String) == "AXSheet"
        }
    }

    /// True while a browser tab still shows a placeholder title (the address, "Untitled", "New Tab", "Loading").
    static func loadingTitle(_ title: String, host: String) -> Bool {
        let t = title.lowercased()
        let h = host.lowercased().replacingOccurrences(of: "www.", with: "")
        return t.isEmpty || t.hasPrefix("untitled") || t.hasPrefix("new tab") || t.hasPrefix("loading") || t.hasPrefix("about:blank")
            || t.hasPrefix("http") || (!h.isEmpty && (t.hasPrefix(h) || t.hasPrefix("www." + h)))
    }

    func frontName() -> String { dryRun || fakeShots ? "unknown" : (NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown") }

    /// A sum typed into Calculator without "=" shows no result. Add the "=".
    static func calcFix(_ t: String, frontBundle: String?) -> String {
        guard frontBundle == "com.apple.calculator", t.count >= 3, !t.contains("="), !t.contains("\n"),
              t.contains(where: { "+-*/x×÷^".contains($0) }), let l = t.last, l.isNumber || l == ")" || l == "%",
              t.allSatisfy({ $0.isNumber || " +-*/x×÷^.,()%".contains($0) }) else { return t }
        return t + "="
    }

    func typeText(_ t: String) async {
        if dryRun { trace.append("type \(t)") }
        if t.count > 80 { await paste(t); return }
        let us = dryRun ? true : usLayout()
        for ch in t {
            if ch == "\n" || ch == "\r\n" { await press(KeyCombo(code: 36, label: "return")); continue }
            if ch == "\t" { await press(KeyCombo(code: 48, label: "tab")); continue }
            let s = String(ch)
            if us, let (code, shift) = usKey(for: ch) {
                let f: CGEventFlags = shift ? .maskShift : []
                for d in [true, false] {
                    let e = keyEvent(code, down: d, flags: f)
                    let u = Array(s.utf16)
                    u.withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: $0.baseAddress) }
                    post(e)
                }
            } else {
                unicode(s)
            }
            if !dryRun { try? await Task.sleep(nanoseconds: 3_000_000) }
        }
    }

    /// Long text goes through the clipboard (fast, safe for Arabic). The old clipboard comes back after.
    var pendingRestore: (items: [[(NSPasteboard.PasteboardType, Data)]], task: Task<Void, Never>)?

    func paste(_ t: String) async {
        let pb = NSPasteboard.general
        // If an earlier restore is still pending, keep its saved items (the user's real clipboard).
        let saved: [[(NSPasteboard.PasteboardType, Data)]]
        if let p = pendingRestore { p.task.cancel(); saved = p.items; pendingRestore = nil } else {
            saved = (pb.pasteboardItems ?? []).map { item in
                item.types.compactMap { ty in item.data(forType: ty).map { (ty, $0) } }
            }
        }
        if !dryRun { pb.clearContents(); pb.setString(t, forType: .string) }
        let ours = pb.changeCount
        await press(KeyCombo(flags: .maskCommand, modCodes: [55], code: 9, label: "cmd+v"))
        if dryRun { return }
        // Restore later, without blocking the next action. Skip it if someone else changed the clipboard meanwhile.
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.pendingRestore = nil
            guard pb.changeCount == ours else { return }
            pb.clearContents()
            let items: [NSPasteboardItem] = saved.map { pairs in
                let it = NSPasteboardItem(); for (ty, d) in pairs { it.setData(d, forType: ty) }; return it
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
        pendingRestore = (saved, task)
    }

    /// After a stop: release the mouse button and every modifier.
    func releaseAll() {
        let wasDry = dryRun; dryRun = false; defer { dryRun = wasDry }
        if mouseIsDown { post(mouse(.leftMouseUp, at: cursor(), flags: [])); mouseIsDown = false }
        for code: CGKeyCode in [55, 56, 58, 59, 63] { post(keyEvent(code, down: false, flags: [])) }
    }

    // MARK: screen

    var filterCache: (SCContentFilter, Date)?
    var lastInputAt = Date.distantPast
    var calcHasResult = false        // the last thing typed into Calculator was a sum that ended in "="

    func currentFilter() async throws -> SCContentFilter {
        if let (f, t) = filterCache, Date().timeIntervalSince(t) < 60 { return f }
        do {
            let content: SCShareableContent
            do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
            catch { throw ToolFail("Screen capture is not allowed. Grant Screen Recording to Tayyar.") }
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
                throw ToolFail("No display found.")
            }
            let me = ProcessInfo.processInfo.processIdentifier
            let mine = content.applications.filter { $0.processID == me }
            let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            filterCache = (filter, Date())
            return filter
        }
    }

    func capture(region: CGRect?) async throws -> String {
        if fakeShots { return Executor.placeholderJPEG(w: region == nil ? shotW : 200, h: region == nil ? shotH : 120) }
        let filter = try await currentFilter()
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = true
        if let r = region {
            cfg.sourceRect = r
            let s = min(Double(shotW) / r.width, Double(shotH) / r.height)
            cfg.width = max(1, Int(r.width * s)); cfg.height = max(1, Int(r.height * s))
        } else {
            cfg.width = shotW; cfg.height = shotH
        }
        var img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        // Settle: right after an input, take frames until two match (cap 1.2 s after the input). This replaces fixed waits.
        if !dryRun {
            var prev = Executor.thumb(img)
            while Date().timeIntervalSince(lastInputAt) < 0.8 {
                try? await Task.sleep(nanoseconds: 70_000_000)
                let next = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                let t = Executor.thumb(next)
                img = next
                if Executor.same(prev, t) { break }
                prev = t
            }
        }
        if let m = magic, !m.strokes.isEmpty {
            img = drawInk(m.strokes, on: img, region: region ?? CGRect(origin: .zero, size: screen.size))
        }
        guard let data = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else {
            throw ToolFail("Could not encode the screenshot.")
        }
        return data.base64EncodedString()
    }

    /// Returns when `frames` screen frames in a row, 70 ms apart, look the same (and at least minTime has passed), or after cap seconds.
    /// A page load needs more equal frames than an app window: a blank page between two loads also stands still.
    func settle(cap: Double, frames: Int = 2, minTime: Double = 0) async {
        let t0 = Date()
        guard let f = try? await currentFilter() else { try? await sleep(min(cap, 0.3)); return }
        let c = SCStreamConfiguration(); c.width = 256; c.height = 160; c.showsCursor = false
        var prev: [UInt8]? = nil
        var equal = 1
        while Date().timeIntervalSince(t0) < cap && !stopped {
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: f, configuration: c) {
                let t = Executor.thumb(img)
                if let p = prev, Executor.same(p, t) { equal += 1 } else { equal = 1 }
                if equal >= frames && Date().timeIntervalSince(t0) >= minTime { break }
                prev = t
            }
            try? await Task.sleep(nanoseconds: 70_000_000)
        }
        Log.write(String(format: "settled in %.2fs", Date().timeIntervalSince(t0)))
    }

    /// A 64x40 grey thumbnail, to compare two frames.
    static func thumb(_ img: CGImage) -> [UInt8] {
        let w = 64, h = 40
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return px
    }

    /// True when two thumbnails differ only a little (a blinking caret or cursor).
    static func same(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff = 0
        for i in 0..<a.count { diff += abs(Int(a[i]) - Int(b[i])) }
        return diff < a.count * 2 / 10        // mean difference under 0.2 grey level
    }

    static func placeholderJPEG(w: Int, h: Int) -> String {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let data = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
        return data.base64EncodedString()
    }
}
