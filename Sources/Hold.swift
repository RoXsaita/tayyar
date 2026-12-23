import AppKit
import Carbon

/// Keys that stay down, like fingers on a keyboard: one or several at once, for a time or until they are released.
/// A key can never stay stuck. All keys go up when the task ends, stops or fails, when another app comes to the front,
/// when the Mac locks or sleeps, when no new command comes for `idleLimit` seconds, and after `keyLimit` seconds in any case.
/// If the app itself crashes or hangs, a small second process (KeyGuard) lets the keys go.
@MainActor final class Holder {
    struct Key { let code: CGKeyCode, name: String, flag: CGEventFlags; let since = Date(); var until: Date? }
    static let idleLimit = 10.0, keyLimit = 120.0, longest = 60.0
    /// A keyboard repeats the last key that went down: first after 0.4 s, then 12 times a second.
    static let repeatAfter = 0.4, repeatEvery = 1.0 / 12

    unowned let exec: Executor
    private(set) var keys: [Key] = []
    private(set) var used = false                // a key was held since `begin`
    private(set) var lost: String?               // why the keys went up without a command
    var onChange: (([(name: String, until: Date?)]) -> Void)?
    var frontPid: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var secure: () -> Bool = { IsSecureEventInputEnabled() }
    private var pid: pid_t = 0, touched = Date(), nextRepeat = Date.distantFuture, beat = Date.distantPast
    private var timer: Timer?, guardian: KeyGuard?
    private var watching: [NSObjectProtocol] = []

    init(exec: Executor) { self.exec = exec }

    var isDown: Bool { !keys.isEmpty }
    var names: String { keys.map(\.name).joined(separator: "+") }

    /// A new task: nothing is held yet.
    func begin() { letGo(nil); used = false; lost = nil }
    /// A command came, so the task is alive.
    func touch() { touched = Date() }
    func takeLost() -> String? { defer { lost = nil }; return lost }

    static let opposite: [CGKeyCode: CGKeyCode] = [123: 124, 124: 123, 125: 126, 126: 125, 0: 2, 2: 0, 13: 1, 1: 13]

    /// The keys of a hold command, or the reason why they cannot be held.
    static func parse(_ names: [String]) throws -> [(CGKeyCode, String, CGEventFlags)] {
        var out: [(CGKeyCode, String, CGEventFlags)] = []
        for n in names {
            let k = n.lowercased()
            if let m = modifierKeys[k] {
                guard m.0 == .maskShift || m.0 == .maskAlternate else { throw ToolFail("hold does not take \(n), because the Mac uses it for shortcuts. Use key for a shortcut.") }
                out.append((m.1, k, m.0)); continue
            }
            guard let c = keyCodes[k] else { throw ToolFail("Unknown key \(n). hold takes keys such as up, left, w, space, shift.") }
            guard ![53, 36, 76, 51, 117, 48].contains(c) else { throw ToolFail("\(n) cannot be held. Use key \(n).") }
            out.append((c, k, []))
        }
        guard !out.isEmpty else { throw ToolFail("hold needs a key, such as hold up.") }
        guard out.count <= 5 else { throw ToolFail("hold takes at most five keys.") }
        return out
    }

    /// Puts keys down. With `seconds` it returns when the time is over and these keys are up again; the others stay down.
    func hold(_ want: [(CGKeyCode, String, CGEventFlags)], seconds: Double?) async throws {
        touch(); used = true; lost = nil
        if exec.dryRun { exec.trace.append("hold \(want.map(\.1).joined(separator: "+"))" + (seconds.map { " \($0)" } ?? "")) }
        else { try start() }
        let until = seconds.map { Date().addingTimeInterval($0) }
        // A finger moves from left to right: the opposite key goes up first.
        for k in want { if let o = Holder.opposite[k.0], !want.contains(where: { $0.0 == o }) { up { $0.code == o } } }
        for (code, name, flag) in want {
            if let i = keys.firstIndex(where: { $0.code == code }) { if keys[i].until != nil { keys[i].until = until }; continue }   // the gas stays down
            keys.append(Key(code: code, name: name, flag: flag, until: until))
            tell()                                          // the guard knows a key before it goes down
            send(code, down: true)
            if flag.isEmpty { nextRepeat = Date().addingTimeInterval(Holder.repeatAfter) }
        }
        onChange?(keys.map { ($0.name, $0.until) })
        guard let until else { return }
        if !exec.dryRun { try await pause(until: until) }
        touch(); up { k in k.until != nil && want.contains { $0.0 == k.code } }
    }

