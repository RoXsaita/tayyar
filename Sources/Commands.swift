import AppKit
import Carbon

/// One step, as the model writes it: one line of text.
enum Cmd: Equatable {
    enum Target: Equatable { case id(Int), xy(Double, Double) }
    case open(String)
    case url(String)
    case click(Target, count: Int, right: Bool)
    case press(String)                   // click by name
    case attach(String)                  // "new", or a path that the user said
    case set(Int, String)
    case type(String)
    case key(String)
    case hold([String], Double?)
    case release([String])
    case wait(Double)
    case menu([String])
    case scroll(String, Double, Int?)
    case drag(Target, Target)
    case window(Int, String)
    case find(String)
    case read(String)
    case look
    case point(Int, String)
    case confirm(String)
    case ask(String)
    case say(String)
    case ignore                          // open microphone: the words were not for Tayyar

    /// Reads one line. Throws a reason that the model can use.
    static func parse(_ line: String) throws -> Cmd {
        let l = line.trimmingCharacters(in: .whitespaces)
        let verb = String(l.prefix { !$0.isWhitespace }).lowercased()
        let rest = String(l.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces)
        let words = rest.split(whereSeparator: \.isWhitespace).map(String.init)
        func target(_ s: String) throws -> Target {
            if let i = elID(s) { return .id(i) }
            let n = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard n.count == 2 else { throw ToolFail("\(s) is not an id such as e12 or a point such as 400,300.") }
            return .xy(n[0], n[1])
        }
        func needText() throws -> String {
            let t = unquote(rest)
            guard !t.isEmpty else { throw ToolFail("\(verb) needs text.") }
            return t
        }
        switch verb {
        case "open": return .open(try needText())
        case "url": return .url(try needText())
        case "click", "double", "right", "triple":
            guard let w = words.first else { throw ToolFail("\(verb) needs an id.") }
            if verb == "click", rest.hasPrefix("\"") { return .press(try needText()) }
            let t = words.count == 2 && Double(words[0]) != nil ? Target.xy(Double(words[0])!, Double(words[1]) ?? 0) : try target(w)
            return .click(t, count: verb == "double" ? 2 : verb == "triple" ? 3 : 1, right: verb == "right")
        case "clickxy":
            let n = rest.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            guard n.count == 2 else { throw ToolFail("clickxy needs x and y.") }
            return .click(.xy(n[0], n[1]), count: 1, right: false)
        case "set":
            guard let w = words.first, let i = elID(w) else { throw ToolFail("set needs an id and a text.") }
            return .set(i, unquote(String(rest.dropFirst(w.count)).trimmingCharacters(in: .whitespaces)))
        case "attach": return .attach(try needText())
        case "type": return .type(try needText())
        case "key", "keys", "press": return .key(try needText())
        case "hold", "release":
            // "up left 0.8", "up+left for 2 seconds", "up": the last number after a key is the time.
            var k = unquote(rest).lowercased().split(whereSeparator: { $0 == " " || $0 == "+" || $0 == "," }).map(String.init).filter { !["for", "and", "second", "seconds", "sec", "keys", "key"].contains($0) }
            if k.count > 2, k.last == "s", Double(k[k.count - 2]) != nil { k.removeLast() }
            if verb == "release" { return .release(k == ["all"] ? [] : k) }
            var secs: Double?
            if k.count > 1, let l = k.last, let v = Double(l.hasSuffix("s") ? String(l.dropLast()) : l) { secs = v; k.removeLast() }
            guard !k.isEmpty else { throw ToolFail("hold needs a key, such as hold up.") }
            if let v = secs, !(v > 0) { throw ToolFail("hold needs a time above 0.") }
            return .hold(k, secs)
        case "wait":
            guard let w = words.first, let v = Double(w.hasSuffix("s") ? String(w.dropLast()) : w), v > 0 else { throw ToolFail("wait needs a number of seconds.") }
            return .wait(v)
        case "menu": return .menu(try needText().split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) })
        case "scroll":
            guard let d = words.first?.lowercased(), ["up", "down", "left", "right"].contains(d) else { throw ToolFail("scroll needs up, down, left or right.") }
            return .scroll(d, words.dropFirst().compactMap(Double.init).first ?? 1, words.dropFirst().compactMap(elID).first)
        case "drag":
            guard words.count >= 2 else { throw ToolFail("drag needs two places.") }
            return .drag(try target(words[0]), try target(words[1]))
        case "window":
            guard words.count >= 2, let i = Int(words[0].drop { !$0.isNumber }) else { throw ToolFail("window needs an id such as w2 and a place.") }
            return .window(i, words[1].lowercased())
        case "find": return .find(try needText())
        case "read": return .read(rest.isEmpty ? "" : unquote(rest))
        case "look": return .look
        case "point":
            guard let w = words.first, let i = elID(w) else { throw ToolFail("point needs an id.") }
            return .point(i, unquote(String(rest.dropFirst(w.count)).trimmingCharacters(in: .whitespaces)))
        case "confirm": return .confirm(try needText())
        case "ask": return .ask(try needText())
        case "say": return .say(try needText())
        case "ignore": return .ignore
        default: throw ToolFail("There is no command \(verb).")
        }
    }

    static func elID(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "#[]"))
        guard t.lowercased().hasPrefix("e"), let i = Int(t.dropFirst()) else { return nil }
        return i
    }

    /// From the first quote to the last one, so quotes inside a text are fine. \n, \t and \" work inside.
    static func unquote(_ s: String) -> String {
        guard s.count >= 2, let a = s.firstIndex(of: "\""), a == s.startIndex, let b = s.lastIndex(of: "\""), b > a else { return s }
        var out = "", esc = false
        for c in s[s.index(after: a)..<b] {
            if esc { out.append(c == "n" ? "\n" : c == "t" ? "\t" : c); esc = false }
            else if c == "\\" { esc = true } else { out.append(c) }
        }
        return out
    }

    /// Only these may leave the screen as it was.
    var isAction: Bool {
        switch self { case .find, .read, .look, .point, .confirm, .ask, .say, .ignore: return false; default: return true }
    }
}

/// The safety rules that do not depend on the model.
enum Guard {
    enum Level { case free, countdown(String), never(String); var isFree: Bool { if case .free = self { return true }; return false } }

