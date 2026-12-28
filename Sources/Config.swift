import Foundation

/// Settings. Optional file: ~/.config/tayyar/config.json (any subset of the keys below).
struct Config {
    var model = Config.defaultModel
    var effort = "low"              // low | medium | high
    var locale = "en-US"            // speech language: en-US, en-GB, ar-SA
    var arabic = true               // a second listener on this Mac for Arabic, and for Arabic mixed with English
    var countdownSeconds = 3.0      // before risky steps
    var dryRun = false              // true: reads the screen, no clicks or keys
    var glideMs = 24.0              // visible cursor glide before a click
    var maxShotWidth = 1728.0       // picture width sent to Claude (points)
    var keepSessionSeconds = 300.0  // a new request within this time continues the same conversation
    var keepSessionTokens = 40_000  // a new request starts a new conversation when the old one is longer: long ones answer later
    var titles = true               // show what Claude is thinking about, in a few words
    var early = true                // start on the request before the talk key is up
    var instant = true              // simple commands run without the model
    var startAfterPauseMs = 280.0   // the words stand still this long: start the request
    var tapSilenceMs = 1000.0       // tap mode: stop listening after this much silence
    var fallbacks = true            // server-side refusal fallback
    var speak = false               // read answers aloud
    var stayOpen = true             // a tap on the talk key opens a session that keeps listening; false: one request for each tap
    var talkKey = "right-command"    // hold-to-talk key: right-option | right-shift | right-command | fn
    var talkArmMs = 0.0             // the key must be held this long, alone, before listening starts (stops typing from starting it)
    var words: [String] = []        // names the user often says
    var about = ""                  // things the user wants Tayyar to know

    static let defaultModel = "claude-sonnet-5-6"
    static var dir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/tayyar") }

    static func load() -> Config {
        var c = Config()
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("config.json")),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return c }
        func s(_ k: String, _ p: WritableKeyPath<Config, String>) { if let v = d[k] as? String { c[keyPath: p] = v } }
        func n(_ k: String, _ p: WritableKeyPath<Config, Double>) { if let v = d[k] as? Double { c[keyPath: p] = v } }
        func b(_ k: String, _ p: WritableKeyPath<Config, Bool>) { if let v = d[k] as? Bool { c[keyPath: p] = v } }
        s("model", \.model); s("effort", \.effort); s("locale", \.locale); s("about", \.about)
        n("countdownSeconds", \.countdownSeconds); n("glideMs", \.glideMs); n("maxShotWidth", \.maxShotWidth)
        n("keepSessionSeconds", \.keepSessionSeconds); n("startAfterPauseMs", \.startAfterPauseMs); n("tapSilenceMs", \.tapSilenceMs)
        b("dryRun", \.dryRun); b("early", \.early); b("instant", \.instant); b("fallbacks", \.fallbacks); b("speak", \.speak); b("titles", \.titles); b("arabic", \.arabic); b("stayOpen", \.stayOpen)
        if let v = d["talkKey"] as? String, TalkKey(v) != nil { c.talkKey = v }
        if let v = d["talkArmMs"] as? Double { c.talkArmMs = max(0, min(v, 600)) }
        if let v = d["words"] as? [String] { c.words = v }
        c.countdownSeconds = max(1, c.countdownSeconds)
        return c
    }
}

extension Config {
    /// Writes one setting to the settings file and keeps the others.
    static func save(key: String, value: Any) {
        let url = dir.appendingPathComponent("config.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var d = ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        d[key] = value
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url, options: .atomic) }
    }
}

enum Log {
    static var echo = false
    static let url: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Tayyar")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("tayyar.log")
    }()
    static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f }()

    /// `detail` can hold words from the screen: it goes to the test console only, never to the file.
    static func write(_ s: String, detail: String = "") {
        let line = fmt.string(from: Date()) + "  " + s + "\n"
        if echo { FileHandle.standardError.write((detail.isEmpty ? line : String(line.dropLast()) + "  [" + detail + "]\n").data(using: .utf8)!) }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// Credential for the API: only the `ant auth login` sign-in. Its short-lived token comes from
/// `ant auth print-credentials --access-token`, stays in memory, and is never logged.
final class Auth {
    var token: String?
    var tokenAt = Date.distantPast
    let antPath: String? = ["/opt/homebrew/bin/ant", "/usr/local/bin/ant"].first { FileManager.default.isExecutableFile(atPath: $0) }

    func fetchToken() -> String? {
        let t = run(["auth", "print-credentials", "--access-token"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty ?? true) ? nil : t
    }

    /// Gets a fresh token off the main thread (the ant process takes ~0.2 s).
    func refreshInBackground() {
        tokenAt = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let t = self.fetchToken()
            DispatchQueue.main.async { if let t { self.token = t; self.tokenAt = Date() } }
        }
    }

    var kind: String { antSignedIn() ? "ant sign-in" : "none" }

    /// True when `ant auth status` shows an active profile. Reads status only, not the token.
    func antSignedIn() -> Bool {
        guard let out = run(["auth", "status"]) else { return false }
        return out.contains("(active) * Profile")
    }

    func run(_ args: [String]) -> String? {
        guard let ant = antPath else { return nil }
        let p = Process(); p.executableURL = URL(fileURLWithPath: ant); p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// Sets the auth header on a request. Returns false if there is no credential.
    func apply(to req: inout URLRequest, forceRefresh: Bool = false) -> Bool {
        if forceRefresh || token == nil {
            token = fetchToken(); tokenAt = Date()
        } else if Date().timeIntervalSince(tokenAt) > 600 {
            refreshInBackground()            // the old token is still valid; never block the request
        }
        guard let t = token else { return false }
        req.setValue("Bearer " + t, forHTTPHeaderField: "authorization")
        return true
    }
}

/// The modifier key that starts talking. Device flag bits tell the left and right keys apart.
struct TalkKey {
    let code: Int64, deviceMask: UInt64, label: String
    init?(_ name: String) {
        switch name {
        case "right-option":  code = 61; deviceMask = 0x40;     label = "right ⌥"
        case "right-shift":   code = 60; deviceMask = 0x04;     label = "right ⇧"
        case "right-command": code = 54; deviceMask = 0x10;     label = "right ⌘"
        case "fn":            code = 63; deviceMask = 0x800000; label = "fn"
        default: return nil
        }
    }
}
