import Foundation

/// Settings. Optional file: ~/.config/tayyar/config.json (any subset of the keys below).
struct Config {
    var model = "claude-haiku-5-5"   // fastest; pick another in the menu bar, or set "model" in ~/.config/tayyar/config.json
    var effort = "low"              // low | medium | high
    var locale = "en-US"            // speech locale, e.g. "ar-SA"
    var countdownSeconds = 3.0      // before risky actions
    var dryRun = false              // true: real screenshots, no clicks or keys
    var haikuThinkingOff = true    // Haiku and Sonnet 5.5 answer without thinking first (faster)
    var glideMs = 40.0             // visible cursor glide before a click
    var maxShotWidth = 1728.0       // screenshot width sent to Claude (points)
    var keepSessionSeconds = 120.0  // a new hotkey press within this time steers the same task
    var earlyKick = true            // start on the first clause ("open Gmail and ...") while the user still talks
    var startAfterPauseMs = 350.0   // start acting when words stop changing for this long
    var tapSilenceMs = 1400.0       // tap mode: stop listening after this much silence
    var fallbacks = true            // server-side refusal fallback
    var showUpdates = true          // progress notes in the overlay
    var talkKey = "right-option"    // hold-to-talk key: right-option | right-shift | right-command | fn
    var talkArmMs = 0.0             // the key must be held this long, alone, before listening starts (stops typing from starting it)

    static var dir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/tayyar") }

    static func load() -> Config {
        var c = Config()
        let url = dir.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: url),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return c }
        if let v = d["model"] as? String { c.model = v }
        if let v = d["effort"] as? String { c.effort = v }
        if let v = d["locale"] as? String { c.locale = v }
        if let v = d["countdownSeconds"] as? Double { c.countdownSeconds = v }
        if let v = d["dryRun"] as? Bool { c.dryRun = v }
        if let v = d["glideMs"] as? Double { c.glideMs = v }
        if let v = d["haikuThinkingOff"] as? Bool { c.haikuThinkingOff = v }
        if let v = d["maxShotWidth"] as? Double { c.maxShotWidth = v }
        if let v = d["keepSessionSeconds"] as? Double { c.keepSessionSeconds = v }
        if let v = d["startAfterPauseMs"] as? Double { c.startAfterPauseMs = v }
        if let v = d["earlyKick"] as? Bool { c.earlyKick = v }
        if let v = d["tapSilenceMs"] as? Double { c.tapSilenceMs = v }
        if let v = d["fallbacks"] as? Bool { c.fallbacks = v }
        if let v = d["showUpdates"] as? Bool { c.showUpdates = v }
        if let v = d["talkKey"] as? String, TalkKey(v) != nil { c.talkKey = v }
        if let v = d["talkArmMs"] as? Double { c.talkArmMs = max(0, min(v, 600)) }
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

/// Reads ANTHROPIC_API_KEY from the environment or from ~/.config/capcutctl/secrets.env.
/// The value is never logged or shown.
func loadAPIKey() -> String? {
    if let v = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !v.isEmpty { return v }
    let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/capcutctl/secrets.env").path
    guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    for raw in s.split(whereSeparator: \.isNewline) {
        var l = raw.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("export ") { l.removeFirst(7) }
        guard l.hasPrefix("ANTHROPIC_API_KEY=") else { continue }
        var v = String(l.dropFirst("ANTHROPIC_API_KEY=".count)).trimmingCharacters(in: .whitespaces)
        if v.count >= 2, let f = v.first, f == "\"" || f == "'", v.last == f { v = String(v.dropFirst().dropLast()) }
        return v.isEmpty ? nil : v
    }
    return nil
}

enum Log {
    static var echo = false
    static let url: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Tayyar")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("tayyar.log")
    }()
    static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f }()

    static func write(_ s: String) {
        let line = fmt.string(from: Date()) + "  " + s + "\n"
        if echo { FileHandle.standardError.write(line.data(using: .utf8)!) }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// Credential for the API. A key from the secrets file wins; otherwise the `ant auth login` sign-in,
/// whose short-lived token comes from `ant auth print-credentials --access-token`. Never logged.
final class Auth {
    let key: String?
    var token: String?
    var tokenAt = Date.distantPast
    let antPath: String? = ["/opt/homebrew/bin/ant", "/usr/local/bin/ant"].first { FileManager.default.isExecutableFile(atPath: $0) }

    init() { key = loadAPIKey() }

    func fetchToken() -> String? {
        let t = run(["auth", "print-credentials", "--access-token"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty ?? true) ? nil : t
    }

    /// Gets a fresh token off the main thread (the ant process takes ~0.2 s).
    func refreshInBackground() {
        guard key == nil else { return }
        tokenAt = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let t = self.fetchToken()
            DispatchQueue.main.async { if let t { self.token = t; self.tokenAt = Date() } }
        }
    }

    var kind: String { key != nil ? "key" : antSignedIn() ? "ant sign-in" : "none" }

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
        if let k = key { req.setValue(k, forHTTPHeaderField: "x-api-key"); return true }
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
