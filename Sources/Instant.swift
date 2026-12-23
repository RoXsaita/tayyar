import AppKit

/// Simple commands that need no model: they run in a few milliseconds.
/// The idea comes from Freefall (MIT); the rules here are Tayyar's own. A sentence with anything more in it goes to the model.
@MainActor final class Instant {
    enum Act: Equatable {
        case scroll(String, Double)
        case keys(String, String)            // combo, what to show
        case app(String)
        case url(String, String)
        case type(String)
        case volume(Int?)                    // change in percent, nil = mute on or off
        case click(Int, String)
        case again
        case stop
    }

    var last: (Act, Date)?

    static let browsers = ["com.google.Chrome", "com.apple.Safari", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser", "org.mozilla.firefox", "com.openai.atlas"]

    static let sites: [String: String] = [
        "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "my gmail": "https://mail.google.com", "my email": "https://mail.google.com",
        "google calendar": "https://calendar.google.com", "google drive": "https://drive.google.com", "google docs": "https://docs.google.com",
        "google maps": "https://www.google.com/maps", "instagram": "https://www.instagram.com", "tiktok": "https://www.tiktok.com",
        "facebook": "https://www.facebook.com", "linkedin": "https://www.linkedin.com", "github": "https://github.com", "google": "https://www.google.com",
    ]

    /// Lower case, no punctuation, no polite words.
    static func plain(_ s: String) -> String {
        var t = s.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" ? String($0) : " " }.joined().split(separator: " ").joined(separator: " ")
        var again = true
        while again {
            again = false
            for p in ["please ", "hey ", "ok ", "okay ", "um ", "uh ", "now ", "just ", "can you ", "could you ", "tayyar ", "hey tayyar ", "and ", "so "] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)); again = true }
            for p in [" please", " for me", " now", " thanks", " thank you", " quickly"] where t.hasSuffix(p) { t = String(t.dropLast(p.count)); again = true }
        }
        return t
    }

    static let numbers = ["one": 1.0, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "a": 1]

    /// The act for these words, or nil when the model must decide. `apps` holds installed app names in lower case.
    static func match(_ text: String, apps: Set<String>, bundle: String, els: [El]) -> Act? {
        let t = plain(text)
        guard !t.isEmpty else { return nil }
        if ["stop", "stop it", "cancel", "cancel that", "never mind", "nevermind", "forget it", "stop stop", "وقف", "خلص"].contains(t) { return .stop }
        if ["again", "do it again", "do that again", "one more time", "once more", "more", "a bit more", "a little more", "keep going", "and again"].contains(t) { return .again }

        if let m = t.wholeMatch(of: /(?:scroll|page|go|move) (up|down|left|right)(?: (a little|a bit|a little bit|a lot|slightly|more|some more|once|twice|all the way))?(?: (?:the|this) page)?/) {
            if m.1 == "left" || m.1 == "right", !t.hasPrefix("scroll") { return nil }
            let n: Double = switch m.2 { case "a little", "a bit", "a little bit", "slightly": 0.35; case "a lot": 3; case "twice": 2; default: 0.9 }
            if m.2 == "all the way" { return .scroll(String(m.1), 99) }
            return .scroll(String(m.1), n)
        }
        if let m = t.wholeMatch(of: /scroll (up|down) (\w+) (?:pages?|times?|screens?)/), let n = numbers[String(m.2)] ?? Double(m.2) { return .scroll(String(m.1), min(20, n)) }
        if t.wholeMatch(of: /(?:scroll|go|jump|take me)(?: back)?(?: up| down)? to the (?:very )?(top|bottom|end|start|beginning)(?: of (?:the|this) (?:page|document|list))?/) != nil {
            let up = t.contains("top") || t.contains("start") || t.contains("beginning")
            return .scroll(up ? "up" : "down", 99)
        }

        let web = browsers.contains { bundle.hasPrefix($0) }
        if web {
            let nav: [String: (String, String)] = [
                "go back": ("cmd+[", "Back"), "back": ("cmd+[", "Back"), "go forward": ("cmd+]", "Forward"),
                "next tab": ("ctrl+tab", "Next tab"), "go to the next tab": ("ctrl+tab", "Next tab"), "switch to the next tab": ("ctrl+tab", "Next tab"),
                "previous tab": ("ctrl+shift+tab", "Previous tab"), "last tab": ("ctrl+shift+tab", "Previous tab"), "go to the previous tab": ("ctrl+shift+tab", "Previous tab"),
                "new tab": ("cmd+t", "New tab"), "open a new tab": ("cmd+t", "New tab"), "open new tab": ("cmd+t", "New tab"),
                "close tab": ("cmd+w", "Close tab"), "close this tab": ("cmd+w", "Close tab"), "close the tab": ("cmd+w", "Close tab"),
                "reopen tab": ("cmd+shift+t", "Reopen tab"), "reopen the tab": ("cmd+shift+t", "Reopen tab"), "reopen the last tab": ("cmd+shift+t", "Reopen tab"), "bring back that tab": ("cmd+shift+t", "Reopen tab"),
                "reload": ("cmd+r", "Reload"), "refresh": ("cmd+r", "Reload"), "reload the page": ("cmd+r", "Reload"), "refresh the page": ("cmd+r", "Reload"), "refresh this page": ("cmd+r", "Reload"), "reload this page": ("cmd+r", "Reload"),
            ]
            if let n = nav[t] { return .keys(n.0, n.1) }
        }
        let any: [String: (String, String)] = [
            "undo": ("cmd+z", "Undo"), "undo that": ("cmd+z", "Undo"), "redo": ("cmd+shift+z", "Redo"), "copy": ("cmd+c", "Copy"), "copy that": ("cmd+c", "Copy"), "copy this": ("cmd+c", "Copy"),
            "paste": ("cmd+v", "Paste"), "paste it": ("cmd+v", "Paste"), "paste that": ("cmd+v", "Paste"), "select all": ("cmd+a", "Select all"), "select everything": ("cmd+a", "Select all"),
            "save": ("cmd+s", "Save"), "save it": ("cmd+s", "Save"), "save this": ("cmd+s", "Save"), "zoom in": ("cmd+plus", "Zoom in"), "zoom out": ("cmd+-", "Zoom out"),
            "full screen": ("ctrl+cmd+f", "Full screen"), "exit full screen": ("ctrl+cmd+f", "Full screen"), "minimize": ("cmd+m", "Minimise"), "minimize this": ("cmd+m", "Minimise"), "minimize the window": ("cmd+m", "Minimise"),
            "hide this": ("cmd+h", "Hide"), "press enter": ("return", "Return"), "press return": ("return", "Return"), "press escape": ("escape", "Esc"), "press tab": ("tab", "Tab"), "press space": ("space", "Space"),
            "take a screenshot": ("cmd+shift+3", "Screenshot"),
        ]
        if let n = any[t] { return .keys(n.0, n.1) }

        if let m = t.wholeMatch(of: /(?:turn )?(?:the )?(?:volume|sound) (up|down)(?: (?:a little|a bit))?/) { return .volume(m.1 == "up" ? 12 : -12) }
        if let m = t.wholeMatch(of: /turn (up|down) (?:the )?(?:volume|sound)/) { return .volume(m.1 == "up" ? 12 : -12) }
        if ["mute", "unmute", "mute the sound", "mute it", "unmute the sound"].contains(t) { return .volume(nil) }

        if let m = t.wholeMatch(of: /(?:open|launch|start|switch to|go to|bring up|show me|show)(?: up)?(?: the| my)? (.+?)(?: app| application| website)?/) {
            let n = String(m.1)
            if apps.contains(n) { return .app(n) }
            if let s = sites[n] { return .url(s, n) }
        }
        // "type ..." keeps the user's own words and capitals.
        if let r = text.range(of: #"^\s*(?i:type|dictate)[,:]?\s+"#, options: .regularExpression) {
            let w = String(text[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            let low = w.lowercased()
            if !w.isEmpty, ![" and send", " and press", " in the ", " then ", " into ", " and then", " to "].contains(where: { low.contains($0) }), !low.hasPrefix("a "), !low.hasPrefix("an ") { return .type(w) }
        }
        // "click Compose": only when one thing on the screen has exactly this name, and it is safe.
        if let m = t.wholeMatch(of: /(?:click|press|tap|hit|select)(?: on)?(?: the)? (.+?)(?: button| link| tab)?/) {
            let n = String(m.1)
            let hits = els.filter { $0.interactive && plain($0.label) == n && !$0.state.contains("disabled") }
            if hits.count == 1, case .free = Guard.label(hits[0].label, button: hits[0].role == "button") { return .click(hits[0].id, hits[0].label) }
        }
        return nil
    }

    /// Runs the act and returns the words to show.
    func run(_ a: Act, runner: Runner) async throws -> String {
        let said = try await act(a, runner: runner)
        if a != .again && a != .stop { last = (a, Date()) }      // only what worked can be repeated
        return said
    }
    /// "More" goes on with a scroll or the volume. It never types or opens a thing again.
    func canRepeat(_ words: String) -> Bool {
        guard let (l, at) = last, Date().timeIntervalSince(at) < 20 else { return false }
        if !words.contains("more") && !words.contains("keep") || words.contains("more time") || words.contains("once more") { return true }
        switch l { case .scroll, .volume(.some): return true; case .keys(let k, _): return k.contains("plus") || k == "cmd+-"; default: return false }
    }
    private func act(_ a: Act, runner: Runner) async throws -> String {
        let ex = runner.exec
        switch a {
        case .scroll(let d, let n):
            let f = runner.snap.pid == runner.front?.processIdentifier ? runner.snap.windowFrame : .zero
            await ex.scroll(d, pages: n, in: f)
            return "Scroll \(d)"
        case .keys(let k, let name): _ = try await runner.run(.key(k)); return name
        case .app(let n): _ = try await runner.run(.open(n)); return "\(runner.front?.localizedName ?? n) is open"
        case .url(let u, let n): _ = try await runner.run(.url(u)); return "Opening \(n)"
        case .type(let t): _ = try await runner.run(.type(t)); return "Typed"
        case .click(let i, let n): _ = try await runner.run(.click(.id(i), count: 1, right: false)); return "Clicked \(n)"
        case .volume(let d):
            let s = d.map { "set volume output volume ((output volume of (get volume settings)) + (\($0)))" } ?? "set volume output muted (not (output muted of (get volume settings)))"
            if ex.dryRun { ex.trace.append("volume"); return "Volume" }
            NSAppleScript(source: s)?.executeAndReturnError(nil)
            return d == nil ? "Mute on or off" : d! > 0 ? "Volume up" : "Volume down"
        case .again:
            guard let (l, at) = last, Date().timeIntervalSince(at) < 20 else { throw ToolFail("There is nothing to repeat.") }
            return try await run(l, runner: runner)
        case .stop: return "Stopped"
        }
    }
}