    static let pay = ["kup", "kupuję", "zapłać", "płacę", "zapłacę", "zamawiam", "przelej", "ادفع", "الدفع", "دفع", "اشتر", "اشتري", "شراء", "buy", "pay", "purchase", "place order", "place your order", "checkout", "check out", "order now", "subscribe and pay", "confirm payment", "transfer", "send money", "buy now", "complete order", "complete purchase", "confirm order", "confirm purchase", "submit order", "place bid", "bid now", "confirm bid", "donate"]
    /// Only as the whole label: "Order history" is free.
    static let payExact: Set<String> = ["order", "bid", "bestellen", "commander", "ordina", "pedir"]
    static let risky = ["send", "post", "publish", "submit", "delete", "remove", "erase", "empty", "discard", "unsubscribe", "sign out", "log out",
                        "move to trash", "move to bin", "trash", "bin", "kosz", "papierkorb", "corbeille", "papelera", "cestino", "سلة المهملات", "tweet", "deploy", "merge", "invite", "share now", "schedule send", "archive repository", "subscribe", "run script", "uninstall", "reset", "sign in", "log in", "sign up", "create account", "continue with google", "continue with apple", "allow", "authorize", "authorise", "grant access", "call", "start call", "video call", "facetime", "تسجيل الدخول", "السماح", "اتصال", "إرسال", "حذف", "نشر",
                        "book now", "complete booking", "confirm booking", "usuń", "skasuj", "wyślij", "opublikuj", "publikuj", "udostępnij", "zaloguj", "wyloguj", "zezwól", "zadzwoń", "zaproś", "odinstaluj", "احذف", "مسح", "امسح", "ارسال", "ارسل", "أرسل", "انشر", "سماح", "تسجيل الخروج"]
    /// On a real button these count at any place: "Confirm and pay", "Permanently delete".
    static let payAnywhere: Set<String> = ["buy", "pay", "purchase", "checkout", "kup", "kupuję", "zapłać", "płacę", "zapłacę", "zapłaty", "ادفع", "الدفع", "دفع", "اشتر", "اشتري", "شراء", "الشراء",
                                           "kaufen", "bezahlen", "zahlungspflichtig", "acheter", "payer", "comprar", "pagar", "acquista", "paga"]
    static let riskyAnywhere: Set<String> = ["send", "publish", "delete", "erase", "remove", "wyślij", "opublikuj", "usuń", "skasuj", "إرسال", "ارسال", "ارسل", "أرسل", "حذف", "احذف", "نشر", "انشر",
                                             "senden", "absenden", "löschen", "veröffentlichen", "envoyer", "supprimer", "publier", "enviar", "eliminar", "borrar", "publicar", "invia", "elimina", "pubblica"]
    /// These open a box to write in, or send what is written in it. They count when text was written and not sent yet.
    static let afterText: Set<String> = ["reply", "reply all", "comment", "add comment", "odpowiedz", "skomentuj", "dodaj komentarz", "antworten", "kommentieren", "répondre", "commenter", "responder", "comentar", "rispondi", "commenta", "رد", "الرد", "تعليق", "علق"]
    static func sendsText(_ t: String) -> Bool { afterText.contains(t.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)) }

    /// Addresses that Tayyar opens at once: the front page of any site, these sites, and a site that the user named.
    /// Anything else gets a countdown: a page that fools the model could send what is on the screen away in a link.
    static let knownHosts: Set<String> = ["www.google.com", "google.com", "maps.google.com", "mail.google.com", "calendar.google.com", "drive.google.com", "www.youtube.com", "youtube.com", "music.youtube.com", "www.bing.com", "duckduckgo.com", "en.wikipedia.org", "maps.apple.com", "github.com", "www.amazon.com", "x.com", "www.reddit.com", "open.spotify.com", "www.openstreetmap.org"]
    static func carriesData(_ u: URL, heard: String) -> Bool {
        let host = (u.host ?? "").lowercased(), words = heard.lowercased()
        guard u.user == nil, u.password == nil else { return true }
        if knownHosts.contains(host) {
            // These sites can pass a visitor on to another one.
            var rest = String(u.absoluteString.dropFirst((u.scheme?.count ?? 0) + 3)).lowercased()
            for _ in 0..<5 { guard let d = rest.removingPercentEncoding?.lowercased() else { return true }; if d == rest { break }; rest = d }      // what cannot be read counts
            let path = u.path.lowercased()
            if rest.split(whereSeparator: { "/?#".contains($0) }).contains(where: { $0 == "." || $0 == ".." }) { return true }      // "/x/../url" is "/url" for the browser
            return rest.contains("//") || rest.contains("http:") || rest.contains("https:") || rest.contains("\\") || rest.contains("%") && rest.contains("%2f")
                || ["/url", "/redirect", "/amp", "/l", "/l.php", "/ck", "/link", "/linkredirect", "/login", "/out", "/gp/redirect.html"].contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        // Only name.com, www.name.com or m.name.com: a longer name can carry data too, and name.github.io belongs to anybody.
        var p = host.split(separator: ".").map(String.init)
        if p.count > 2, ["www", "m", "en"].contains(p[0]) { p.removeFirst() }
        let two = p.count == 3 && p[2].count == 2 && ["co", "com", "org", "net", "gov", "ac"].contains(p[1])
        guard p.count == 2 || two, host.count <= 40 else { return true }
        if u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/" { return false }
        let said = Set(words.split(whereSeparator: { $0.isWhitespace || ",;:!?\"'()".contains($0) }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        if said.contains(host) || said.contains(p.joined(separator: ".")) { return false }
        // A name without its ending is enough only where a common word is long taken. notes.io or mail.xyz must be said in full.
        return !(p[0].count >= 3 && said.contains(p[0]) && ["com", "org", "net", "co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "co.jp", "co.nz", "com.jo", "com.pl"].contains(p.dropFirst().joined(separator: ".")))
    }
    static func pastes(_ t: String) -> Bool { ["paste", "wklej", "einsetzen", "einfügen", "coller", "pegar", "incolla", "لصق"].contains { t.lowercased().contains($0) } }
    /// Return in the address bar: does what stands there need a countdown? Words to search for do not. What looks like an address but cannot be read does.
    @MainActor static func opensAddress(_ t: String, heard: String) -> Bool {
        let v = t.trimmingCharacters(in: .whitespacesAndNewlines), low = v.lowercased()
        let head = String(low.prefix { !"/?#\\".contains($0) })
        guard !head.isEmpty else { return !v.isEmpty }
        let web = low.hasPrefix("http:") || low.hasPrefix("https:")
        if !web {
            // A scheme counts whatever follows it, also a space: "javascript: x". Only the search words that end in ":" are free.
            if let c = head.firstIndex(of: ":"), head[..<c].allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }), !["site", "intitle", "inurl", "filetype", "define", "cache", "related", "before", "after"].contains(String(head[..<c])) { return true }
            if head.contains(where: \.isWhitespace) { return false }          // "soup near me", "site:bbc.co.uk soup"
            if head.contains(":") || head.contains("@") { return true }      // javascript:, file:, a port, a name before the site
            guard head.contains(where: { ".。．｡".contains($0) }) else { return head.count < v.count }      // "a/b" can be a machine on this network
            let last = head.split(whereSeparator: { ".。．｡".contains($0) }).last ?? ""
            if last.allSatisfy(\.isNumber) { return head.split(separator: ".").count == 4 || head.count < v.count }      // 3.14 is a number
        }
        guard let u = Executor.webURL((web ? v : "https://" + v).replacingOccurrences(of: " ", with: "%20")) else { return true }
        return carriesData(u, heard: heard)
    }
    /// The first word of a button that runs what is written, in an app for scripts.
    static func runsScript(_ t: String) -> Bool { ["run", "play", "test", "build", "start", "execute", "uruchom", "تشغيل"].contains(t.lowercased().split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? "") }

    static func label(_ text: String, button: Bool = false) -> Level {
        let t = " " + text.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined().split(separator: " ").joined(separator: " ") + " "
        if button {
            let w = t.split(separator: " ").map(String.init)
            if w.count <= 8 {
                if w.contains(where: payAnywhere.contains) { return .never(text) }
                if w.contains(where: riskyAnywhere.contains) { return .countdown(text) }
            }
        }
        // A short label is a button. A long one is a row of text that only mentions the word.
        guard t.split(separator: " ").count <= 5 else { return .free }
        if payExact.contains(t.trimmingCharacters(in: .whitespaces)) { return .never(text) }
        for p in pay where t.hasPrefix(" " + p + " ") { return .never(text) }
        for r in risky where t.hasPrefix(" " + r + " ") { return .countdown(text) }
        return .free
    }

    static func worst(_ labels: [String]) -> Level { worst(labels.map { Seen(text: $0, button: false) }) }
    /// A label on the screen, and whether it is on a real button.
    /// `page`: a link that only opens another page, such as "Post" on X that opens the box to write in.
    struct Seen: Equatable {
        var text: String, button: Bool, page = false
        /// Only these exact names. "Pay and send" or "Send invite" on a link is never free.
        var opensBox: Bool { page && !button && ["post", "new post", "tweet"].contains(text.lowercased().trimmingCharacters(in: .whitespaces)) }
    }
    static func worst(_ labels: [Seen]) -> Level {
        var out = Level.free
        for l in labels { switch label(l.text, button: l.button) { case .never(let w): return .never(w); case .countdown(let w): if !l.opensBox { out = .countdown(w) }; case .free: break } }
        return out
    }

    /// The kind of a risky step. A countdown for "Send the email" does not cover a Delete button.
    static func kind(_ s: String) -> String? {
        let t = s.lowercased()
        if t.hasPrefix("open the address") { return "address" }      // the name of a site, such as washingtonpost, says nothing
        for (k, w) in [("delete", ["delet", "trash", "remov", "eras", "empty", "discard", " bin", "⌘⌫", "⌫", "⌦", "lösch", "supprim", "elimin", "borrar", "حذف", "usuń", "skasuj", "مسح"]), ("send", ["send", "post", "publish", "submit", "tweet", "repl", "comment", "senden", "envoy", "enviar", "publi", "veröffentl", "invia", "pubblica", "antwort", "répond", "respond", "rispond", "odpowied", "koment", "رد", "تعليق", "message", "share", "invite", "⌘↩", "⇧⌘d", "إرسال", "ارسال", "نشر", "wyślij", "publikuj", "udostępnij", "zaproś", "ارسل", "أرسل", "انشر"]),
                       ("run", ["run", "terminal", "command"]), ("access", ["sign in", "log in", "sign up", "account", "continue with", "allow", "authori", "access", "تسجيل الدخول", "سماح", "zaloguj", "zezwól"]), ("call", ["call", "facetime", "اتصال", "zadzwoń"])] where w.contains(where: { (" " + t).contains($0) }) { return k }
        return nil
    }
    static func sameKind(_ confirmed: String, _ step: String) -> Bool {
        guard let a = kind(step) else { return confirmed.lowercased().contains(step.lowercased().prefix(12)) }
        return kind(confirmed) == a
    }

    /// Apps and sites where Return in the message field sends the message to a person.
    static let chats: Set<String> = ["com.apple.MobileSMS", "net.whatsapp.WhatsApp", "com.tinyspeck.slackmacgap", "ru.keepcoder.Telegram", "com.tdesktop.Telegram", "com.hnc.Discord", "com.microsoft.teams2", "com.facebook.archon", "org.whispersystems.signal-desktop"]
    static let chatSites = ["web.whatsapp.com", "instagram.com/direct", "messenger.com", "facebook.com/messages", "linkedin.com/messaging", "app.slack.com", "web.telegram.org", "teams.microsoft.com", "discord.com/channels", "x.com/messages", "x.com/i/chat"]

    static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby"]
    /// Editors with a terminal inside. Return there gets the countdown too, because Tayyar cannot always tell the two apart.
    static let editors: Set<String> = ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed"]
    /// Apps where Command+R runs what is written.
    static let runners: Set<String> = ["com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts", "com.apple.dt.Xcode"]
    static func runsText(_ bundle: String) -> Bool { terminals.contains(bundle) || editors.contains(bundle) }
}

/// Runs commands on the Mac. Each action leaves a wait that the next one pays, so the last step of a task ends at once.
@MainActor final class Runner {
    let exec: Executor
    let reader: ScreenReader
    let hud: HUD
    var known: [Int: El] = [:]            // every element the model has seen in this conversation
    var snap = Snapshot()                 // the latest listing
    var holder: Holder { exec.holder }
    var stopped: Bool { get { exec.stopped } set { exec.stopped = newValue } }
    private var armed: String?                    // a confirm: its countdown runs right before the step that needs it, when the text is already there to read
    private var pass: String?                     // the countdown that the user let pass, while that one step runs
    private var sending: String?                  // this task sends something
    private var unsentAt = Date.distantPast       // when text was written that is not sent yet, also in an earlier task
    private var sentNow = false                   // the countdown for a send passed in this step; it counts as sent when the step worked
    private var unsent: Bool { Date().timeIntervalSince(unsentAt) < 600 }
    private var wrote = false { didSet { if wrote { unsentAt = Date() } } }      // text was written since the last countdown
    var isListening: () -> Bool = { false }       // the user is talking: a countdown waits
    var countdownSeconds = 3.0
    var countdownActive = false, countdownStopped = false
    /// An open microphone can hear a wrong word, so there a step that needs a countdown waits for a yes.
    var askFirst = false, askSeconds = 20.0
    private(set) var asking = false
    private var yes = false, askedAt = Date.distantFuture
    /// `at`: when he began to press or to speak. A yes that began before he could read the question belongs to something else.
    static let readTime = 0.8
    func answer(_ ok: Bool, at: Date = Date()) {
        guard asking else { return }
        if !ok { countdownStopped = true } else if at.timeIntervalSince(askedAt) >= Runner.readTime { yes = true } else { Log.write("a yes from before the question") }
    }
    var yesKey = "right ⌘"
    var onCountdown: (() -> Void)?                // tests
    private(set) var showing = ""                 // the words of the latest countdown
    var testFront: (() -> String)?                // tests
    var testFocus: (() -> ScreenReader.Focus?)?   // tests
    var heard = ""
    private var owed: Wait = .none
    var lastWasClick = false
    var image: String?                    // a picture that the model asked for

    enum Wait { case none, quick, page(pid_t?, String?, String), app }
    struct UserStopped: Error {}

    init(exec: Executor, reader: ScreenReader, hud: HUD) { self.exec = exec; self.reader = reader; self.hud = hud }

    func learn(_ s: Snapshot) { snap = s; for e in s.els { known[e.id] = e } }
    func forget() { known = [:]; snap = Snapshot(); owed = .none; begin() }
    /// A new task: nothing is confirmed.
    private(set) var started = Date()
    private var attached: [String] = []           // files that wait in the message: each countdown names them all, until the message is sent
    private var sendSeen = false                  // in this step the user let a countdown for a send pass
    func begin() { started = Date(); attached = []; armed = nil; pass = nil; sending = nil; wrote = false; cutShort = false }

    var front: NSRunningApplication? { exec.postTo.flatMap { NSRunningApplication(processIdentifier: $0) } ?? NSWorkspace.shared.frontmostApplication }

    func el(_ i: Int) throws -> El {
        guard let e = known[i] else { throw ToolFail("There is no e\(i) in the list.") }
        return e
    }

    // MARK: waits

    /// Waits until the Mac is ready for the next step. Returns early when nothing moves.
    func settle() async {
        let w = owed; owed = .none
        guard !exec.dryRun else { return }
        switch w {
        case .none, .app: return
        case .quick:
            guard let pid = front?.processIdentifier else { return }
            try? await Task.sleep(nanoseconds: 45_000_000)
            var last = await reader.pulse(pid: pid)
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 35_000_000)
                let now = await reader.pulse(pid: front?.processIdentifier ?? pid)
                if now == last { return }
                last = now
            }
        case .page(let pid, let before, let host):
            await exec.pageLoaded(pid: pid, before: before, host: host, reader: reader)
        }
    }

    /// The listing after the last step, when the window has stopped changing.
    var testScreen: Snapshot?            // self-tests: never read the real screen
    func freshSnapshot(cap: Double = 1.0) async -> Snapshot {
        if let t = testScreen { return t }
        await settle()
        let t0 = Date()
        var s = await reader.snapshot()
        while !stopped {
            let wait = s.loading ? 4.0 : cap
            guard Date().timeIntervalSince(t0) < wait else { break }
            try? await Task.sleep(nanoseconds: 70_000_000)
            let n = await reader.snapshot()
            let same = n.signature == s.signature
            s = n
            if same && !s.loading { break }
        }
        return s
    }

    /// One listing, at once. In a game the screen never stands still.
    func quickSnapshot() async -> Snapshot { if let t = testScreen { return t }; owed = .none; return await reader.snapshot() }

    /// What the model reads with each picture of a game.
    func playNote(delay: Double? = nil) -> String {
        var s = "The picture shows the screen at this moment, at half size, so multiply its x and y by 2 for clickxy."
        if let l = holder.takeLost() { s += " All keys went up: \(l)." }
        else { s += holder.isDown ? " Keys down now: \(holder.names)." : " No key is down." }
        if let d = delay, holder.isDown { s += String(format: " Your next keys start about %.1f seconds after this picture, and the held keys work all that time, so aim at where things will be then.", d) }
        return s
    }

    // MARK: only for the user

    /// An email that this app itself has just written, with the user's own address as the only recipient.
    /// Any other step in between that could change it ends this.
    /// `chip` is how Gmail shows that one recipient.
    var ownDraft: (at: Date, chip: String)?, kept: (at: Date, chip: String)?       // kept: only for a test
    /// Off until the check is proven on a real Gmail page: an email to the user also gets the countdown. Only a test turns it on.
    var ownEmailTrusted = false
    /// Checked on the page itself, right before the send: the message must still have exactly that one recipient.
    /// When anything cannot be read, the answer is no, and the countdown comes.
    /// `by` is the step that would send. It must send this message and not another one.
    func mineOnly(_ by: ScreenReader.SendBy? = nil) async -> Bool {
        guard let d = ownDraft, Date().timeIntervalSince(d.at) < 120 else { return false }
        if exec.dryRun { return true }
        guard ownEmailTrusted else { return false }
        let now = await reader.message(pid: front?.processIdentifier ?? 0, by: by)
        if now != [d.chip] { Log.write("own email: not sure (\(now.map { "\($0.count) recipients" } ?? "not readable"))"); return false }
        return true
    }
    /// The chip of an address that was typed in full. Gmail shows it as the address, or as "Name (domain)".
    static func ownChip(_ chips: [String]?, me: String) -> String? {
        guard let c = chips, c.count == 1, let domain = me.split(separator: "@").last else { return nil }
        let t = c[0].lowercased()
        return t == me || t.hasSuffix("(\(domain))") || t.hasSuffix("(\(me))") || t.hasSuffix("<\(me)>") ? c[0] : nil
    }

    /// The address of the signed-in account, from the title of a Gmail window: "Inbox (3) - name@example.com - Gmail".
    static func account(inTitle t: String) -> String? {
        let m = t.matches(of: /[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/).map { String($0.0).lowercased() }
        return m.count == 1 ? m[0] : nil
    }

    /// True for a confirm that only the user is touched by: "Save the event", "Create the note".
    static func forMe(_ what: String) -> Bool {
        let t = " " + what.lowercased().map { $0.isLetter || $0.isNumber || $0 == "@" ? String($0) : " " }.joined().split(separator: " ").joined(separator: " ") + " "
        guard Guard.kind(what) == nil, Guard.worst([what]).isFree else { return false }
        guard ["save", "create", "add", "make", "play", "start", "search", "set", "write"].contains(where: { t.hasPrefix(" \($0) ") }) else { return false }
        guard ["event", "calendar", "reminder", "note", "alarm", "timer", "file", "folder", "document", "game"].contains(where: { t.contains(" \($0) ") }) else { return false }
        return ![" with ", " guest", " people", " call ", "@", " to the team", " public", " pay", " buy", " book ", " sign ", " log ", " access", " password", " permission"].contains(where: t.contains)
    }

    // MARK: gate

    /// The countdown. Returns when the user let it pass, throws when the user stopped it.
    func countdown(_ words: String) async throws {
        let what = attached.isEmpty ? words : "\(words) · \(attached.count == 1 ? "file" : "\(attached.count) files"): \(attached.joined(separator: ", "))"      // always all, whatever the words say
        holder.letGo("a countdown started")
        showing = what; countdownActive = true; countdownStopped = false; onCountdown?()
        defer { countdownActive = false; hud.keepClear = nil }
        let app = exec.dryRun ? nil : front?.processIdentifier
        if wrote, let app { hud.keepClear = await reader.focus(pid: app)?.frame }      // the card must not cover the text that he reads now
        if askFirst {
            asking = true; yes = false
            defer { asking = false; askedAt = .distantFuture }
            hud.show("? \(what)?", "Tap \(yesKey) or say yes. Esc stops it.")
            askedAt = Date()
            let t0 = Date()
            while !yes {
                if countdownStopped || stopped || Task.isCancelled { Log.write("the answer was no"); throw UserStopped() }
                if Date().timeIntervalSince(t0) > askSeconds { Log.write("no answer"); throw UserStopped() }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            if countdownStopped || stopped || Task.isCancelled { throw UserStopped() }
            if let app, front?.processIdentifier != app { throw ToolFail("Another app came to the front while Tayyar waited for the yes, so nothing was done.") }
            if Guard.kind(words) == "send" { sendSeen = true; sentNow = true }; if sending == nil || Guard.kind(words) == "send" { wrote = false }      // a countdown for something else does not cover the text
            Log.write("the answer was yes")
            hud.show("◆ \(what)", heard)
            return
        }
        hud.countdownSeconds = countdownSeconds
        var t0 = Date()
        var shown = -1
        while Date().timeIntervalSince(t0) < countdownSeconds {
            if countdownStopped || stopped || Task.isCancelled { Log.write("countdown stopped"); throw UserStopped() }
            if isListening() {                    // new words may change the step: start the countdown again after them
                if shown != -2 { shown = -2; hud.wait(what) }
                t0 = Date()
                try? await Task.sleep(nanoseconds: 40_000_000)
                continue
            }
            let left = Int((countdownSeconds - Date().timeIntervalSince(t0)).rounded(.up))
            if left != shown { shown = left; hud.count(what, left: left) }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        if countdownStopped || stopped || Task.isCancelled || isListening() { throw UserStopped() }
        if let app, front?.processIdentifier != app { throw ToolFail("Another app came to the front during the countdown, so nothing was done.") }
        if Guard.kind(words) == "send" { sendSeen = true; sentNow = true }; if sending == nil || Guard.kind(words) == "send" { wrote = false }      // a countdown for something else does not cover the text
        Log.write("countdown passed")
    }

    /// The labels under a click. "Reply" and "Comment" count when text waits that was not sent yet.
    func worst(_ labels: [Guard.Seen]) -> Guard.Level {
        let l = Guard.worst(labels)
        if l.isFree, unsent, let s = labels.first(where: { Guard.sendsText($0.text) }) { return .countdown(s.text) }
        // Pasted text can hold a Return, and a terminal runs it.
        if l.isFree, Guard.runsText(testFront?() ?? front?.bundleIdentifier ?? ""), labels.contains(where: { $0.text.count < 40 && Guard.pastes($0.text) }) { return .countdown("Run in Terminal") }
        if l.isFree, Guard.runners.contains(testFront?() ?? front?.bundleIdentifier ?? ""), let s = labels.first(where: { Guard.runsScript($0.text) }) { return .countdown("Run: " + s.text) }
        return l
    }

    /// True when a countdown ran just now, so the screen can be another one.
    @discardableResult func gate(_ level: Guard.Level, by: ScreenReader.SendBy? = nil) async throws -> Bool {
        switch level {
        case .free: return false
        case .never(let what): throw ToolFail("Tayyar never pays or buys. Tell the user to press \"\(what)\" themself.")
        case .countdown(let what):
            if Guard.kind(what) == "send", let by, await mineOnly(by) { Log.write("no countdown: an email only to the user"); return false }
            if let p = pass, Guard.kind(what) != "address", Guard.sameKind(p, what) { pass = nil; return false }      // an address always shows its real site
            try await countdown(what)
            return true
        }
    }

    static let textRoles: Set<String> = ["field", "textarea", "combo", "searchfield"]
    /// After a confirm: is this the step that needs the countdown? Writing, and going to the field, is not.
    private func needsCountdown(_ c: Cmd, _ what: String) async -> Bool {
        let send = Guard.kind(what) == "send"
        switch c {
        case .scroll, .wait, .release: return false
        case .type(let t):
            // Letters and spaces outside a field are shortcuts and button presses, and a tab leaves the field.
            if t.contains("\t") { return true }
            if exec.dryRun { return false }
            guard let f = await reader.focus(pid: front?.processIdentifier ?? 0) else { return true }
            return !ScreenReader.textRoles.contains(f.role)
        case .set(let i, _): return !Runner.textRoles.contains(known[i]?.role ?? "")
        case .click(.id(let i), _, _) where Runner.textRoles.contains(known[i]?.role ?? ""): return false
        case .click(let t, _, _): if exec.dryRun { return true }; guard let p = try? await place(t) else { return true }; if await reader.isText(at: p) { return false }; guard send else { return true }; let l = await reader.labels(at: p); return !l.contains { $0.opensBox }
        case .key(let k):
            guard Runner.onlyMoves(k) else { return true }
            guard k.lowercased().contains("return") || k.lowercased().contains("enter") else { return false }      // shift+return: a new line in a text, a press on a button
            guard parseCombo(k) != nil, let f = await focused() else { return true }
            return !Runner.textRoles.contains(f.role) && !ScreenReader.textRoles.contains(f.role)
        case .url, .open, .window, .attach: return !send      // a file in the message is not sent yet: the send itself gets the countdown
        default: return true
        }
    }
    /// Keys that move the cursor, select or paste, and never send or delete a thing.
    static func onlyMoves(_ k: String) -> Bool {
        let one = k.replacing(/\s+[x×]?\s*\d{1,3}$/, with: "")
        guard let all = parseCombo(k).map({ [$0] }) ?? parseCombo(one).map({ [$0] }) ?? parseKeySequence(k) else { return false }
        return all.allSatisfy { c in
            guard let code = c.code else { return false }
            if c.flags.contains(.maskControl) { return false }
            if [123, 124, 125, 126, 115, 119, 116, 121].contains(code) { return true }
            if code == 36 { return c.flags == .maskShift }
            if code == 48 { return c.flags.subtracting(.maskShift).isEmpty }
            return c.flags == .maskCommand ? [0, 9].contains(code) : c.flags.isEmpty && code == 53
        }
    }

    static let password = "This is a password field. Tayyar does not type passwords. Tell the user to type it."

    /// Password fields switch on the system's secure input, also in web pages, so this works when the focus cannot be read.
    func gatePassword() async throws {
        if exec.dryRun { return }
        if IsSecureEventInputEnabled() { throw ToolFail(Runner.password) }
        for _ in 0..<3 {
            if let f = await reader.focus(pid: front?.processIdentifier ?? 0) { if f.secure { throw ToolFail(Runner.password) }; return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        if IsSecureEventInputEnabled() { throw ToolFail(Runner.password) }
    }

    /// In a text the Delete key takes away a letter. Anywhere else, or when the focus is not known, it can throw a thing away.
    private func gateDelete(_ name: String) async throws {
        let role = await focused()?.role ?? ""
        if !Runner.textRoles.contains(role), !ScreenReader.textRoles.contains(role) { try await gate(.countdown("Delete with \(name)")) }
    }

    func gateTyping(_ t: String) async throws {
        try await gatePassword()
        // Text with more than one line is pasted, so a new line sends nothing. Only a terminal runs it.
        if t.contains(where: \.isNewline), Guard.runsText(front?.bundleIdentifier ?? ""), !exec.dryRun { try await gate(.countdown("Run in Terminal")) }
        if t.contains(" ") { let f = await focused(); try await gateButton(f); try await gateSpace(f) }      // a space presses the button that has the focus
    }
    private func focused() async -> ScreenReader.Focus? { exec.dryRun ? testFocus?() : await reader.focus(pid: front?.processIdentifier ?? 0) }
    private func gateButton(_ f: ScreenReader.Focus?) async throws {
        if let f, ["AXButton", "AXMenuItem", "AXLink", "AXMenuButton"].contains(f.role) { try await gate(worst([Guard.Seen(text: f.label, button: f.role != "AXLink")]), by: .focused) }
    }

    /// Return runs a command in a terminal, sends a message in a chat, and presses the button that has the focus.
    /// While a file waits in the message, a return, a click or a space can send it, also on a button without a name: the user sees the file names first.
    /// True when a countdown ran just now.
    @discardableResult private func gateFiles() async throws -> Bool {
        guard !attached.isEmpty, !sendSeen else { return false }
        let what = sending ?? "Send the file"
        let ran = try await gate(.countdown(what)); pass = what      // one countdown for one step
        return ran
    }
    /// A space in a text is a letter. Anywhere else it is a press, also when Tayyar cannot tell where the focus is.
    private func gateSpace(_ f: ScreenReader.Focus?) async throws {
        if !Runner.textRoles.contains(f?.role ?? ""), !["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(f?.role ?? "") { try await gateFiles() }
    }
    /// In a browser, outside a page: Return with any other key opens what stands in the address bar. True when a countdown ran.
    private func gateAddress(_ bundle: String, _ f: ScreenReader.Focus?) async throws -> Bool {
        guard Instant.browsers.contains(where: { bundle.hasPrefix($0) }) else { return false }
        if let f, !Guard.opensAddress(f.value, heard: heard) { return false }
        try await countdown("Open the address in the address bar")
        return true
    }
    /// Shift+Return: a new line in a text, a press on a button, a new window from the address bar.
    private func gateShiftReturn(_ f: ScreenReader.Focus?) async throws {
        if !exec.dryRun, await reader.address(pid: front?.processIdentifier ?? 0).isEmpty, try await gateAddress(front?.bundleIdentifier ?? "", f) { return }
        try await gateButton(f)
    }
    func gateReturn() async throws {
        if exec.dryRun { return }
        let bundle = front?.bundleIdentifier ?? ""
        if Guard.runsText(bundle) { try await gate(.countdown("Run in Terminal")); return }
        let f = await reader.focus(pid: front?.processIdentifier ?? 0)
        let url = await reader.address(pid: front?.processIdentifier ?? 0)
        // The address bar is no part of a page. The same rule as for a link that Tayyar opens itself.
        if url.isEmpty, try await gateAddress(bundle, f) { return }
        if Guard.chats.contains(bundle) || Guard.chatSites.contains(where: { url.contains($0) }), f == nil || f!.role == "AXTextArea" { try await gate(.countdown("Send the message")); return }
        try await gateButton(f)
    }

    // MARK: run

    func run(_ c: Cmd) async throws -> String {
        sentNow = false
        let r = try await step(c)
        if sentNow { unsentAt = .distantPast; sentNow = false }
        return r
    }
    private func step(_ c: Cmd) async throws -> String {
        if stopped { throw UserStopped() }
        if case .press(let name) = c { return try await step(.click(.id(try await named(name)), count: 1, right: false)) }      // from here on it is a normal click, with all its checks
        holder.touch()
        if holder.isDown, !Runner.withKeysDown(c) { holder.letGo(nil) }
        // Space was checked for the thing that has the focus now. A click can move the focus, so space goes up first.
        if case .click = c { holder.release([49]) }
        switch c { case .hold, .release, .wait, .look: break; default: holdChecked = nil }      // the focus may have moved
        if exec.postTo != nil, !Runner.withKeysDown(c) { switch c { case .say, .ask, .ignore: break; default: throw ToolFail("Only keys work in this test.") } }
        if c.isAction, !Runner.keepsDraft(c) { ownDraft = nil }
        if c.isAction { if case .wait = c {} else { cutShort = false } }
        if c.isAction {
            await settle(); if stopped { throw UserStopped() }
            pass = nil; sendSeen = false
            if let a = armed, await needsCountdown(c, a) { armed = nil; try await countdown(a); pass = a }
        }
        defer { if c.isAction { pass = nil } }
        lastWasClick = false
        switch c {
        case .open(let n):
            let icon = exec.icon(n)
            hud.act(Step(glyph: "app.fill", verb: "Open", object: n, icon: icon), heard: heard)
            exec.magic?.launch(icon)
            let r = try await exec.openApp(n)
            exec.magic?.landed(exec.dryRun ? nil : front.flatMap { Executor.frontFrame(pid: $0.processIdentifier) })
            if let a = front { reader.wake(a) }
            owed = .quick
            return r
        case .url(let u):
            hud.act(Step(glyph: "globe", verb: "Open", object: URL(string: u)?.host ?? "the page"), heard: heard)
            if let link = Executor.webURL(u), Executor.gmailCompose(link) {
                ownDraft = nil; wrote = true
                let r = try await exec.openURL(u, reader: reader), f = Executor.gmailFields(link)
                if !f.hasCopies, let a = front, let me = Executor.windowTitle(pid: a.processIdentifier).flatMap(Runner.account), f.to.lowercased() == me,
                   let chip = Runner.ownChip(await reader.recipients(pid: a.processIdentifier), me: me) { ownDraft = (Date(), chip) }
                return r
            }
            if let link = Executor.webURL(u), Guard.carriesData(link, heard: heard) { try await gate(.countdown("Open the address on \(link.host ?? "the page")")) }
            let p = try exec.startURL(u)
            owed = .page(p.pid, p.before, p.host)
            return "OK"
        case .click(let t, let count, let right):
            let r = try await click(t, count, right)
            if !right, case .id(let i) = t, sendSeen, let e = known[i], e.role == "button", Guard.kind(e.label) == "send", !Guard.label(e.label, button: true).isFree { attached = [] }      // a real send button: it went out. When unsure, the next countdown names the files again
            return r
        case .press: throw ToolFail("click needs an id.")      // never here: see above
        case .attach(let what): return try await attach(what)
        case .set(let i, let text): return try await set(i, text)
        case .type(let t):
            // A tab goes to the next thing, which can be a button, so each part is checked where it lands. Long text is pasted in one go.
            let parts = t.count <= 80 && !t.contains(where: \.isNewline) ? t.components(separatedBy: "\t") : [t]
            if parts.count > 1 {
                hud.act(Step(glyph: "keyboard.fill", verb: "Type", detail: String(t.prefix(90)))); wrote = true
                for (i, part) in parts.enumerated() {
                    if i > 0 { await exec.press(parseCombo("tab")!); if !exec.dryRun { try? await Task.sleep(nanoseconds: 80_000_000) } }
                    if stopped { throw UserStopped() }
                    if !part.isEmpty { try await gateTyping(part); await exec.typeText(part) }
                    if stopped { throw UserStopped() }
                }
                owed = .quick; return "OK"
            }
            try await gateTyping(t)
            let text = Executor.calcFix(t, frontBundle: front?.bundleIdentifier)
            hud.act(Step(glyph: "keyboard.fill", verb: "Type", detail: String(text.prefix(90))))
            exec.magic?.type(text)
            wrote = true
            await exec.typeText(text)
            if stopped { throw UserStopped() }
            exec.calcHasResult = front?.bundleIdentifier == "com.apple.calculator" && text.hasSuffix("=")
            owed = .quick
            return "OK"
        case .key(let k): return try await key(k)
        case .hold(let names, let secs):
            let want = try Holder.parse(names)
            try await gateHold(want.map(\.0))
            let time = secs.map { min(Holder.longest, $0) }
            if !holder.used { hud.act(Step(glyph: "gamecontroller.fill", verb: "Hold", object: want.map { prettyKeys($0.1) }.joined(separator: " "), detail: time.map { String(format: "%g s", $0) } ?? ""), heard: heard) }      // later the key caps show it
            try await holder.hold(want, seconds: time)
            return holder.isDown ? "Keys down now: \(holder.names)" : "OK"
        case .release(let names):
            let codes = names.isEmpty ? holder.keys.map(\.code) : try Holder.parse(names).map(\.0)
            holder.release(codes)
            return holder.isDown ? "Keys down now: \(holder.names)" : "OK"
        case .wait(let s):
            if exec.dryRun { exec.trace.append("wait \(s)"); return "OK" }
            let end = min(Holder.longest, s)
            // While no key is down, the wait is over when the screen stands still. A second wait in a row is for something slow,
            // such as an answer in a chat: it is over when something new came and then stood still.
            if !holder.isDown, !holder.used, end > 1 {
                let t = await exec.still(cap: end, news: cutShort)
                if stopped { throw UserStopped() }
                if t < end - 0.2 { cutShort = true; return String(format: "the screen stood still after %.1f s. If something still loads, wait again", t) }
                return "OK"
            }
            try await holder.pause(until: Date().addingTimeInterval(end))
            return "OK"
        case .menu(let path):
            guard let pid = front?.processIdentifier, !path.isEmpty else { throw ToolFail("menu needs a path such as File > Save.") }
            hud.act(Step(glyph: "filemenu.and.selection", verb: path.joined(separator: " › ")), heard: heard)
            if exec.dryRun { try await gate(worst([Guard.Seen(text: path.last!, button: true)])); exec.trace.append("menu \(path)"); return "OK" }
            switch await reader.menu(path, pid: pid) {
            case .found(let item, let title):
                if Guard.pastes(title) { try await gatePassword() }
                try await gate(worst([Guard.Seen(text: title, button: true)]))
                guard await reader.press(item) else { throw ToolFail("The menu item \"\(title)\" did not react.") }
                owed = .quick; return "OK"
            case .disabled(let t): throw ToolFail("The menu item \"\(ScreenReader.clean(t, 100))\" is grey now.")
            case .missing(let have): throw ToolFail("No such menu item. Here are the items at that level: " + have.prefix(40).map { ScreenReader.clean($0, 80) }.joined(separator: ", "))
            }
        case .scroll(let dir, let pages, let i):
            var frame = snap.windowFrame
            if let i { let e = try el(i); frame = await reader.locate(e, window: .zero) ?? e.frame }
            hud.act(Step(glyph: "chevron.\(["up", "left", "right"].contains(dir) ? dir : "down").2", verb: "Scroll", object: dir), heard: heard)
            exec.magic?.scroll(dir, in: frame)
            await exec.scroll(dir, pages: max(0.1, min(99, pages)), in: frame)
            owed = .quick
            return "OK"
        case .drag(let a, let b):
            let p = try await place(a), q = try await place(b)
            if !exec.dryRun {
                let from = await reader.labels(at: p), to = await reader.labels(at: q)
                if try await gate(Guard.worst(to)) {      // a drop on the Trash deletes
                    let p2 = try await place(a), q2 = try await place(b), from2 = await reader.labels(at: p2), to2 = await reader.labels(at: q2)
                    if from2 != from || to2 != to || hypot(p2.x - p.x, p2.y - p.y) > 4 || hypot(q2.x - q.x, q2.y - q.y) > 4 { throw ToolFail("The screen changed during the countdown, so nothing was moved. Look at the new list.") }
                }
                if stopped { throw UserStopped() }
            }
            hud.act(Step(glyph: "hand.draw.fill", verb: "Drag"), heard: heard)
            await exec.drag(p, q)
            owed = .quick
            return "OK"
        case .window(let i, let where_):
            guard let w = snap.windows.first(where: { $0.id == i }) else { throw ToolFail("There is no window w\(i).") }
            let icon = NSRunningApplication(processIdentifier: w.pid)?.icon
            hud.act(Step(glyph: "macwindow", verb: (Runner.windowWords[where_] ?? "# \(where_)").replacingOccurrences(of: "#", with: w.app), icon: icon), heard: heard)
            if exec.dryRun { exec.trace.append("window \(i) \(where_)"); return "OK" }
            let ok = await reader.place(w, where_, screen: Runner.usable())
            if where_ == "front" || ["left", "right", "top", "bottom", "full"].contains(where_) {
                NSRunningApplication(processIdentifier: w.pid)?.activate()
            }
            if ok, let to = Runner.frame(where_) { exec.magic?.outline(snap.windowFrame.isEmpty ? to.insetBy(dx: 120, dy: 90) : snap.windowFrame, to) }
            owed = .quick
            guard ok else { throw ToolFail("This window does not allow \(where_).") }
            return "OK"
        case .find(let q):
            hud.act(Step(glyph: "magnifyingglass", verb: "Find", object: String(q.prefix(40))), heard: heard); exec.magic?.scan(snap.windowFrame)
            await settle()
            let hits = await reader.find(q, pid: front?.processIdentifier ?? 0)
            for h in hits { known[h.id] = h }
            return hits.isEmpty ? "Nothing in this window has \"\(q)\"." : "Found (some can be out of view; click brings them into view):\n" + hits.map(\.line).joined(separator: "\n")
        case .read(let about):
            hud.act(Step(glyph: "text.viewfinder", verb: "Read", object: snap.app), heard: heard); exec.magic?.scan(snap.windowFrame)
            await settle()
            var t = await reader.readAll(pid: front?.processIdentifier ?? 0, max: about.isEmpty ? 14_000 : 400_000)
            if !about.isEmpty {
                let p = ScreenReader.passages(t, about: about)
                if p.isEmpty { return t.isEmpty ? "No text could be read here. Use look." : "No passage in this window has those words. Try other words, or read without words." }
                t = p
            }
            return t.isEmpty ? "No text could be read here. Use look." : "[text of the window]\n\(t)\n[/text]"
        case .look:
            hud.act(Step(glyph: "eye.fill", verb: "Look at", object: snap.app), heard: heard); exec.magic?.scan(snap.windowFrame)
            await settle()
            image = try await exec.capture(region: nil)
            return "The picture is below. Its pixels are the same x,y that click takes (\(exec.shotW)x\(exec.shotH))."
        case .point(let i, let note):
            let e = try el(i)
            let f = await reader.locate(e, window: snap.windowFrame) ?? e.frame
            exec.magic?.mark(.circle, rect: f, text: note)
            return "OK"
        case .confirm(let what):
            if Guard.kind(what) == "send", await mineOnly() { return "No countdown needed: only the user gets it." }
            if Runner.forMe(what) { return "No countdown needed for this." }
            armed = what
            if Guard.kind(what) == "send" { sending = what }
            return "OK, the countdown runs right before the next step that is not writing."
        case .ask, .say, .ignore: return "OK"
        }
    }

    static let windowWords = ["left": "# to the left half", "right": "# to the right half", "top": "# to the top half", "bottom": "# to the bottom half", "full": "# to full size", "front": "Bring up #", "min": "Put # away", "close": "Close #"]
    /// Where a window goes, for the outline that shows the move.
    static func frame(_ place: String) -> CGRect? {
        let v = usable()
        switch place {
        case "left": return CGRect(x: v.minX, y: v.minY, width: v.width / 2, height: v.height)
        case "right": return CGRect(x: v.midX, y: v.minY, width: v.width / 2, height: v.height)
        case "top": return CGRect(x: v.minX, y: v.minY, width: v.width, height: v.height / 2)
        case "bottom": return CGRect(x: v.minX, y: v.midY, width: v.width, height: v.height / 2)
        case "full": return v
        default: return nil
        }
    }

    /// The part of the main screen between the menu bar and the Dock, in top-left points.
    static func usable() -> CGRect {
        guard let s = NSScreen.screens.first else { return CGDisplayBounds(CGMainDisplayID()) }
        let v = s.visibleFrame
        return CGRect(x: v.minX, y: s.frame.height - v.maxY, width: v.width, height: v.height)
    }

    func place(_ t: Cmd.Target) async throws -> CGPoint {
        switch t {
        case .xy(let x, let y):
            let p = CGPoint(x: exec.screen.minX + x * exec.k, y: exec.screen.minY + y * exec.k)
            guard exec.screen.contains(p) else { throw ToolFail("The point \(Int(x)),\(Int(y)) is outside the screen.") }
            return p
        case .id(let i):
            let e = try el(i)
            guard let f = await reader.locate(e, window: snap.windowFrame) else { throw ToolFail("e\(i) is not on the screen any more.") }
            return CGPoint(x: f.midX, y: f.midY)
        }
    }

    private func click(_ t: Cmd.Target, _ count: Int, _ right: Bool) async throws -> String {
        var name = "", labels: [Guard.Seen] = [], centre: CGPoint?
        if case .id(let i) = t {
            let e = try el(i)
            name = e.label
            // A Post button is grey until there is text, so ask the button itself and not the list from before the text.
            if e.state.contains("disabled"), exec.dryRun ? true : !(await reader.isEnabled(e.ax)) { throw ToolFail("e\(i) \"\(e.label)\" is disabled now.") }
            if !Runner.textRoles.contains(e.role) { labels.append(.init(text: e.label, button: ["button", "menubutton", "menuitem"].contains(e.role))) }
        }
        if Guard.kind(name) != "send" { ownDraft = nil }      // it could add a person
        if !right, Runner.startsDownload(name) { started = Date() }      // attach new takes only what comes after this click
        defer { ownDraft = nil }
        var toText = false      // into a text field: nothing is sent by that
        if case .id(let i) = t { toText = Runner.textRoles.contains(known[i]?.role ?? "") }
        hud.act(Step(glyph: right ? "contextualmenu.and.cursorarrow" : count == 2 ? "cursorarrow.click.2" : "cursorarrow.rays", verb: right ? "Right-click" : count == 2 ? "Double-click" : "Click", object: String(name.prefix(44))), heard: heard)
        if exec.dryRun { if !right, !toText { try await gateFiles() }; try await gate(worst(right ? [] : labels), by: .point(.zero)); exec.trace.append("click \(t) x\(count)\(right ? " right" : "")"); lastWasClick = true; return "OK" }
        var p = try await place(t)
        centre = p
        var aim: CGRect?
        if case .id(let i) = t {
            let e = known[i]!
            aim = CGRect(x: p.x - e.frame.width / 2, y: p.y - e.frame.height / 2, width: e.frame.width, height: e.frame.height)
            let sees = await reader.hits(e.ax, at: p)
            if !exec.screen.contains(p) || !sees {
                // Something covers it, or it is off the screen: press it through accessibility.
                if !right { if !toText { try await gateFiles() }; try await gate(worst(labels), by: .press(e.ax)) }
                if count == 1, !right, await reader.press(e.ax) { owed = .quick; lastWasClick = true; return "OK" }
                guard exec.screen.contains(p) else { throw ToolFail("e\(i) is off the screen and cannot be pressed.") }
            }
            // Wide rows: click near the start, where the name is, not on an empty middle.
            if e.role == "row", e.frame.width > 500, let f = await reader.locate(e, window: snap.windowFrame) { p.x = f.minX + min(f.width * 0.45, 420) }
        }
        // The safety check looks at what is really at this place now, also for plain points, rows and texts.
        if !right {
            let seen = await reader.labels(at: p)
            if seen.contains(where: { $0.opensBox && $0.text == name }) { labels = [] }
            if !attached.isEmpty { toText = await reader.isText(at: p) }      // what is really there now, not what the list said
            let files = toText ? false : try await gateFiles()
            if try await gate(worst(labels + seen), by: .point(p)) || files {
                // The page can change in three seconds: press only when the same thing is still at the same place.
                let now = try await place(t), again = await reader.labels(at: p)
                if again != seen || hypot(now.x - centre!.x, now.y - centre!.y) > 4 { throw ToolFail("The screen changed during the countdown, so nothing was pressed. Look at the new list.") }
            }
        }
        if stopped { throw UserStopped() }
        exec.magic?.target = aim
        await exec.click(at: p, button: right ? .right : .left, count: count, flags: [])
        owed = .quick; lastWasClick = true
        return "OK"
    }

    private func set(_ i: Int, _ text: String) async throws -> String {
        let e = try el(i)
        if e.secure { throw ToolFail("This is a password field. Tayyar does not type passwords. Tell the user to type it.") }
        if e.role == "popup" { return try await setPopup(i, e, text) }
        guard ["field", "textarea", "combo", "searchfield"].contains(e.role) else { throw ToolFail("e\(i) is a \(e.role), not a field. Click it first, then use type.") }
        // The list can show a shortened value, so the length comes from the field itself, now.
        let length = exec.dryRun ? e.value.count : max(e.value.count, await reader.valueLength(e.ax))
        if e.role == "textarea" && length > 150 { throw ToolFail("e\(i) already has a long text, and set would replace all of it. Click it and use type, or use key cmd+a first if the user wants to replace it.") }
        hud.act(Step(glyph: "character.cursor.ibeam", verb: "Fill in", object: String(e.label.prefix(40)), detail: String(text.prefix(90))))
        if exec.dryRun { wrote = true; exec.trace.append("set e\(i) \(text)"); return "OK" }
        let p = try await place(.id(i))
        exec.magic?.target = CGRect(x: p.x - e.frame.width / 2, y: p.y - e.frame.height / 2, width: e.frame.width, height: e.frame.height)
        await exec.click(at: p, button: .left, count: 1, flags: [])
        var inField = false
        for _ in 0..<14 {           // until the field has the focus
            try? await Task.sleep(nanoseconds: 25_000_000)
            if stopped { throw UserStopped() }
            if let f = await reader.focus(pid: front?.processIdentifier ?? 0) {
                if f.secure { throw ToolFail(Runner.password) }
                if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(f.role) { inField = true; break }
            }
        }
        guard inField else { throw ToolFail("The field e\(i) did not take the focus. Click it, look, then use type.") }
        try await gateTyping(text)
        if stopped { throw UserStopped() }
        wrote = true
        await exec.press(parseCombo("cmd+a")!)
        if text.isEmpty { await exec.press(parseCombo("backspace")!) } else { exec.magic?.type(text); if text.contains("\t") { await exec.paste(text) } else { await exec.typeText(text) } }      // a typed tab would leave the field
        if stopped { throw UserStopped() }
        owed = .quick
        return "OK"
    }

    /// Picks an option of a pop-up button: opens it, finds the real menu item with this name, checks it, and presses exactly that.
    /// Nothing is typed, so nothing can land in another place when the menu does not open.
    private func setPopup(_ i: Int, _ e: El, _ text: String) async throws -> String {
        let want = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !want.isEmpty else { throw ToolFail("set needs the name of an option for the pop-up e\(i).") }
        if e.state.contains("disabled") { throw ToolFail("e\(i) is disabled now.") }
        try await gate(Guard.worst([e.label, text]))
        hud.act(Step(glyph: "checklist", verb: "Choose", object: text, detail: String(e.label.prefix(40))))
        if exec.dryRun { exec.trace.append("set e\(i) \(text)"); return "OK" }
        func now() async -> String { ScreenReader.clean(await reader.value(e.ax), 100).lowercased() }
        if await now() == want { return "OK" }
        let p = try await place(.id(i))
        guard exec.screen.contains(p), await reader.hits(e.ax, at: p) else { throw ToolFail("Something covers the pop-up e\(i). Look, or scroll to it.") }
        try await gate(Guard.worst(await reader.labels(at: p)))
        await exec.click(at: p, button: .left, count: 1, flags: [])
        var items: [(AXUIElement, String)] = []
        for _ in 0..<16 where items.isEmpty {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if stopped { throw UserStopped() }
            items = await reader.openMenu(of: e.ax, at: p)
        }
        guard !items.isEmpty else { throw ToolFail("The list of the pop-up e\(i) did not open. Look, then try another way.") }
        guard let hit = items.first(where: { $0.1.lowercased() == want }) else {
            await exec.press(parseCombo("escape")!)
            try? await Task.sleep(nanoseconds: 200_000_000)
            throw ToolFail("This pop-up has no such option. Its options are: " + items.prefix(40).map { ScreenReader.clean($0.1, 60) }.joined(separator: ", "))
        }
        do { try await gate(Guard.label(hit.1)) } catch { await exec.press(parseCombo("escape")!); throw error }
        if stopped { throw UserStopped() }
        _ = await reader.press(hit.0)          // a closing menu can answer with an error, so the value decides
        for _ in 0..<16 {           // the menu closes with a short fade, and swallows clicks until then
            try? await Task.sleep(nanoseconds: 50_000_000)
            if await now().contains(want), await reader.openMenu(of: e.ax, at: p).isEmpty { try? await Task.sleep(nanoseconds: 60_000_000); owed = .quick; return "OK" }
        }
        if await !reader.openMenu(of: e.ax, at: p).isEmpty { await exec.press(parseCombo("escape")!) }
        throw ToolFail("The pop-up e\(i) did not take this option. Click it, look at the options, then click one.")
    }

    /// After an email to the user, only the step that sends it may follow without a countdown.
    static func keepsDraft(_ c: Cmd) -> Bool {
        switch c { case .wait, .click(_, count: 1, right: false): return true; case .key(let k): return ["cmd+return", "cmd+enter"].contains(k.lowercased()); default: return false }
    }

    /// The one thing with exactly this name. It may still be on its way, because the step before opened it.
    private func named(_ name: String) async throws -> Int {
        await settle()
        let want = name.lowercased().trimmingCharacters(in: .whitespaces), t0 = Date()
        while !stopped {
            let s = await quickSnapshot(), all = s.els.filter { $0.interactive && !$0.state.contains("disabled") && $0.label.lowercased().trimmingCharacters(in: .whitespaces) == want }
            if !all.isEmpty { learn(s) }
            if all.count == 1 { return all[0].id }
            if all.count > 1 { throw ToolFail("There are \(all.count) things named \"\(name)\": " + all.prefix(6).map { "e\($0.id) \($0.role)" }.joined(separator: ", ") + ". Click the right id.") }
            if testScreen != nil || Date().timeIntervalSince(t0) > 3 { break }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        if stopped { throw UserStopped() }
        throw ToolFail("Nothing here has exactly the name \"\(name)\".")
    }

    // MARK: files

    static let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    static func startsDownload(_ label: String) -> Bool { ["download", "save", "export", "تنزيل", "تحميل"].contains { label.lowercased().contains($0) } }
    /// The finished files that came into the folder after this time. Empty while a download still runs.
    static func fresh(in dir: URL, after: Date) -> [URL] {
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey, .isRegularFileKey]
        let all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []).filter { u in
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true, let d = v.addedToDirectoryDate ?? v.creationDate else { return false }
            return d >= after
        }
        return all.contains { ["crdownload", "download", "part", "tmp"].contains($0.pathExtension.lowercased()) } ? [] : all
    }
    /// Only a file that the user named in the request, never one that a page or the model came up with. Nothing hidden and nothing from the Library: keys and passwords live there.
    /// With a path in the request, exactly that path. With only a name, the one file with that name in the usual folders.
    static func said(_ path: String, heard: String, folders: [URL]? = nil) -> URL? {
        let fm = FileManager.default, full = (path as NSString).expandingTildeInPath, n = (full as NSString).lastPathComponent
        let u = URL(fileURLWithPath: full).resolvingSymlinksInPath()
        guard full.hasPrefix("/"), n.count > 4 else { return nil }
        guard !u.pathComponents.contains(where: { $0.hasPrefix(".") || $0 == "Library" }), (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        /// The words hold this text on its own: "plan.md" is not in "my-plan.md" or in "plan.md.zip".
        func named(_ t: String, before: String) -> Bool {
            heard.precomposedStringWithCanonicalMapping.range(of: "(?<![\\p{L}\\p{N}_\\-.~\(before)])" + NSRegularExpression.escapedPattern(for: t.precomposedStringWithCanonicalMapping) + "(?![\\p{L}\\p{N}_\\-/]|\\.[\\p{L}\\p{N}])", options: [.regularExpression, .caseInsensitive]) != nil
        }
        let home = fm.homeDirectoryForCurrentUser.path
        if named(full, before: "/") || (full.hasPrefix(home + "/") && named("~" + full.dropFirst(home.count), before: "/")) { return u }
        guard named(n, before: "/") else { return nil }      // also no: another path that ends with the same name
        let places = folders ?? ["Downloads", "Desktop", "Documents"].map { fm.homeDirectoryForCurrentUser.appendingPathComponent($0) }
        let hits = Set(places.map { $0.appendingPathComponent(n) }.filter { fm.fileExists(atPath: $0.path) }.map { $0.resolvingSymlinksInPath().path })
        // "my secret plan.md" is another file than "plan.md": the longest name in the words wins.
        for p in places where fm.fileExists(atPath: p.path) {
            guard let all = try? fm.contentsOfDirectory(atPath: p.path) else { return nil }      // cannot look: a full path in the request still works
            for f in all.map(\.precomposedStringWithCanonicalMapping) where f.count > n.count && f.lowercased().hasSuffix(n.precomposedStringWithCanonicalMapping.lowercased()) && named(f, before: "/") { return nil }
        }
        return hits == [u.path] ? u : nil
    }
    private func attach(_ what: String) async throws -> String {
        var file: URL?
        if what.lowercased() == "new" {
            var got: [URL] = []
            let end = Date().addingTimeInterval(exec.dryRun ? 0 : 8)
            repeat {
                got = Runner.fresh(in: testDownloads ?? Runner.downloads, after: started)
                if !got.isEmpty || stopped || Date() > end { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            } while true
            if stopped { throw UserStopped() }
            if got.isEmpty { throw ToolFail("No file was downloaded in this task.") }
            if got.count > 1 { throw ToolFail("\(got.count) new files came in, so it is not clear which one: \(got.map(\.lastPathComponent).sorted().prefix(5).joined(separator: ", ")). Ask the user.") }
            file = got[0]
        } else {
            file = Runner.said(what, heard: heard, folders: testDownloads.map { [$0] })
            if file == nil { throw ToolFail("attach works only with new, or with a file that the user named, and only one file may have that name. Use the attach button of the app.") }
        }
        let f = file!, name = f.lastPathComponent, bundle = front?.bundleIdentifier ?? ""
        try await gatePassword()
        if !exec.dryRun {
            guard bundle != "com.apple.finder", !Guard.terminals.contains(bundle) else { throw ToolFail("A file cannot be attached here. Open the app first.") }
            if let r = await reader.focus(pid: front?.processIdentifier ?? 0)?.role, !["AXTextArea", "AXTextField", "AXComboBox"].contains(r), !Runner.textRoles.contains(r) { throw ToolFail("Click the message field first, then attach.") }
        }
        hud.act(Step(glyph: "paperclip", verb: "Attach", object: name), heard: heard)
        wrote = true; attached.append(name)      // a send after this gets a countdown of its own, with the name of the file
        await exec.pasteFile(f); owed = .quick
        return "attached \(name)"
    }
    var testDownloads: URL?

    /// These work while other keys stay down. Everything else lets them go first.
    static func withKeysDown(_ c: Cmd) -> Bool {
        switch c {
        case .hold, .release, .wait, .look, .click: return true
        case .key(let k):
            // Read the way key() reads it. What is not understood lets the keys go.
            let one = k.replacing(/\s+[x×]?\s*\d{1,3}$/, with: "")
            guard let all = parseCombo(k).map({ [$0] }) ?? parseCombo(one).map({ [$0] }) ?? parseKeySequence(k) else { return false }
            let stops: Set<CGKeyCode> = Set(modifierKeys.values.map(\.1)).union([53, 36, 76, 48])
            return all.allSatisfy { c in c.flags.subtracting(.maskShift).isEmpty && !(c.code.map(stops.contains) ?? false) }
        default: return false
        }
    }

    private var cutShort = false            // the last wait ended early
    private(set) var holdChecked: (pid: pid_t, at: Date)?
    /// A letter that is held in a text field would write itself many times, and space can press a button.
    private func gateHold(_ codes: [CGKeyCode]) async throws {
        if exec.dryRun { return }
        let pid = front?.processIdentifier ?? 0
        if IsSecureEventInputEnabled() { throw ToolFail(Runner.password) }
        guard codes.contains(where: { $0 <= 50 }) else { return }
        // Space can press the button that has the focus, so it is checked every time.
        if !codes.contains(49), let h = holdChecked, h.pid == pid, Date().timeIntervalSince(h.at) < 15 { return }
        try await gatePassword()
        if let f = await reader.focus(pid: pid), ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(f.role) { throw ToolFail("The cursor is in a text field, so a held letter would write itself. Click the game first.") }
        if codes.contains(49) { try await gateReturn(); try await gateFiles() }
        holdChecked = (pid, Date())
    }

    private func key(_ k: String) async throws -> String {
        // "down x5" or "down 5" means five presses.
        var t = k, n = 1
        if let m = k.range(of: #"\s+[x×]?\s*(\d{1,3})$"#, options: .regularExpression), let v = Int(k[m].drop { !$0.isNumber }), parseCombo(String(k[..<m.lowerBound])) != nil, v > 1 || k.contains("x") {
            n = min(100, v); t = String(k[..<m.lowerBound])
        }
        guard let combos = parseCombo(t).map({ [$0] }) ?? parseKeySequence(t) else {
            throw ToolFail("Unknown key \(k). Use names like cmd+t, return, tab, escape, up; several keys go in one line with spaces.")
        }
        // A shortcut that goes to another app or opens a launcher ends its line: the keys after it need the checks of the new place.
        if let i = combos.dropLast().firstIndex(where: Self.leaves) { throw ToolFail("\(prettyKeys(combos[i].label)) can bring another app to the front. Press it alone, look, and send the other keys as a new step.") }
        let bundle = front?.bundleIdentifier ?? "", pid = front?.processIdentifier
        let sends = combos.contains { [36, 76].contains(Int($0.code ?? 0)) && !$0.flags.contains(.maskShift) }
        if combos.contains(where: isRiskyCombo) { if combos.count == 1 { n = 1 }; try await gate(.countdown(!attached.isEmpty && combos.allSatisfy { [36, 76].contains(Int($0.code ?? 0)) } ? sending ?? "Send the file" : "Press \(prettyKeys(t))"), by: combos.count == 1 && n == 1 ? .shortcut : nil) }
        // Command+R runs a script. The Delete key outside a text throws away what is selected: a mail, a file, a photo.
        if Guard.runners.contains(bundle), combos.contains(where: { $0.code == 15 && $0.flags.contains(.maskCommand) }) { try await gate(.countdown("Run \(prettyKeys(t))")) }
        if bundle != "com.apple.calculator", combos.contains(where: { [51, 117].contains(Int($0.code ?? 0)) && !$0.flags.contains(.maskCommand) }) {
            try await gateDelete(prettyKeys(t))
        }
        // Return, and what a terminal takes as Return or as a paste that can hold one.
        let enter = combos.contains { [36, 76].contains(Int($0.code ?? 0)) && !$0.flags.contains(.maskCommand) && !$0.flags.contains(.maskShift) }
        let spaceKey = combos.contains { $0.code == 49 && $0.flags.isEmpty }
        let termEnter = Guard.runsText(bundle) && combos.contains { c in
            (c.flags.contains(.maskControl) && [46, 38, 31].contains(Int(c.code ?? 0))) || (c.flags.contains(.maskCommand) && c.code == 9) || [36, 76].contains(Int(c.code ?? 0)) }
        if termEnter { try await gate(.countdown("Run in Terminal")) }
        else if enter || spaceKey { try await gateReturn() }
        else if combos.contains(where: { [49, 36, 76].contains(Int($0.code ?? 0)) }) { let f = await focused(); if combos.contains(where: { [36, 76].contains(Int($0.code ?? 0)) }) { try await gateShiftReturn(f) } else { try await gateButton(f) } }      // with shift they press a button too
        // This task sends something, and new text came after the last countdown: he reads it first, whatever the app is.
        // A file waits in the message: the same, also when Claude forgot to confirm.
        if sends, !sendSeen, sending != nil, wrote { try await gate(.countdown(sending!)) }
        if sends { try await gateFiles() }
        // The keys before a space can move the focus to the send button, so only a single space may count as a letter.
        else if combos.contains(where: { [49, 36, 76].contains(Int($0.code ?? 0)) }) { if combos.count == 1, n == 1 { try await gateSpace(await focused()) } else { try await gateFiles() } }
        if combos.contains(where: { $0.char != nil || ($0.flags.subtracting(.maskShift).isEmpty && $0.code.map { $0 < 48 } == true && $0.code != 36) || ($0.flags.contains(.maskCommand) && $0.code == 9) }) { try await gatePassword() }
        // In Calculator, Return after a sum that ended in "=" repeats the last operation and spoils the result.
        if exec.calcHasResult, bundle == "com.apple.calculator", combos.count == 1, combos[0].flags.isEmpty, [36, 76, 24].contains(Int(combos[0].code ?? 0)) { return "OK" }
        exec.calcHasResult = false
        hud.act(Step(glyph: "command", verb: "Press", object: combos.prefix(8).map { prettyKeys($0.label) }.joined(separator: " ") + (combos.count > 8 ? " …" : "") + (n > 1 ? " ×\(n)" : "")), heard: heard)
        exec.magic?.keys(combos.map { prettyKeys($0.label) }, times: n)
        ownDraft = nil          // one send only
        let before = testFront?() ?? bundle
        for round in 0..<n {
            for (at, c) in combos.enumerated() {
                if stopped { throw UserStopped() }
                // All checks of this line were made for one app. When a key brings another app to the front, the rest needs a new step with checks of its own.
                if round + at > 0, !exec.dryRun || testFront != nil {
                    let last = combos[at > 0 ? at - 1 : combos.count - 1]
                    if !exec.dryRun {
                        if last.flags.contains(.maskCommand) || last.flags.contains(.maskControl) { try? await Task.sleep(nanoseconds: 250_000_000) }
                        else if [36, 76, 49].contains(Int(last.code ?? 0)) { try? await Task.sleep(nanoseconds: 120_000_000) }
                    }
                    if (testFront?() ?? front?.bundleIdentifier ?? "") != (testFront == nil ? bundle : before) || (testFront == nil && front?.processIdentifier != pid) { owed = .quick; throw ToolFail("Another app came to the front after \(prettyKeys(last.label)), so the other keys were not pressed. Look, and send them as a new step.") }
                }
                if round + at > 0, bundle != "com.apple.calculator", [51, 117].contains(Int(c.code ?? 0)), !c.flags.contains(.maskCommand) {
                    let last = combos[at > 0 ? at - 1 : combos.count - 1]
                    if ![51, 117].contains(Int(last.code ?? 0)) { try await gateDelete(prettyKeys(c.label)); if stopped { throw UserStopped() } }
                }
                // An earlier key of this line can have moved the focus to a button: look again right before the press.
                if round + at > 0, [49, 36, 76].contains(Int(c.code ?? 0)) {
                    var f = await focused()
                    if !exec.dryRun { for _ in 0..<4 { try? await Task.sleep(nanoseconds: 60_000_000); f = await focused(); if f != nil { break } } }
                    let same = (front?.bundleIdentifier ?? "") == bundle, plain = c.code != 49 && !c.flags.contains(.maskShift)
                    if c.code != 49, !plain { try await gateShiftReturn(f) } else if same && (sendSeen || termEnter) || !plain {
                        if c.code != 49, !exec.dryRun, await reader.address(pid: front?.processIdentifier ?? 0).isEmpty, try await gateAddress(bundle, f) {} else { try await gateButton(f) }
                    } else { try await gateReturn(); if exec.dryRun { try await gateButton(f) } }
                    // The focus is not known, so it can be any button: the user sees it first.
                    if f == nil, !exec.dryRun, !(same && (sendSeen || termEnter)) { try await gate(.countdown("Press \(prettyKeys(c.label))")) }
                    if stopped { throw UserStopped() }
                }
                await exec.press(c)
                if combos.count > 1 && !exec.dryRun { try? await Task.sleep(nanoseconds: 10_000_000) }
            }
        }
        if sends { attached = [] }
        owed = .quick
        return combos.count * n > 1 ? "Pressed \(combos.count * n) keys." : "OK"
    }

    /// Cmd+Tab, Cmd+`, a modifier with Space (Spotlight and other launchers), Control with an arrow (other desktops), function keys.
    static func leaves(_ c: KeyCombo) -> Bool {
        let k = c.code.map { Int($0) } ?? -1, mod = !c.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        return (c.flags.contains(.maskCommand) && [48, 50].contains(k)) || (mod && k == 49) || (c.flags.contains(.maskControl) && (123...126).contains(k)) || [96, 97, 98, 99, 100, 101, 103, 109, 111, 118, 120, 122].contains(k)
    }
}

// MARK: more actions for the executor

extension Executor {
    /// Scrolls by window heights, in small steps, so apps that load as you scroll keep up.
    func scroll(_ dir: String, pages: Double, in frame: CGRect) async {
        if dryRun { trace.append("scroll \(dir) \(pages)"); return }
        let area = frame.isEmpty ? screen : frame.intersection(screen)
        let p = CGPoint(x: area.midX, y: area.midY)
        if !area.insetBy(dx: 8, dy: 8).contains(cursor()) || !area.isEmpty { await moveTo(p, dragging: false) }
        let vertical = dir == "up" || dir == "down"
        if pages >= 50 {            // all the way
            for _ in 0..<14 where !stopped {
                post(CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: dir == "up" ? 60_000 : dir == "down" ? -60_000 : 0, wheel2: dir == "left" ? 60_000 : dir == "right" ? -60_000 : 0, wheel3: 0))
                try? await Task.sleep(nanoseconds: 12_000_000)
            }
            return
        }
        var left = (vertical ? area.height : area.width) * 0.82 * pages
        let sign: Double = dir == "up" || dir == "left" ? 1 : -1
        while left > 1 && !stopped {
            let step = min(left, max(120, left / 6))
            left -= step
            let d = Int32((sign * step).rounded())
            post(CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: vertical ? d : 0, wheel2: vertical ? 0 : d, wheel3: 0))
            try? await Task.sleep(nanoseconds: 9_000_000)
        }
    }

    func drag(_ a: CGPoint, _ b: CGPoint) async {
        if dryRun { trace.append("drag"); return }
        await moveTo(a, dragging: false)
        post(mouse(.leftMouseDown, at: a, flags: [])); mouseIsDown = true
        try? await Task.sleep(nanoseconds: 60_000_000)
        await moveTo(b, dragging: true, minSteps: 14)
        try? await Task.sleep(nanoseconds: 60_000_000)
        post(mouse(.leftMouseUp, at: b, flags: [])); mouseIsDown = false
    }

    /// Opens a link and returns at once. `pageLoaded` waits for the page, only if a next step needs it.
    func startURL(_ text: String) throws -> (pid: pid_t?, before: String?, host: String) {
        guard let url = Executor.webURL(text) else { throw ToolFail("Give a full https:// address.") }
        magic?.page(url.host ?? "link", in: .zero)
        if dryRun { trace.append("url \(text)"); return (nil, nil, url.host ?? "") }
        let browser = NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { running($0) }
        let before = browser.flatMap { Executor.windowTitle(pid: $0.processIdentifier) }
        guard NSWorkspace.shared.open(url) else { throw ToolFail("The browser did not open this address.") }
        lastInputAt = Date()
        return (browser?.processIdentifier, before, url.host ?? "")
    }

    func pageLoaded(pid: pid_t?, before: String?, host: String, reader r: ScreenReader) async {
        let t0 = Date()
        defer { magic?.pageDone() }
        guard let pid else { await settle(cap: 4, frames: 4, minTime: 0.6); return }
        var changed = false
        while Date().timeIntervalSince(t0) < 4 && !stopped {
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let now = Executor.windowTitle(pid: pid) else { break }
            if now != before { changed = true }
            if changed && !Executor.loadingTitle(now, host: host) {
                // The title comes before the page. Wait for the page itself, but not for its last pictures.
                func bare(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
                let t1 = Date()
                while Date().timeIntervalSince(t1) < 2.5 && !stopped {
                    // Another host is a redirect: accept it after a second.
                    if let p = await r.page(pid: pid), p.loaded, !p.host.isEmpty, bare(p.host).hasSuffix(bare(host)) || Date().timeIntervalSince(t1) > 1 { break }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                break
            }
        }
        Log.write(String(format: "page ready after %.2fs", Date().timeIntervalSince(t0)))
    }
}
