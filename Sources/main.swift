import AppKit
import AVFoundation
import Speech

@MainActor final class App: NSObject, NSApplicationDelegate {
    var cfg = Config.load()
    var hud: HUD!
    var exec: Executor!
    var agent: Agent!
    var listener: Listener!
    let hotkey = HotKey()
    let esc = EscWatch()
    var status: NSStatusItem!

    var listening = false
    var tapMode = false
    var pressAt = Date()
    var lastEsc = Date.distantPast
    var lastText = ""
    var lastChange = Date()
    var magic: Magic!
    var pauseTimer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        hud = HUD()
        exec = Executor(cfg: cfg)
        agent = Agent(cfg: cfg, exec: exec, hud: hud)
        exec.onAction = { [weak self] s in self?.hud.show("◆ \(s)", self?.agent.heard ?? "") }
        magic = Magic()
        exec.magic = magic
        hud.countdownSeconds = cfg.countdownSeconds
        listener = Listener(locale: cfg.locale)
        listener.onText = { [weak self] t, final in self?.heard(t, final: final) }
        listener.onLevel = { [weak self] v in self?.hud.level(v) }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: "Tayyar")
        let menu = NSMenu()
        menu.addItem(withTitle: "Tayyar: hold or tap the \(talkLabel) key to talk", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Backup: ⌃⌥⌘Space", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Esc Esc stops it", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let dry = menu.addItem(withTitle: "Dry run (no clicks)", action: #selector(toggleDry(_:)), keyEquivalent: "")
        dry.target = self; dry.state = cfg.dryRun ? .on : .off
        let modelItem = menu.addItem(withTitle: "Model", action: nil, keyEquivalent: "")
        let models = NSMenu()
        for (title, id) in App.models {
            let it = models.addItem(withTitle: title, action: #selector(pickModel(_:)), keyEquivalent: "")
            it.target = self; it.representedObject = id; it.state = cfg.model == id ? .on : .off
        }
        if !App.models.contains(where: { $0.1 == cfg.model }) {
            let it = models.addItem(withTitle: cfg.model, action: #selector(pickModel(_:)), keyEquivalent: "")
            it.target = self; it.representedObject = cfg.model; it.state = .on
        }
        modelItem.submenu = models
        let log = menu.addItem(withTitle: "Open log", action: #selector(openLog), keyEquivalent: "")
        log.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu

        hotkey.onDown = { [weak self] in self?.hotDown() }
        hotkey.onUp = { [weak self] in self?.hotUp() }
        let hk = hotkey.register()
        askPermissions()
        esc.talk = TalkKey(cfg.talkKey) ?? TalkKey("right-option")!
        let tapOK = esc.start()
        esc.onEsc = { [weak self] in self?.escPressed() }
        esc.onTalkKey = { [weak self] down in self?.talkKey(down) }
        esc.onOtherKey = { [weak self] in guard let self else { return }; self.chord = true; self.armTimer?.invalidate(); if self.esc.talkDown { self.cancelChord() } }
        agent.canAct = { [weak self] in
            guard let self else { return (false, "") }
            if !AXIsProcessTrusted() { return (false, "Allow Accessibility for Tayyar in System Settings, Privacy.") }
            if self.esc.tap == nil && !self.esc.start() { return (false, "The Esc stop key cannot start. Allow Accessibility or Input Monitoring for Tayyar.") }
            return (true, "")
        }
        Log.write("launch model=\(cfg.model) effort=\(cfg.effort) locale=\(cfg.locale) onDevice=\(listener.onDevice) hotkey=\(hk) escTap=\(tapOK) talkKey=\(cfg.talkKey) arm=\(Int(cfg.talkArmMs)) auth=\(agent.auth.kind) ax=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess()) shot=\(exec.shotW)x\(exec.shotH)")
        agent.auth.refreshInBackground()
        hud.show("✈︎ Tayyar is ready", !agent.hasCredential ? "Not signed in to the Claude API yet" : "Hold or tap the \(talkLabel) key and talk", hideAfter: 3)
    }

    func askPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { ok in Log.write("mic permission \(ok)") }
        SFSpeechRecognizer.requestAuthorization { s in Log.write("speech permission \(s.rawValue)") }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        Log.write("accessibility \(AXIsProcessTrustedWithOptions(opts))")
    }

    @objc func toggleDry(_ item: NSMenuItem) {
        cfg.dryRun.toggle(); exec.dryRun = cfg.dryRun; agent.cfg.dryRun = cfg.dryRun
        item.state = cfg.dryRun ? .on : .off
    }

    static let models: [(String, String)] = [
        ("Haiku 5.5 (fastest)", "claude-haiku-5-5"),
        ("Sonnet 5.5 (smarter, slower)", "claude-sonnet-5-5"),
        ("Opus 5.5 (smartest, slowest)", "claude-opus-5-5"),
    ]

    /// Model choice in the menu bar: used from the next task on, and kept in the settings file.
    @objc func pickModel(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        cfg.model = id
        agent.setModel(id)
        Config.save(key: "model", value: id)
        item.menu?.items.forEach { $0.state = ($0.representedObject as? String) == id ? .on : .off }
        hud.show("✓ Model", item.title, hideAfter: 2)
    }

    @objc func openLog() { NSWorkspace.shared.open(Log.url) }

    // MARK: talk

    // Talk key (right Option by default, "talkKey" in config.json): hold to talk, or tap to start and stop on silence.
    // Ignored when used with another key.
    var chord = false
    var armTimer: Timer?
    var talkLabel: String { TalkKey(cfg.talkKey)?.label ?? "right ⌥" }
    var roptAt = Date()
    var roptHolding = false

    var roptStopTap = false

    /// The mic starts on key down (after talkArmMs, if set), so the first word is not clipped. A chord (talk key + another key) cancels it.
    func talkKey(_ down: Bool) {
        if down {
            chord = false; roptAt = Date()
            if listening && tapMode { roptStopTap = true; return }
            roptStopTap = false
            pressAt = Date(); tapMode = false
            armTimer?.invalidate()
            if cfg.talkArmMs <= 0 { startListening(); return }
            armTimer = Timer.scheduledTimer(withTimeInterval: cfg.talkArmMs / 1000, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.esc.talkDown, !self.chord, !self.listening else { return }
                    self.startListening()
                }
            }
        } else {
            if let t = armTimer, t.isValid {        // let go before the arm time: a tap, unless it was a chord
                t.invalidate()
                if !chord && Date().timeIntervalSince(roptAt) < 0.3 { startListening(); tapMode = true }
                return
            }
            if roptStopTap { roptStopTap = false; stopListening(); return }
            if chord { cancelChord(); return }
            if Date().timeIntervalSince(roptAt) < 0.3 { tapMode = true } else { stopListening() }
        }
    }

    /// Right Option was used with another key, so it was not a talk press. Always end the listening.
    func cancelChord() {
        guard listening else { return }
        if agent.running { stopListening(); return }
        listener.cancel(); listening = false; pauseTimer?.invalidate()
        magic.penEnabled(false)
        Log.write("listen cancel: chord")
        hud.hide()
    }

    func hotDown() {
        if esc.tap == nil { Log.write("esc tap retry \(esc.start())") }
        if listening && tapMode { stopListening(); return }
        pressAt = Date(); tapMode = false
        startListening()
    }

    func hotUp() {
        guard listening else { return }
        if Date().timeIntervalSince(pressAt) < 0.35 { tapMode = true } else { stopListening() }
    }

    func startListening() {
        lastText = ""; lastChange = Date()
        do { try listener.start() } catch {
            hud.show("✕ Microphone", (error as? ToolFail)?.msg ?? error.localizedDescription, hideAfter: 4); return
        }
        agent.newUtterance()                 // screenshot + warm-up after the mic runs
        magic.clearInk()
        magic.penEnabled(true)               // while you talk, you can draw on the screen to point
        listening = true
        Log.write("listen start")
        hud.show("● Listening", "")
        pauseTimer?.invalidate()
        pauseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stopListening() {
        guard listening else { return }
        magic.penEnabled(false)
        listening = false
        pauseTimer?.invalidate()
        Log.write("listen stop")
        listener.stop()
    }

    func tick() {
        guard listening else { return }
        let quiet = Date().timeIntervalSince(lastChange) * 1000
        let words = lastText.split(separator: " ").count
        // Start acting on a short pause, before the sentence ends.
        if words >= 2 && quiet >= cfg.startAfterPauseMs && !agent.running { agent.kick() }
        if tapMode && !lastText.isEmpty && quiet >= cfg.tapSilenceMs { stopListening() }
        if tapMode && lastText.isEmpty && quiet >= 6000 { stopListening() }
    }

    func heard(_ t: String, final: Bool) {
        if t != lastText { lastText = t; lastChange = Date() }
        agent.update(t, final: final)
        if !final, agent.wantsEarlyKick(t) { agent.kick() }      // the first clause is complete: start while the user talks
        if !agent.running || final { hud.show(final ? "◆ Working" : "● Listening", t) }
        if final {
            listening = false; pauseTimer?.invalidate()
            magic.penEnabled(false)
            Log.write("final speech: \(t.count) chars after \(String(format: "%.2f", Date().timeIntervalSince(pressAt)))s")
            if t.isEmpty { hud.hide() } else { agent.kick() }
        }
    }

    func escPressed() {
        if agent.countdownActive { agent.countdownStopped = true; return }
        if Date().timeIntervalSince(lastEsc) < 0.7 {
            listener.cancel(); listening = false; pauseTimer?.invalidate()
            magic.penEnabled(false)
            agent.stopAll()
            lastEsc = .distantPast
        } else {
            lastEsc = Date()
        }
    }
}

// MARK: command line

let args = CommandLine.arguments
if args.count > 1 {
    Log.echo = true
    let sema = DispatchSemaphore(value: 0)
    Task { @MainActor in
        switch args[1] {
        case "--selftest": exit(await SelfTest.run() ? 0 : 1)
        case "--address":
            // Debug: the address field of the default browser, as the app reads it.
            let t0 = Date()
            let app = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!).flatMap { u in
                NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == u.standardizedFileURL } }
            print(app.flatMap { Executor.browserAddress(pid: $0.processIdentifier) } ?? "nil", String(format: "(%.3fs)", Date().timeIntervalSince(t0)))
            exit(0)
        case "--run":
            // Test: act on typed words, as if spoken. --dry: real screenshots, no clicks. --max N: round limit.
            var cfg = Config.load()
            if args.contains("--dry") { cfg.dryRun = true }
            if args.contains("--no-early") { cfg.earlyKick = false }
            if let i = args.firstIndex(of: "--model"), i + 1 < args.count { cfg.model = args[i + 1] }
            let hud = HUD()
            let ex = Executor(cfg: cfg)
            if !args.contains("--plain") { ex.magic = Magic() }
            hud.countdownSeconds = cfg.countdownSeconds
            let ag = Agent(cfg: cfg, exec: ex, hud: hud)
            if let i = args.firstIndex(of: "--max"), i + 1 < args.count, let n = Int(args[i + 1]) { ag.maxRounds = n }
            ex.onAction = { s in hud.show("◆ \(s)", args[2]) }
            let esc = EscWatch(); _ = esc.start()
            var last = Date.distantPast
            esc.onEsc = { if ag.countdownActive { ag.countdownStopped = true } else if Date().timeIntervalSince(last) < 0.7 { ag.stopAll() } else { last = Date() } }
            ag.newUtterance()
            // Speaking a sentence takes about 3 s; the warm-up runs in that time. The words arrive one by one, as live
            // speech-to-text gives them, and the caption shows them (for demos). The timer then starts when the words are final.
            let words = args[2].split(separator: " ").map(String.init)
            let step = UInt64(2_700_000_000 / max(1, words.count))
            for i in 1...max(1, words.count) {
                hud.show("● Listening", words.prefix(i).joined(separator: " "))
                if !args.contains("--no-partials") {
                    let part = words.prefix(i).joined(separator: " ")
                    ag.update(part, final: false)
                    if ag.wantsEarlyKick(part) { ag.kick() }
                }
                for j in 0..<3 { hud.level(Float((i + j) % 4) / 3 * 0.9); try? await Task.sleep(nanoseconds: step / 3) }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            ag.utteranceStart = Date()
            ag.update(args[2], final: true)
            if ag.running { await ag.loop?.value } else { ag.running = true; await ag.runTask() }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        case "--magicdemo":
            // Visual check of the overlay only: no clicks, no keys, no API.
            let hud = HUD(); let m = Magic()
            hud.show("● Listening", "Open the calculator and work out")
            for i in 0..<12 { hud.level(Float(i % 4) / 3); try? await Task.sleep(nanoseconds: 80_000_000) }
            m.working(true)
            hud.show("◆ Opening Calculator", "Open the calculator and work out 12 times 37")
            let t = m.glide(to: CGPoint(x: 700, y: 420)); m.ripple(at: CGPoint(x: 700, y: 420), delay: t)
            try? await Task.sleep(nanoseconds: 450_000_000)
            m.say("⌨︎  12*37=")
            m.mark(.circle, rect: CGRect(x: 900, y: 300, width: 220, height: 60), text: "Settings are here")
            try? await Task.sleep(nanoseconds: 700_000_000)
            let out = args.count > 2 ? args[2] : "/tmp/magic.png"
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", out]
            try? p.run(); p.waitUntilExit()
            hud.show("▲ Sending in 3", "Send the email to Andrew"); try? await Task.sleep(nanoseconds: 400_000_000)
            let p2 = Process(); p2.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p2.arguments = ["-x", out.replacingOccurrences(of: ".png", with: "-2.png")]
            try? p2.run(); p2.waitUntilExit()
            m.working(false); hud.show("✓ Done", "12 times 37 is 444.", hideAfter: 1)
            try? await Task.sleep(nanoseconds: 700_000_000)
            let p3 = Process(); p3.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p3.arguments = ["-x", out.replacingOccurrences(of: ".png", with: "-3.png")]
            try? p3.run(); p3.waitUntilExit()
        case "--dump-body":
            // Test: print the request body (no messages) so a timing probe can send the same shape.
            var cfg = Config.load()
            if let i = args.firstIndex(of: "--model"), i + 1 < args.count { cfg.model = args[i + 1] }
            let ex = Executor(cfg: cfg); ex.fakeShots = true
            let ag = Agent(cfg: cfg, exec: ex, hud: HUD(headless: true))
            let d = try! JSONSerialization.data(withJSONObject: ["body": ag.requestBody(), "betas": ag.betas()], options: [.sortedKeys])
            FileHandle.standardOutput.write(d)
        case "--locales":
            for id in ["en-US", "en-GB", "ar-SA", "ar-AE", "ar-JO", "ar"] {
                let r = SFSpeechRecognizer(locale: Locale(identifier: id))
                print(id, r == nil ? "none" : "available=\(r!.isAvailable) onDevice=\(r!.supportsOnDeviceRecognition)")
            }
        case "--stt": await Listener.transcribeFile(args[2], locale: args.count > 3 ? args[3] : "en-US")
        case "--shot":
            let ex = Executor(cfg: Config.load())
            do {
                let b = try await ex.capture(region: nil)
                try Data(base64Encoded: b)!.write(to: URL(fileURLWithPath: args[2]))
                print("ok \(ex.shotW)x\(ex.shotH)")
            } catch { print("fail: \((error as? ToolFail)?.msg ?? error.localizedDescription)") }
        case "--status":
            print("credential: \(Auth().kind)")
            print("screen recording: \(CGPreflightScreenCaptureAccess())")
            print("accessibility: \(AXIsProcessTrusted())")
            print("speech: \(SFSpeechRecognizer.authorizationStatus().rawValue) mic: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        default: print("usage: Tayyar [--selftest | --locales | --stt FILE [locale] | --shot OUT.jpg | --status]")
        }
        exit(0)
    }
    _ = sema
    RunLoop.main.run()
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = App()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
