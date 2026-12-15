import Foundation

/// Settings. Optional file: ~/.config/tayyar/config.json (any subset of the keys below).
struct Config {
    var model = "claude-opus-5-5"
    var effort = "low"              // low | medium | high
    var locale = "en-US"            // speech locale, e.g. "ar-SA"
    var countdownSeconds = 3.0      // before risky actions
    var dryRun = false              // true: real screenshots, no clicks or keys
    var glideMs = 120.0             // visible cursor glide before a click
    var maxShotWidth = 1728.0       // screenshot width sent to Claude (points)
    var keepSessionSeconds = 120.0  // a new hotkey press within this time steers the same task
    var startAfterPauseMs = 600.0   // start acting when words stop changing for this long
    var tapSilenceMs = 1400.0       // tap mode: stop listening after this much silence
    var fallbacks = true            // server-side refusal fallback
    var showUpdates = true          // progress notes in the overlay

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
        if let v = d["maxShotWidth"] as? Double { c.maxShotWidth = v }
        if let v = d["keepSessionSeconds"] as? Double { c.keepSessionSeconds = v }
        if let v = d["startAfterPauseMs"] as? Double { c.startAfterPauseMs = v }
        if let v = d["tapSilenceMs"] as? Double { c.tapSilenceMs = v }
        if let v = d["fallbacks"] as? Bool { c.fallbacks = v }
        if let v = d["showUpdates"] as? Bool { c.showUpdates = v }
        return c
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
