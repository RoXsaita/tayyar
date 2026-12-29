import AppKit
import AVFoundation
import Carbon
import SwiftUI

@MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var cfg = Config.load()
    let reader = ScreenReader()
    var hud: HUD!
    var exec: Executor!
    var runner: Runner!
    var brain: Brain!
    var listener: Listener!
    var magic: Magic!
    var model: Model!
    let hotkey = HotKey()
    let esc = EscWatch()
    let typeBox = TypeBox()
    let firstKey = FirstKey()
    var ear: OpenEar!, talk: OpenTalk!, talkTimer: Timer?       // the open session
    let pill = PillClick()
    let voice = AVSpeechSynthesizer()
    var status: NSStatusItem!
    var window: NSWindow?

    var listening = false, tapMode = false
    var pressAt = Date(), lastEsc = Date.distantPast
    var lastText = "", lastChange = Date()
    var pauseTimer: Timer?, permTimer: Timer?

    static let models: [(String, String)] = [
        ("Sonnet 5.6 (best)", "claude-sonnet-5-6"),
        ("Haiku 5.5 (cheapest)", "claude-haiku-5-5"),
        ("Opus 5.5 (slower)", "claude-opus-5-5"),
    ]

    /// --taptest: no key watcher, no microphone, nothing to see and nothing kept.
    var test = false

    func applicationDidFinishLaunching(_ n: Notification) {
        let stage = Stage()
        if test { stage.panel?.alphaValue = 0; cfg = Config(); cfg.dryRun = true }
        hud = HUD(stage: stage); exec = Executor(cfg: cfg); magic = Magic(stage: stage, hud: hud); exec.magic = magic
        runner = Runner(exec: exec, reader: reader, hud: hud)
        exec.holder.onChange = { [weak self] k in self?.magic.held(k.map { (prettyKeys($0.name), $0.until) }) }
        brain = Brain(cfg: cfg, runner: runner, reader: reader, hud: hud)
        model = Model(cfg)
        model.changed = { [weak self] c in self?.apply(c) }
        brain.onRunning = { [weak self] on in self?.magic.working(on); if !on { self?.magic.clearInk(after: 1) } ; self?.icon(); if !on { self?.talk?.free() } }
        brain.onDone = { [weak self] words, reply, s, cost, how in
            guard let self else { return }
            defer { self.talk.ended(how) }
            if how == "ignored" || self.test { return }                     // talk that was not for Tayyar is not kept
            self.model.add(Past(at: Date(), words: words, reply: reply, seconds: s, cost: cost, how: how))
            if self.cfg.speak, how != "instant", how != "stopped" { self.speak(reply) }
        }
        brain.onAsk = { [weak self] in guard let self, !self.listening, !self.talk.isOpen else { return }; self.tapMode = true; self.startListening(); self.tapMode = true }
        brain.canAct = { [weak self] in
            guard let self else { return (false, "") }
            if !AXIsProcessTrusted() { self.showWindow("Setup"); return (false, "Allow Accessibility for Tayyar.") }
            if self.esc.tap == nil && !self.esc.start() { return (false, "The Esc stop key cannot start. Allow Accessibility for Tayyar.") }
            return (true, "")
        }
        runner.isListening = { [weak self] in guard let self else { return false }; return self.listening || !self.listener.finished }
        makeTalk()
        makeListener()
        makeMenu()

        if test { return }
        hotkey.onDown = { [weak self] in self?.hotDown() }
        hotkey.onUp = { [weak self] in self?.hotUp() }
        hotkey.onType = { [weak self] in self?.typeInstead() }
        let hk = hotkey.register()
        typeBox.warm()
        typeBox.onSubmit = { [weak self] t in self?.typed(t) }
        typeBox.past = { [weak self] in var seen = Set<String>(); return (self?.model.history ?? []).map(\.words).filter { seen.insert($0).inserted } }
        esc.talk = TalkKey(cfg.talkKey) ?? TalkKey("right-command")!
        let tapOK = AXIsProcessTrusted() && esc.start()
        esc.onEsc = { [weak self] in self?.escPressed() }
        esc.onTalkKey = { [weak self] down in self?.talkKey(down) }
        esc.onOtherKey = { [weak self] in
            guard let self else { return }
            self.chord = true; self.armTimer?.invalidate()
            if self.esc.talkDown { self.cancelChord() } else { self.tookOver("key") }
        }
        esc.onMouseDown = { [weak self] in
            guard let self else { return }
            // The talk key with a click is a shortcut, such as Command+click. Once Tayyar listens, a click draws.
            if self.esc.talkDown, !self.listening { self.chord = true; self.armTimer?.invalidate() }
            self.tookOver("click")
        }

        // Browsers and Electron apps build their element list when asked; ask before the first request.
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular { reader.wake(a) }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.reader.wake(a) }
        }
        Log.write("launch 3.8 model=\(cfg.model) effort=\(cfg.effort) locale=\(cfg.locale) hotkey=\(hk) escTap=\(tapOK) talkKey=\(cfg.talkKey) ax=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess()) mic=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        brain.auth.refreshInBackground()
        model.refresh()
        if !AXIsProcessTrusted() || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { showWindow("Setup") }
        else { hud.show("✈︎ Tayyar is ready", "Hold \(talkLabel) and talk", hideAfter: 3) }
        // Permissions can change while the app runs; the Esc watcher must start as soon as it may.
        permTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.esc.tap == nil, AXIsProcessTrusted() { Log.write("esc watcher started: \(self.esc.start())"); for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular { self.reader.wake(a) } }
                if self.window?.isVisible == true { self.model.refresh() }
            }
        }
    }

    func makeListener() {
        listener?.cancel()
        listener = Listener(locale: cfg.locale)
        listener.onText = { [weak self] t, final in MainActor.assumeIsolated { self?.heard(t, final: final) } }
        listener.onLevel = { [weak self] v in MainActor.assumeIsolated { self?.hud.level(v) } }
        listener.second = cfg.arabic && cfg.locale.hasPrefix("en")
        if listener.second { Ears.shared.start() }
        listener.prepare()
        ear?.close()
        ear = OpenEar(locale: cfg.locale)
        ear.hints = { [weak self] in self?.hints() ?? [] }
        ear.onText = { [weak self] t, final, sure in if final { Log.write(String(format: "open words: %d, sure %.2f", t.split(separator: " ").count, sure)); self?.talk.final(t, sure: sure) } else { self?.talk.partial(t) } }
        ear.onLevel = { [weak self] v in self?.hud.level(v) }
        ear.onLost = { [weak self] in self?.talk.close("microphone"); self?.hud.show("✕ Microphone", "It went away. Tap to open Tayyar again.", hideAfter: 5) }
        if cfg.stayOpen { ear.prepare() }
    }

    func makeTalk() {
        talk = OpenTalk(brain: brain, hud: hud, secure: { IsSecureEventInputEnabled() })
        runner.yesKey = talkLabel; hud.closeHint = "Tap \(talkLabel) to close"
        brain.openNote = { [weak self] in self?.talk.note ?? "" }
        talk.openEar = { [weak self] in try self?.ear.open() }
        talk.closeEar = { [weak self] in self?.ear.close() }
        talk.cutEar = { [weak self] q in self?.ear.cut(quiet: q) }
        talk.others = { Others.now() }
        talk.onChange = { [weak self] on in
            guard let self else { return }
            self.talkTimer?.invalidate(); self.talkTimer = nil
            self.hud.micOpen = Mic.shared.isOpen; self.icon(); self.pill.off()
            guard on else { return }
            self.talkTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated {
                guard let self else { return }
                if self.typeBox.isOpen { self.talk.touch() }
                self.talk.tick()
                self.hud.micOpen = Mic.shared.isOpen
                // A click on the pill opens the typing card. Never while a task runs: Tayyar's own clicks must go through.
                if self.talk.isOpen, !self.brain.running, !self.typeBox.isOpen, !self.test { self.pill.on(self.hud.place) } else { self.pill.off() }
            } }
        }
        pill.click = { [weak self] in self?.typeInstead() }
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.talk.close("sleep") } }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.talk.close("lock") } }
    }

    /// A tap on the talk key. Closed: open a session. Open: the answer yes when a question waits, else close.
    func tapTalk(at: Date) {
        if runner.asking { runner.answer(true, at: at); return }
        if talk.isOpen { talk.close("tap"); return }
        voice.stopSpeaking(at: .immediate)
        magic.clearInk()
        do { try talk.open() } catch {
            let why = (error as? ToolFail)?.msg ?? (error as? Mic.Why)?.words ?? "It did not start. Try again."
            Log.write("open session failed: \(error)")
            hud.show("✕ Microphone", why, hideAfter: 5)
            if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { showWindow("Setup") }
        }
    }

    func apply(_ c: Config) {
        let speech = c.locale != cfg.locale || c.arabic != cfg.arabic || c.stayOpen != cfg.stayOpen, m = c.model != cfg.model || c.about != cfg.about || c.words != cfg.words
        cfg = c
        if speech || !c.stayOpen { talk.close("settings") }
        exec.dryRun = c.dryRun; exec.glideMs = c.glideMs
        runner.countdownSeconds = c.countdownSeconds
        brain.cfg = c
        if m && !brain.running { brain.fresh() }
        esc.talk = TalkKey(c.talkKey) ?? esc.talk
        runner.yesKey = talkLabel; hud.closeHint = "Tap \(talkLabel) to close"
        if speech { makeListener() }
        makeMenu()
    }

    // MARK: menu and window

    func icon() {
        status?.button?.image = Brand.menuIcon(listening: listening || talk?.isOpen == true, working: brain.running)
        status?.button?.setAccessibilityLabel("Tayyar")
    }

    func makeMenu() {
        if status == nil { status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        icon()
        let menu = NSMenu()
        func add(_ t: String, _ a: Selector?, _ k: String = "") { let i = menu.addItem(withTitle: t, action: a, keyEquivalent: k); if a != nil { i.target = self } }
        add("Hold \(talkLabel) and talk", nil)
        if cfg.stayOpen { add("Tap \(talkLabel): Tayyar stays open for more requests", nil) }
        add("Esc Esc stops it", nil)
        menu.addItem(.separator())
        add("Type a request…   ⌃⌥⌘T", #selector(typeInstead))
        add("New conversation", #selector(newTalk))
        add("History…", #selector(openHistory))
        add("Settings…", #selector(openSettings), ",")
        add("Setup and permissions…", #selector(openSetup))
        menu.addItem(.separator())
        add("Open the log", #selector(openLog))
        menu.addItem(withTitle: "Quit Tayyar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    }
    @objc func openLog() { NSWorkspace.shared.open(Log.url) }
    @objc func openHistory() { showWindow("History") }
    @objc func openSettings() { showWindow("Settings") }
    @objc func openSetup() { showWindow("Setup") }
    @objc func newTalk() { brain.fresh(); brain.past = []; brain.notes = []; brain.instant.last = nil; hud.show("✓ New conversation", "", hideAfter: 1.5) }

    func showWindow(_ pane: String) {
        Log.write("window: \(pane)")
        model.pane = pane; model.refresh()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: Panel.size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Tayyar"; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.isMovableByWindowBackground = true
            w.appearance = NSAppearance(named: .aqua); w.backgroundColor = NSColor(cgColor: Brand.paper); w.isReleasedWhenClosed = false; w.delegate = self
            w.contentView = NSHostingView(rootView: Panel(m: model, models: App.models))
            w.center(); window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil); window?.orderFrontRegardless()
        NSApp.activate()
    }
    func windowWillClose(_ n: Notification) { NSApp.setActivationPolicy(.accessory) }
    // macOS sends "reopen" also when a program opens Tayyar in the background (Siri's app service, `open -g`).
    // Only an open by the user makes Tayyar the active app, so only then the window comes to the front.
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            guard NSApp.isActive else { Log.write("reopen in the background: window stays closed"); return }
            self.showWindow(self.model.ready ? "History" : "Setup")
        }
        return false
    }

    // MARK: typed requests

    @objc func typeInstead() {
        if !typeBox.isOpen { brain.keyDown() }       // read the window before the card opens
        typeBox.toggle()
    }
    func typed(_ t: String) {
        lastText = t
        if talk.isOpen { talk.take(t, typed: true); return }
        brain.typed = true
        hud.take(t)
        brain.final(t)
    }
    /// A password field has the keys. Then a tap is only a Shift for a capital letter, and no letter may come to Tayyar.
    var secure: Bool { IsSecureEventInputEnabled() }

    /// A tap on the talk key: talk, or start to type. While a task runs the keys belong to the task, so then you only talk.
    func tapped() {
        tapMode = true
        guard listening, !brain.running, !secure else { return }
        hud.canType = true; if lastText.isEmpty { hud.listen("") }
        firstKey.arm { [weak self] c in
            guard let self else { return }
            if self.typeBox.isOpen { self.typeBox.add(c); return }      // a fast second letter was already on its way
            guard self.listening else { return }
            // The card takes the keys first, so the letters that follow never reach the app behind it.
            self.typeBox.open(c)
            self.listener.cancel(); self.endListening()
            self.hud.hide()
        }
    }
    /// Everything that belongs to listening is switched off.
    func endListening() {
        listening = false; pauseTimer?.invalidate(); icon()
        magic.penEnabled(false); firstKey.disarm(); hud.canType = false
    }

    func speak(_ s: String) {
        voice.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: s)
        let arabic = s.unicodeScalars.contains { (0x600...0x6FF).contains($0.value) }
        u.voice = AVSpeechSynthesisVoice(language: arabic ? "ar-001" : "en-US")
        voice.speak(u)
    }

    // MARK: talk

    // Talk key: hold to talk, or tap to start and stop on silence. Ignored when used with another key.
    var chord = false
    var armTimer: Timer?
    var talkLabel: String { TalkKey(cfg.talkKey)?.label ?? "right ⌘" }
    var keyAt = Date()
    var stopTap = false

    func talkKey(_ down: Bool) {
        if down {
            chord = false; keyAt = Date()
            if talk.isOpen || runner.asking { return }              // it listens already
            if listening && tapMode { stopTap = true; return }
            stopTap = false
            pressAt = Date(); tapMode = false
            armTimer?.invalidate()
            if cfg.talkArmMs <= 0 { startListening(); return }
            brain.keyDown()                               // read the screen during the arm time
            armTimer = Timer.scheduledTimer(withTimeInterval: cfg.talkArmMs / 1000, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.esc.talkDown, !self.chord, !self.listening else { return }
                    self.startListening(warm: false)
                }
            }
        } else {
            if talk.isOpen || runner.asking {
                // A tap says yes or closes. After a longer press the request is over now, with no wait for the silence.
                if chord { return }
                if Date().timeIntervalSince(keyAt) < 0.3 { tapTalk(at: keyAt) } else { talk.cut(quiet: false) }
                return
            }
            if let t = armTimer, t.isValid {              // let go before the arm time: a tap, unless it was a chord
                t.invalidate()
                if !chord && !secure && Date().timeIntervalSince(keyAt) < 0.3 { if cfg.stayOpen { tapTalk(at: keyAt) } else { startListening(warm: false); tapped() } }
                return
            }
            if stopTap { stopTap = false; stopListening(); return }
            if chord { cancelChord(); return }
            if Date().timeIntervalSince(keyAt) < 0.3 { if secure { cancelChord() } else if cfg.stayOpen { listener.cancel(); endListening(); tapTalk(at: keyAt) } else { tapped() } } else { stopListening() }
        }
    }

    /// The talk key was used with another key, so it was not a talk press.
    func cancelChord() {
        guard listening else { return }
        listener.cancel(); endListening(); brain.dropSpec()
        quietCard()
    }
    /// Nothing was said: the card goes away, or back to the work that is running.
    func quietCard() { if brain.running { hud.show("◆ Thinking", runner.heard) } else { hud.hide() } }

    func hotDown() {
        if talk.isOpen || runner.asking { tapTalk(at: Date()); return }
        if listening && tapMode { stopListening(); return }
        pressAt = Date(); tapMode = false
        startListening()
    }
    func hotUp() {
        guard listening else { return }
        if Date().timeIntervalSince(pressAt) < 0.35 { if secure { cancelChord() } else { tapped() } } else { stopListening() }
    }

    let launchedAt = Date()
    static func relaunch() {
        Log.write("restart: the microphone does not start")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path is an argument, not a part of the command.
        p.arguments = ["-c", "while kill -0 $2 2>/dev/null; do sleep 0.1; done; sleep 0.7; exec /usr/bin/open -g \"$1\"", "sh", Bundle.main.bundlePath, "\(getpid())"]
        do { try p.run() } catch { Log.write("restart failed: \(error.localizedDescription)"); return }
        NSApp.terminate(nil)
    }

    func startListening(warm: Bool = true) {
        brain.typed = false
        voice.stopSpeaking(at: .immediate)
        lastText = ""; lastChange = Date()
        listener.words = hints()
        do { try listener.start() } catch {
            let why = error as? Mic.Why
            Log.write("listen failed: \((error as? ToolFail)?.msg ?? "\(error)")")
            if case .failed = why, Date().timeIntervalSince(launchedAt) > 60, !brain.running {
                // Three tries did not help, so something in this process is stuck. A new start is the sure way out. Not twice in a minute.
                hud.show("✕ Microphone", "Restarting. Talk again in 5 seconds.", hideAfter: 5)
                after(1.2) { App.relaunch() }
                return
            }
            hud.show("✕ Microphone", (error as? ToolFail)?.msg ?? why?.words ?? "It did not start. Try again.", hideAfter: 5)
            if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { showWindow("Setup") }
            return
        }
        if warm { brain.keyDown() }
        magic.clearInk()
        magic.penEnabled(true)                // while you talk, you can draw on the screen to point
        listening = true; icon()
        Log.write("listen start \(Int(Date().timeIntervalSince(keyAt) * 1000)) ms after the key")
        hud.listen("")
        pauseTimer?.invalidate()
        pauseTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    /// Names on the screen, running apps and the user's own list help the recogniser.
    func hints() -> [String] {
        var out = cfg.words + ["Claude", "ChatGPT", "Gmail", "Tayyar"]
        out += NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        out += runner.snap.els.filter { $0.interactive && $0.label.count < 28 }.map(\.label)
        var seen = Set<String>()
        return out.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func stopListening() {
        guard listening else { return }
        endListening()
        hud.endListening()
        if listener.still { brain.pause(lastText, last: true) }      // the words are probably complete: start now, 0.1 to 0.2 s before the final text
        listener.stop()
    }

    func tick() {
        guard listening else { return }
        // The second listener writes in jumps, so there the voice says when he is quiet, and not the words. In a loud room the words do.
        let same = Date().timeIntervalSince(lastChange) * 1000, quiet = listener.quiet.map { same > 4000 ? same : min(same, $0 * 1000) } ?? same
        if quiet >= cfg.startAfterPauseMs, !lastText.isEmpty, listener.still { brain.pause(lastText) }
        if tapMode && !lastText.isEmpty && quiet >= cfg.tapSilenceMs { stopListening() }
        if tapMode && lastText.isEmpty && quiet >= 6000 { stopListening() }
    }

    func heard(_ t: String, final: Bool) {
        if t != lastText { lastText = t; lastChange = Date(); if !final { brain.partial(t) } }
        if final { brain.other = listener.arabic ? listener.first : nil }
        if !final { if listening { hud.listen(t) }; return }
        endListening()
        Log.write("final words: \(t.split(separator: " ").count)")
        if t.isEmpty { brain.dropSpec(); quietCard() } else { hud.listen(t); brain.final(t) }
        brain.other = nil
    }

    /// The user clicked or typed while Tayyar works: the Mac is theirs.
    func tookOver(_ how: String) {
        if typeBox.isOpen { return }                      // he types a request
        // In a countdown he reads the text. A click or a key means that he wants to change it, so nothing is sent.
        if runner.countdownActive, !listening { Log.write("the user took over in the countdown (\(how))"); runner.countdownStopped = true; return }
        guard brain.running, !listening, !runner.countdownActive, Date().timeIntervalSince(brain.wordsAt) > 0.4 else { return }
        Log.write("the user took over (\(how))")
        talk.clear()
        brain.stopAll()
        hud.show("■ You took over", "", hideAfter: 1.8)
    }

    func escPressed() {
        if runner.countdownActive { runner.countdownStopped = true; return }
        if typeBox.isOpen { return }                      // Esc closes the typing card first
        if talk.isOpen { talk.close("esc"); lastEsc = Date(); return }       // a second Esc stops the task too
        if Date().timeIntervalSince(lastEsc) < 0.7 {
            listener.cancel(); endListening(); voice.stopSpeaking(at: .immediate)
            brain.stopAll()
            lastEsc = .distantPast
        } else { lastEsc = Date() }
    }
}

// MARK: command line

/// A task that did not come from the app: the same rules for when it may act, and the user stops it with any key, a click, the talk key or Esc.
/// In the app only two Esc stop a task; here one is enough, because he did not start it.
@MainActor func giveStops(_ esc: EscWatch, _ b: Brain) {
    b.canAct = {
        guard AXIsProcessTrusted() else { return (false, "Allow Accessibility for Tayyar.") }
        guard esc.start() else { return (false, "The stop keys cannot start.") }
        return (true, "")
    }
    let stop = { (how: String) in MainActor.assumeIsolated {
        esc.took = true
        if b.runner.countdownActive { Log.write("the user stopped the countdown (\(how))"); b.runner.countdownStopped = true; return }
        Log.write("the user took over (\(how))"); b.stopAll(); b.hud.show("■ You took over", "", hideAfter: 1.8)
    } }
    esc.onEsc = { stop("esc") }; esc.onOtherKey = { stop("key") }; esc.onMouseDown = { stop("click") }; esc.onTalkKey = { if $0 { stop("talk key") } }
}

/// A brain with everything it needs, for tests.
@MainActor func makeBrain(_ cfg: Config, headless: Bool = false) -> Brain {
    let hud = HUD(stage: headless ? nil : Stage()), ex = Executor(cfg: cfg), r = ScreenReader()
    if headless { ex.fakeShots = true }
    return Brain(cfg: cfg, runner: Runner(exec: ex, reader: r, hud: hud), reader: r, hud: hud)
}

let args = CommandLine.arguments
if args.count > 3, args[1] == "--keyguard" { KeyGuard.main(pid: pid_t(args[2]) ?? 0, only: args[3] == "only") }
func option(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
if args.count > 1, args[1].hasPrefix("--") {
    #if !DEV
    // The test commands act or read without the card and the stop key, so only a test build has them (TAYYAR_DEV=1 ./build.sh).
    if !["--selftest", "--task", "--status"].contains(args[1]) || args.dropFirst(2).contains(where: { ["--into", "--win", "--shot", "--name"].contains($0) }) {
        print("usage: Tayyar [--task TEXT | --task - < FILE | --selftest | --status]"); exit(1)
    }
    #endif
    Log.echo = true
    Task { @MainActor in
        switch args[1] {
        case "--selftest": Log.echo = args.contains("-v"); exit(await SelfTest.run() ? 0 : 1)
        case "--plans": exit(await SelfTest.plans(option("--file") ?? "", model: option("--model"), effort: option("--effort"), show: args.contains("--show")) ? 0 : 1)
        case "--task", "--run":
            // --task: the whole task at once, for scripts and other agents. TEXT, or - for the standard input. Prints the answer. Ends with 0 done, 1 failed, 2 stopped by the user, 3 a question, 4 busy.
            // All stops are the same as for spoken words. --run is a test: act on typed words as if spoken. --dry: reads the screen, no clicks. The words arrive one by one.
            let whole = args[1] == "--task", t00 = Date()
            var given = args.count > 2 ? args[2] : ""
            if whole {
                Log.echo = false
                if given == "-" { given = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
                given = given.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !given.isEmpty, !given.hasPrefix("--") else { print("Tayyar --task \"the whole task\"  or  Tayyar --task - < task.txt"); exit(1) }
                guard ScreenLock.take() else { print("busy: \(ScreenLock.busy)"); exit(4) }
            }
            var cfg = Config.load()
            if args.contains("--dry") { cfg.dryRun = true }
            if let m = option("--model") { cfg.model = m }
            if args.contains("--no-early") { cfg.early = false }
            // --into PID --win ID: keys and pictures go only to that test window, and nothing shows on the screen.
            let into = option("--into").flatMap { pid_t($0) }
            let b = makeBrain(cfg, headless: into != nil)
            if let into, let w = option("--win").flatMap({ CGWindowID($0) }) {
                b.runner.exec.fakeShots = false; b.runner.exec.postTo = into; b.runner.exec.window = w
                if let s = option("--shot")?.split(separator: "x").compactMap({ Int($0) }), s.count == 2 { b.runner.exec.shotW = s[0]; b.runner.exec.shotH = s[1] }
                var s = Snapshot(); s.app = option("--name") ?? "Game"; s.title = s.app; s.pid = into; s.raw = "app \(s.app) | window \"\(s.app)\"\n(a game: it draws a picture, so there is no list)"
                b.runner.testScreen = s
            } else {
                let magic = Magic(stage: b.hud.stage!, hud: b.hud); b.runner.exec.magic = magic
                b.onRunning = { magic.working($0) }
                b.runner.holder.onChange = { magic.held($0.map { (prettyKeys($0.name), $0.until) }) }
            }
            if let i = option("--max"), let n = Int(i) { b.maxRounds = n }
            let esc = EscWatch(); esc.talk = TalkKey(cfg.talkKey) ?? esc.talk
            giveStops(esc, b)
            let may = b.canAct()
            guard may.0 else { print("failed: \(may.1)"); exit(1) }
            for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular { b.reader.wake(a) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if whole {
                var code: Int32 = 1, out = ""
                b.onDone = { _, reply, _, _, how in out = "\(how): \(reply)"; code = ["done": 0, "instant": 0, "stopped": 2, "ask": 3][how] ?? 1 }
                b.hud.brief = true; b.typed = true
                if esc.took { print("stopped: Stopped"); exit(2) }          // he pressed a key before it began
                b.keyDown(); b.hud.take(given); b.final(given)
                Log.write(String(format: "whole task: %d characters, given %.2f s after the start", given.count, Date().timeIntervalSince(t00)))
                try? await Task.sleep(nanoseconds: 50_000_000)
                await b.driver?.value
                while b.running { try? await Task.sleep(nanoseconds: 30_000_000) }
                b.runner.holder.letGo(nil)
                await b.runner.exec.pendingRestore?.task.value       // the clipboard comes back
                try? await Task.sleep(nanoseconds: 300_000_000)
                if out.isEmpty { (out, code) = b.runner.stopped || b.runner.countdownStopped || b.driver?.isCancelled == true ? ("stopped: Stopped", 2) : ("failed: It did not start.", 1) }
                print(out); exit(code)
            }
            for (k, say) in given.components(separatedBy: " || ").enumerated() {
                if k > 0 { try? await Task.sleep(nanoseconds: 1_200_000_000) }
                if esc.took { print("stopped: Stopped"); exit(2) }            // a key or a click ends all of it
                b.keyDown()
                let words = say.split(separator: " ").map(String.init)
                for i in 1...max(1, words.count) {
                    if esc.took { print("stopped: Stopped"); exit(2) }
                    let part = words.prefix(i).joined(separator: " ")
                    b.hud.listen(part)
                    if !args.contains("--no-early") { b.partial(part) }
                    try? await Task.sleep(nanoseconds: 260_000_000)
                }
                if !args.contains("--no-early") { b.pause(say); try? await Task.sleep(nanoseconds: 200_000_000) }
                if esc.took { print("stopped: Stopped"); exit(2) }
                b.final(say)
                try? await Task.sleep(nanoseconds: 50_000_000)
                await b.driver?.value
                while b.running { try? await Task.sleep(nanoseconds: 30_000_000) }
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        case "--steps":
            // Test without the model: Tayyar --steps "hold up; wait 0.5; hold left 0.3" --into PID --win ID [--pic OUT.jpg]. crash, hang and end are test words.
            let b = makeBrain(Config.load(), headless: true), x = b.runner.exec
            x.fakeShots = false; x.postTo = option("--into").flatMap { pid_t($0) }; x.window = option("--win").flatMap { CGWindowID($0) }
            for l in args[2].components(separatedBy: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if l == "crash" { kill(getpid(), SIGKILL) }
                if l == "hang" { Thread.sleep(forTimeInterval: 5); continue }
if l == "keep" { let d = b.runner.ownDraft; b.runner.kept = d; continue }
                if l == "back" { b.runner.ownDraft = b.runner.kept; continue }
                if l == "mine" { b.runner.ownEmailTrusted = true; defer { b.runner.ownEmailTrusted = false }; let t = Date(); let m = await b.runner.mineOnly(); print("only the user gets it: \(m), draft known: \(b.runner.ownDraft != nil), \(Int(Date().timeIntervalSince(t) * 1000)) ms"); continue }
                if l == "at" { let r = await b.runner.reader.recipients(pid: b.runner.front?.processIdentifier ?? 0); print("recipients: \(r.map { "\($0.count)" } ?? "not sure"), cursor in \(await b.runner.reader.focusName(pid: b.runner.front?.processIdentifier ?? 0))"); continue }
                if l == "end" { b.runner.holder.letGo(nil); continue }
                do { let t = Date(), r = try await b.runner.run(try Cmd.parse(l)); print("\(l): \(r) (\(Int(Date().timeIntervalSince(t) * 1000)) ms)") } catch { print("\(l): \((error as? ToolFail)?.msg ?? "\(error)")") }
            }
            if let o = option("--pic") { let t = Date(); let j = try? await x.glance(); print("picture \(Int(Date().timeIntervalSince(t) * 1000)) ms"); try? Data(base64Encoded: j ?? "")?.write(to: URL(fileURLWithPath: o)) }
            if args.contains("--stay") { try? await Task.sleep(nanoseconds: 14_000_000_000) }
            b.runner.holder.letGo(nil); try? await Task.sleep(nanoseconds: 100_000_000)
        case "--ax":
            // Speed of the screen reader on the front window. --list prints the listing.
            if let a = option("--app") { NSWorkspace.shared.runningApplications.filter { $0.localizedName == a }.forEach { _ = $0.activate() }; try? await Task.sleep(nanoseconds: 700_000_000) }
            let r = ScreenReader()
            if let f = NSWorkspace.shared.frontmostApplication { r.wake(f) }
            for _ in 0..<4 {
                let s = await r.snapshot()
                print("\(s.app): \(s.els.count) things, \(s.meaningful) with a name, \(s.below) out of view, cut=\(s.truncated) loading=\(s.loading), \(s.ms) ms, \(s.listing.count) characters")
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if args.contains("--all") {        // every open app, in the background: nothing moves on the screen
                for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular { r.wake(a) }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
                    let s = await r.snapshot(of: a)
                    print("  \(a.localizedName ?? "?"): \(s.els.count) things, \(s.els.filter(\.interactive).count) to press, \(s.below) out of view, cut=\(s.truncated), \(s.ms) ms, \(s.listing.count) characters  " + Dictionary(grouping: s.els, by: \.role).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
                }
            }
            if args.contains("--list") { print(await r.snapshot().listing) }
        case "--window":
            // The settings window as a picture, off the screen.
            let m = Model(Config()); m.pane = option("--pane") ?? "Setup"
            if args.contains("--ok") { m.mic = true; m.access = true; m.screen = true; m.signedIn = true }
            m.history = [Past(at: Date(), words: "Open Notes and write a list for the weekend", reply: "The list is in a new note.", seconds: 2.4, cost: 0.006, how: "done"), Past(at: Date(), words: "Scroll down", reply: "Scroll down", seconds: 0.02, cost: 0, how: "instant")]
            let w = NSWindow(contentRect: NSRect(origin: CGPoint(x: -3000, y: 0), size: Panel.size), styleMask: [.titled], backing: .buffered, defer: false)
            let v = NSHostingView(rootView: Panel(m: m, models: App.models)); w.appearance = NSAppearance(named: .aqua); w.contentView = v
            w.layoutIfNeeded(); try? await Task.sleep(nanoseconds: 500_000_000)
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2]))
        case "--others": let o = Others.now(); print("call: \(o.mic)  sound: \(o.sound)")
        case "--taptest":
            // The talk key of the real app, with a sound file as the microphone and a made-up Claude.
            let a = App(); a.test = true; a.applicationDidFinishLaunching(Notification(name: .init("x")))
            a.ear.file = URL(fileURLWithPath: args[2])
            a.runner.testScreen = SelfTest.screen([SelfTest.el(1, "button", "Compose")]); a.brain.canAct = { (true, "") }
            var asked: [String] = [], n = 0
            a.brain.transport = { d in
                let m = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["messages"] as? [[String: Any]] ?? []
                let c = m.last?["content"] as? [[String: Any]] ?? []; asked.append((c.last?["text"] as? String ?? "").replacingOccurrences(of: "The user says: ", with: ""))
                n += 1; let r = SelfTest.reply("key down\nsay \"Done.\"", id: "t\(n)")
                return AsyncThrowingStream { s in Task { for l in r { try? await Task.sleep(nanoseconds: 30_000_000); s.yield(l) }; s.finish() } }
            }
            func nap(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
            @MainActor func tap() async { a.talkKey(true); await nap(0.09); a.talkKey(false); await nap(0.05) }
            @MainActor func state(_ w: String) { print("\(w): open \(a.talk.isOpen), sound on \(a.ear.isOpen), old listener on \(a.listening), microphone \(Mic.shared.isOpen), card \(a.hud.state), requests \(asked)") }
            await nap(2); state("start"); await tap(); state("tap"); await nap(17.5); state("after five sentences")
            await tap(); await nap(0.3); state("second tap"); let k = asked.count; await nap(3); print("requests after the close: \(asked.count - k)")
            await tap(); await nap(1); state("open again"); a.escPressed(); await nap(0.2); state("Esc")
            await tap(); a.chord = true; await nap(0.3); state("open"); a.talkKey(true); a.chord = true; a.talkKey(false); state("Command+C leaves it open"); a.talk.close("test"); state("end")
        case "--judge": await OpenTalk.judge(args[2])
        case "--openmic":
            // Three seconds with the real microphone. No word is printed and no sound is kept.
            let e = OpenEar(locale: Config.load().locale); var levels = 0; e.onLevel = { _ in levels += 1 }; e.prepare()
            for _ in 0..<50 { do { try e.open(); break } catch { try? await Task.sleep(nanoseconds: 100_000_000) } }
            let old = Listener(locale: Config.load().locale); old.cancel()          // a late end of the other listener
            try? await Task.sleep(nanoseconds: 1_500_000_000); e.cut(); try? await Task.sleep(nanoseconds: 1_500_000_000)
            print("open: microphone \(Mic.shared.isOpen), \(Mic.shared.count) sounds, \(levels) levels"); e.close(); print("closed: microphone \(Mic.shared.isOpen)")
        case "--open": await OpenEar.test(args[2])
        case "--mictest": Log.echo = true; await Listener.micTest()
        case "--languages":
            print(await Listener.languages(["en-US", "en-GB", "ar-SA"]))
        case "--typebox":
            // The typing card as a picture. Tayyar --typebox OUT.png TEXT
            if let (i, _) = TypeBox().picture(args.count > 3 ? args[3] : "", app: NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app"), name: "Notes") { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2])) }
        case "--film": await Film.make(args[2], stills: option("--stills"), only: option("--only"))
        case "--stt": _ = await Listener.transcribeFile(args[2], locale: option("--locale") ?? "en-US", words: Config.load().words + ["Claude", "ChatGPT", "Gmail"])
        case "--ears": await Listener.earsTest(Array(args.dropFirst(2)))
        case "--status":
            print("sign-in: \(Auth().kind)")
            print("screen recording: \(CGPreflightScreenCaptureAccess())  accessibility: \(AXIsProcessTrusted())  microphone: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        default: print("usage: Tayyar [--selftest | --plans | --run TEXT [--dry] | --ax [--app NAME] | --stt FILE | --status]")
        }
        exit(0)
    }
    RunLoop.main.run()
} else {
    MainActor.assumeIsolated {
        // One copy only: a second one would act twice.
        let me = ProcessInfo.processInfo.processIdentifier
        if let other = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.suheil.tayyar").first(where: { $0.processIdentifier != me && $0.bundleURL == Bundle.main.bundleURL }) { other.activate(); exit(0) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = App()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