    /// Waits while keys are down. Ends early, with an error, when the task stops or the keys were let go.
    func pause(until: Date) async throws {
        let had = isDown
        while true {
            touch()
            if exec.stopped || Task.isCancelled { letGo(nil); throw Runner.UserStopped() }
            if had, !isDown, let why = takeLost() { throw ToolFail("All keys went up: \(why).") }
            let left = until.timeIntervalSinceNow
            if left <= 0 { return }
            try? await Task.sleep(nanoseconds: UInt64(min(left, 0.02) * 1e9))
        }
    }

    func release(_ codes: [CGKeyCode]) { touch(); up { codes.contains($0.code) } }

    /// Every key goes up, now. `why` is told to the model when nobody asked for it.
    func letGo(_ why: String?) {
        if isDown { Log.write("keys up: \(why ?? "all")"); if let why { lost = why } }
        up { _ in true }
        timer?.invalidate(); timer = nil
        watching.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); DistributedNotificationCenter.default().removeObserver($0) }; watching = []
        guardian?.close(); guardian = nil
    }

    private func up(_ which: (Key) -> Bool) {
        let go = keys.filter(which)
        guard !go.isEmpty else { return }
        keys.removeAll(where: which)
        for k in go.reversed() { send(k.code, down: false) }
        if keys.last(where: { $0.flag.isEmpty }) == nil { nextRepeat = .distantFuture }
        tell()
        onChange?(keys.map { ($0.name, $0.until) })
    }

    // MARK: events

    nonisolated static func flags(_ code: CGKeyCode) -> CGEventFlags { (123...126).contains(code) ? [.maskNumericPad, .maskSecondaryFn] : [] }
    /// The modifiers that are down now, for every key event that is sent meanwhile.
    var held: CGEventFlags { keys.reduce(into: []) { $0.insert($1.flag) } }

    private func send(_ code: CGKeyCode, down: Bool, again: Bool = false) {
        let e = CGEvent(keyboardEventSource: exec.src, virtualKey: code, keyDown: down)
        e?.flags = held.union(Holder.flags(code))
        if again { e?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        if exec.dryRun { exec.trace.append("\(down ? "down" : "up") \(code)"); return }
        exec.post(e)
        // The app that got the key down must also get the key up when it is not in front any more.
        if !down, exec.postTo == nil, pid != 0, frontPid() != pid, let c = e?.copy() { c.postToPid(pid) }
    }

    private func start() throws {
        guard timer == nil else { return }
        guard !secure() else { throw ToolFail(Runner.password) }
        pid = exec.postTo ?? frontPid() ?? 0
        guard let g = KeyGuard.start(pid: pid, only: exec.postTo != nil) else { throw ToolFail("Keys cannot be held safely now, because the process that lets them go did not start.") }
        guardian = g
        let t = Timer(timeInterval: 0.015, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common); timer = t
        let ws = NSWorkspace.shared.notificationCenter
        for (n, why) in [(NSWorkspace.didActivateApplicationNotification, ""), (NSWorkspace.willSleepNotification, "the Mac goes to sleep"), (NSWorkspace.screensDidSleepNotification, "the screen went off"), (NSWorkspace.sessionDidResignActiveNotification, "another user came")] {
            watching.append(ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { why.isEmpty ? self?.tick() : self?.letGo(why) } })
        }
        watching.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.letGo("the screen was locked") } })
    }

    private func tick() {
        guard isDown else { return }
        let now = Date()
        if exec.stopped { letGo(nil); return }
        // After a hang the second process has already let the keys go.
        if !exec.dryRun, now.timeIntervalSince(beat) > 2.3 { letGo("the app was busy for too long"); return }
        if exec.postTo == nil, let f = frontPid(), f != pid { letGo("another app came to the front"); return }
        if secure() { letGo("a password field is open"); return }
        if now.timeIntervalSince(touched) > Holder.idleLimit { letGo("no new command came for \(Int(Holder.idleLimit)) seconds"); return }
        if keys.contains(where: { now.timeIntervalSince($0.since) > Holder.keyLimit }) { letGo("a key was down for \(Int(Holder.keyLimit)) seconds, which is the limit"); return }
        // Space does not repeat: the focus can move while it is down, and each repeat could press another button.
        if now >= nextRepeat, let k = keys.last(where: { $0.flag.isEmpty }), k.code != 49 { send(k.code, down: true, again: true); nextRepeat = now.addingTimeInterval(Holder.repeatEvery) }
        if now.timeIntervalSince(beat) > 0.4 { tell() }
    }

    private func tell() {
        guard !exec.dryRun, let g = guardian else { return }
        beat = Date()
        if !g.tell(keys.map(\.code)), isDown {
            guardian = KeyGuard.start(pid: pid, only: exec.postTo != nil)
            if guardian?.tell(keys.map(\.code)) != true { let k = keys; keys = []; for x in k { send(x.code, down: false) }; lost = "the process that lets keys go has ended"; onChange?([]) }
        }
    }
}

