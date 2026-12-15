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
    }

    // MARK: entry

    func run(_ name: String, _ input: [String: Any]) async throws -> ToolOut {
        if stopped { throw ToolFail("Stopped by the user.") }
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
            guard let t = input["text"] as? String else { throw ToolFail("type needs text.") }
            note("Typing “\(t.prefix(40))”")
            magic?.say("⌨︎  " + String(t.prefix(60)))
            await typeText(t)
            return .text("OK")
        case "key":
            guard let t = input["text"] as? String, let combo = parseCombo(t) else {
                throw ToolFail("Unknown key or combo: \(input["text"] ?? ""). Use names like cmd+t, return, tab, escape, up.")
            }
            let n = Int(max(1, min(100, num(input["repeat"] ?? 1) ?? 1)))
            note("Key \(t)")
            magic?.say(prettyKeys(t) + (n > 1 ? "  ×\(n)" : ""))
            for _ in 0..<n { await press(combo) }
            return .text("OK")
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
        guard let a = input[key] else { return nil }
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

    /// Opens or switches to an app by name and returns when it is frontmost (at most 4 s).
    func openApp(_ name: String) async throws -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !n.contains("/") else { throw ToolFail("Give the app name only, e.g. Calculator.") }
        note("Opening \(n)")
        if dryRun { trace.append("open \(n)"); return "\(n) is frontmost (dry run)." }
        let key0 = n.lowercased().replacingOccurrences(of: ".app", with: "")
        // Already running: bring it to the front, no new process.
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && ($0.localizedName?.lowercased() ?? "") == key0 }) {
            app.activate()
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 1.5 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                    return "\(app.localizedName ?? n) is open and frontmost."
                }
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", n]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        while p.isRunning { try? await Task.sleep(nanoseconds: 20_000_000) }
        if p.terminationStatus != 0 { throw ToolFail("No app named \(n). Try Spotlight instead.") }
        let key = n.lowercased().replacingOccurrences(of: ".app", with: "")
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 4 {
            if let f = NSWorkspace.shared.frontmostApplication,
               (f.localizedName?.lowercased() ?? "").contains(key) || (f.bundleURL?.lastPathComponent.lowercased() ?? "").contains(key) {
                await settle(cap: 0.8)     // a new launch: wait until its window stops drawing, or keys get lost
                return "\(f.localizedName ?? n) is open and frontmost."
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return "\(n) was launched but is not frontmost yet. Take a screenshot to check."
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

    /// Returns when two screen frames 70 ms apart look the same, or after cap seconds.
    func settle(cap: Double) async {
        let t0 = Date()
        guard let f = try? await currentFilter() else { try? await sleep(min(cap, 0.3)); return }
        let c = SCStreamConfiguration(); c.width = 256; c.height = 160; c.showsCursor = false
        var prev: [UInt8]? = nil
        while Date().timeIntervalSince(t0) < cap && !stopped {
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: f, configuration: c) {
                let t = Executor.thumb(img)
                if let p = prev, Executor.same(p, t) { break }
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
