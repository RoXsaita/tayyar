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
    var pauseTimer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        hud = HUD()
        exec = Executor(cfg: cfg)
        agent = Agent(cfg: cfg, exec: exec, hud: hud)
        exec.onAction = { [weak self] s in self?.hud.show("◆ \(s)", self?.agent.heard ?? "") }
        listener = Listener(locale: cfg.locale)
        listener.onText = { [weak self] t, final in self?.heard(t, final: final) }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: "Tayyar")
        let menu = NSMenu()
        menu.addItem(withTitle: "Tayyar: hold or tap the right ⌥ key to talk", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Backup: ⌃⌥⌘Space", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Esc Esc stops it", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let dry = menu.addItem(withTitle: "Dry run (no clicks)", action: #selector(toggleDry(_:)), keyEquivalent: "")
        dry.target = self; dry.state = cfg.dryRun ? .on : .off
        let log = menu.addItem(withTitle: "Open log", action: #selector(openLog), keyEquivalent: "")
        log.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu

        hotkey.onDown = { [weak self] in self?.hotDown() }
        hotkey.onUp = { [weak self] in self?.hotUp() }
        let hk = hotkey.register()
        askPermissions()
        let tapOK = esc.start()
        esc.onEsc = { [weak self] in self?.escPressed() }
        esc.onRightOption = { [weak self] down in self?.rightOption(down) }
        esc.onOtherKey = { [weak self] in guard let self else { return }; self.chord = true; if self.esc.rightOptionDown { self.cancelChord() } }
        agent.canAct = { [weak self] in
            guard let self else { return (false, "") }
            if !AXIsProcessTrusted() { return (false, "Allow Accessibility for Tayyar in System Settings, Privacy.") }
            if self.esc.tap == nil && !self.esc.start() { return (false, "The Esc stop key cannot start. Allow Accessibility or Input Monitoring for Tayyar.") }
            return (true, "")
        }
        Log.write("launch model=\(cfg.model) effort=\(cfg.effort) locale=\(cfg.locale) onDevice=\(listener.onDevice) hotkey=\(hk) escTap=\(tapOK) auth=\(agent.auth.kind) ax=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess()) shot=\(exec.shotW)x\(exec.shotH)")
        agent.auth.refreshInBackground()
        hud.show("✈︎ Tayyar is ready", !agent.hasCredential ? "Not signed in to the Claude API yet" : "Hold or tap the right ⌥ key and talk", hideAfter: 3)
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

    @objc func openLog() { NSWorkspace.shared.open(Log.url) }

    // MARK: talk

    // Right Option: hold to talk, or tap to start and stop on silence. Ignored when used with another key.
    var chord = false
    var roptAt = Date()
    var roptHolding = false

    var roptStopTap = false

    /// The mic starts at once on key down, so the first word is never clipped. A chord (right Option + another key) cancels it.
    func rightOption(_ down: Bool) {
        if down {
            chord = false; roptAt = Date()
            if listening && tapMode { roptStopTap = true; return }
            roptStopTap = false
            pressAt = Date(); tapMode = false
            startListening()
        } else {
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
        if !agent.running || final { hud.show(final ? "◆ Working" : "● Listening", t) }
        if final {
            listening = false; pauseTimer?.invalidate()
            Log.write("final speech: \(t.count) chars after \(String(format: "%.2f", Date().timeIntervalSince(pressAt)))s")
            if t.isEmpty { hud.hide() } else { agent.kick() }
        }
    }

    func escPressed() {
        if agent.countdownActive { agent.countdownStopped = true; return }
        if Date().timeIntervalSince(lastEsc) < 0.7 {
            listener.cancel(); listening = false; pauseTimer?.invalidate()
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
        case "--run":
            // Test: act on typed words, as if spoken. --dry: real screenshots, no clicks. --max N: round limit.
            var cfg = Config.load()
            if args.contains("--dry") { cfg.dryRun = true }
            if let i = args.firstIndex(of: "--model"), i + 1 < args.count { cfg.model = args[i + 1] }
            let hud = HUD()
            let ex = Executor(cfg: cfg)
            let ag = Agent(cfg: cfg, exec: ex, hud: hud)
            if let i = args.firstIndex(of: "--max"), i + 1 < args.count, let n = Int(args[i + 1]) { ag.maxRounds = n }
            ex.onAction = { s in hud.show("◆ \(s)", args[2]) }
            let esc = EscWatch(); _ = esc.start()
            var last = Date.distantPast
            esc.onEsc = { if ag.countdownActive { ag.countdownStopped = true } else if Date().timeIntervalSince(last) < 0.7 { ag.stopAll() } else { last = Date() } }
            ag.newUtterance()
            // Speaking a sentence takes about 3 s; the warm-up runs in that time. The timer then starts when the words are final.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            ag.utteranceStart = Date()
            ag.update(args[2], final: true)
            ag.running = true
            await ag.runTask()
            try? await Task.sleep(nanoseconds: 2_000_000_000)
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