/// The second process. It knows which keys are down. When the app is gone, or silent for 2.5 seconds, it lets them go.
final class KeyGuard {
    private let task: Process, pipe: Pipe
    private init(_ t: Process, _ p: Pipe) { task = t; pipe = p }

    static func start(pid: pid_t, only: Bool) -> KeyGuard? {
        guard let exe = Bundle.main.executableURL else { return nil }
        let t = Process(), input = Pipe(), output = Pipe()
        t.executableURL = exe; t.arguments = ["--keyguard", String(pid), only ? "only" : "all"]
        t.standardInput = input; t.standardOutput = output; t.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try t.run() } catch { return nil }
        var p = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var b: UInt8 = 0
        guard poll(&p, 1, 1500) == 1, read(p.fd, &b, 1) == 1 else { t.terminate(); return nil }
        return KeyGuard(t, input)
    }
    func tell(_ codes: [CGKeyCode]) -> Bool {
        let s = Array((codes.map(String.init).joined(separator: " ") + "\n").utf8)
        return write(pipe.fileHandleForWriting.fileDescriptor, s, s.count) == s.count
    }
    func close() { try? pipe.fileHandleForWriting.close() }
    var processID: pid_t { task.processIdentifier }

    /// Runs in the second process.
    static func main(pid: pid_t, only: Bool) -> Never {
        for s in [SIGTERM, SIGINT, SIGHUP] { signal(s, SIG_IGN) }      // it ends when the app's end of the pipe closes
        var down: [CGKeyCode] = [], rest = "", last = Date()
        let src = CGEventSource(stateID: .hidSystemState)
        func letGo() {
            for c in down.reversed() {
                let e = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: false)
                e?.flags = Holder.flags(c); e?.setIntegerValueField(.eventSourceUserData, value: MAGIC)
                if !only { e?.post(tap: .cghidEventTap) }
                if pid > 0 { e?.postToPid(pid) }
            }
            if !down.isEmpty { usleep(50_000) }
            down = []
        }
        _ = write(1, "r", 1)
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, 250)
            if r > 0 {
                let n = read(0, &buf, buf.count)
                if n <= 0 { letGo(); exit(0) }
                rest += String(decoding: buf[0..<n], as: UTF8.self); last = Date()
                while let i = rest.firstIndex(of: "\n") { down = rest[..<i].split(separator: " ").compactMap { CGKeyCode($0) }; rest = String(rest[rest.index(after: i)...]) }
            } else if !down.isEmpty, Date().timeIntervalSince(last) > 2.5 { letGo() }
        }
    }
}
