import SwiftUI
import AppKit
import AVFoundation
import ServiceManagement

struct Past: Codable, Identifiable { var id = UUID(); var at: Date; var words: String; var reply: String; var seconds: Double; var cost: Double; var how: String }

/// What the window shows. The app writes into it.
@MainActor final class Model: ObservableObject {
    @Published var cfg: Config
    @Published var mic = false
    @Published var access = false
    @Published var screen = false
    @Published var signedIn = false
    @Published var history: [Past] = []
    @Published var login = false
    @Published var pane = "Setup"
    var changed: ((Config) -> Void)?
    static let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Tayyar/history.json")

    init(_ c: Config) {
        cfg = c
        if let d = try? Data(contentsOf: Model.file), let h = try? JSONDecoder().decode([Past].self, from: d) { history = h }
        login = SMAppService.mainApp.status == .enabled
    }
    func add(_ p: Past) {
        history.insert(p, at: 0); if history.count > 200 { history.removeLast(history.count - 200) }
        saveHistory()
    }
    func saveHistory() {
        try? FileManager.default.createDirectory(at: Model.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(history) { try? d.write(to: Model.file, options: [.atomic, .completeFileProtection]) }
    }
    func refresh() {
        mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        access = AXIsProcessTrusted()
        screen = CGPreflightScreenCaptureAccess()
        Task.detached { let ok = Auth().antSignedIn(); await MainActor.run { self.signedIn = ok } }
    }
    var ready: Bool { mic && access && screen && signedIn }

    func set<T>(_ k: String, _ p: WritableKeyPath<Config, T>, _ v: T) {
        cfg[keyPath: p] = v
        Config.save(key: k, value: v)
        changed?(cfg)
    }
    func bind<T>(_ k: String, _ p: WritableKeyPath<Config, T>) -> Binding<T> {
        Binding(get: { self.cfg[keyPath: p] }, set: { self.set(k, p, $0) })
    }
    func setLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { Log.write("login item: \(error.localizedDescription)") }
        login = SMAppService.mainApp.status == .enabled
    }
}

private struct Check: View {
    let on: Bool, name: String, why: String, button: String, go: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            // A tick in a full circle or an empty dashed circle: the shape tells the state.
            ZStack {
                if on { Circle().fill(Color.primary); Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Color(nsColor: .windowBackgroundColor)) }
                else { Circle().strokeBorder(Color.primary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])) }
            }.frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(why).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if on { Text("Ready").foregroundStyle(.secondary) } else { Button(button, action: go) }
        }.padding(.vertical, 6)
    }
}

struct Panel: View {
    @ObservedObject var m: Model
    let models: [(String, String)]

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $m.pane) { ForEach(["Setup", "Settings", "History", "Help"], id: \.self) { Text($0) } }
                .pickerStyle(.segmented).labelsHidden().padding(14)
            Divider()
            Group {
                switch m.pane {
                case "Settings": settings
                case "History": history
                case "Help": help
                default: setup
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }.frame(width: 600, height: 560)
    }

    static func open(_ pane: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!) }

    var setup: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(m.ready ? "Tayyar is ready" : "Four things to switch on").font(.title2.bold())
            Text(m.ready ? "Hold \(TalkKey(m.cfg.talkKey)?.label ?? "the talk key") and talk." : "Press each button. macOS asks you once.").foregroundStyle(.secondary).padding(.bottom, 10)
            Check(on: m.mic, name: "Microphone", why: "To hear you while you hold the key. Speech stays on this Mac.", button: "Allow") {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in m.refresh() } } } else { Panel.open("Privacy_Microphone") }
            }
            Divider()
            Check(on: m.access, name: "Accessibility", why: "To read what is in the window, click and type.", button: "Allow") {
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary); Panel.open("Privacy_Accessibility")
            }
            Divider()
            Check(on: m.screen, name: "Screen recording", why: "Only for apps that cannot be read as text. Needs one restart of Tayyar.", button: "Allow") {
                if !CGRequestScreenCaptureAccess() { Panel.open("Privacy_ScreenCapture") }
            }
            Divider()
            Check(on: m.signedIn, name: "Claude sign-in", why: "The ant sign-in on this Mac. Uses your Console credit.", button: "How") { m.pane = "Help" }
            Spacer()
            HStack {
                Toggle("Open Tayyar when I log in", isOn: Binding(get: { m.login }, set: { m.setLogin($0) }))
                Spacer()
                Button("Check again") { m.refresh() }
            }
        }.padding(24)
    }

    var settings: some View {
        Form {
            Picker("Talk key (hold or tap)", selection: m.bind("talkKey", \.talkKey)) {
                Text("Right Shift ⇧").tag("right-shift"); Text("Right Option ⌥").tag("right-option"); Text("Right Command ⌘").tag("right-command"); Text("fn").tag("fn")
            }
            Picker("Model", selection: m.bind("model", \.model)) { ForEach(models, id: \.1) { Text($0.0).tag($0.1) } }
            Picker("Language I speak", selection: m.bind("locale", \.locale)) { Text("English (US)").tag("en-US"); Text("English (UK)").tag("en-GB"); Text("Arabic").tag("ar-SA") }
            Picker("Countdown before it sends or deletes", selection: m.bind("countdownSeconds", \.countdownSeconds)) { Text("2 seconds").tag(2.0); Text("3 seconds").tag(3.0); Text("5 seconds").tag(5.0) }
            Toggle("Read answers aloud", isOn: m.bind("speak", \.speak))
            Toggle("Start before I finish talking", isOn: m.bind("early", \.early))
            Toggle("Run simple commands without AI", isOn: m.bind("instant", \.instant))
            Toggle("Practice mode: no clicks or keys", isOn: m.bind("dryRun", \.dryRun))
            TextField("Names I say often", text: Binding(get: { m.cfg.words.joined(separator: ", ") }, set: { m.set("words", \.words, $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }), prompt: Text("names, apps, places; put a comma between them"))
            VStack(alignment: .leading) {
                Text("Things Tayyar should know about me")
                TextEditor(text: m.bind("about", \.about)).font(.body).frame(height: 70).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            }
        }.formStyle(.grouped)
    }

    var history: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                let tasks = m.history.filter { $0.how != "instant" }
                Text("\(m.history.count) requests, $\(String(format: "%.2f", m.history.reduce(0) { $0 + $1.cost })) in total" + (tasks.isEmpty ? "" : ", middle time \(String(format: "%.1f", tasks.map(\.seconds).sorted()[tasks.count / 2])) s")).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { m.history = []; m.saveHistory() }.disabled(m.history.isEmpty)
            }.padding(14)
            Divider()
            List(m.history) { p in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: ["done": "checkmark", "instant": "bolt", "stopped": "stop", "failed": "xmark", "ask": "questionmark"][p.how] ?? "checkmark").frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.words).fontWeight(.medium)
                        Text(p.reply).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(String(format: "%.1f s", p.seconds)).monospacedDigit()
                        Text(p.at.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 3)
            }
        }
    }

    var help: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("How to use it").font(.title2.bold())
                Text("• Hold \(TalkKey(m.cfg.talkKey)?.label ?? "the talk key"), say what you want, let go. Or tap it once and just talk.\n• Control + Option + Command + Space does the same.\n• Control + Option + Command + T opens a box to type instead.\n• Say more while it works to correct it.\n• Press Esc twice to stop. A click or a key of yours also stops it.\n• Before it sends or deletes, you see a countdown. One Esc stops that step.\n• While you talk, draw a circle with the mouse around \"this\".")
                Text("Try").font(.headline)
                Text("“Scroll down” · “Next tab” · “Open Notes and write a list for the weekend” · “Put Chrome on the left and Notes on the right” · “What does this page say?” · “Ask Claude to check my calendar”")
                Text("Claude sign-in").font(.headline)
                Text("Tayyar uses the ant sign-in on this Mac. If it ran out, type this in Terminal and approve in the browser:")
                Text("ant auth login").font(.system(.body, design: .monospaced)).textSelection(.enabled).padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                Text("Thanks").font(.headline)
                Text("Some ideas come from the open source projects Tandem, Glidepath, Freefall and jev-use (all MIT).").foregroundStyle(.secondary)
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The box to type a request instead of talking.
@MainActor final class TypeBox: NSObject, NSTextFieldDelegate {
    var panel: KeyPanel?
    let field = NSTextField()
    var onSubmit: ((String) -> Void)?
    var before: NSRunningApplication?

    final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

    var toggleWillClose: Bool { panel?.isVisible == true }

    func toggle() {
        if let p = panel, p.isVisible { close(); return }
        before = NSWorkspace.shared.frontmostApplication
        let p = panel ?? {
            let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.appearance = NSAppearance(named: .vibrantDark)
            let v = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 60))
            v.wantsLayer = true; v.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.96).cgColor
            v.layer?.cornerRadius = 18; v.layer?.masksToBounds = true; v.layer?.borderWidth = 1; v.layer?.borderColor = NSColor(white: 1, alpha: 0.25).cgColor
            field.frame = NSRect(x: 22, y: 16, width: 576, height: 28)
            field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
            field.font = .systemFont(ofSize: 20); field.textColor = .white
            field.placeholderAttributedString = NSAttributedString(string: "What should Tayyar do?", attributes: [.foregroundColor: NSColor(white: 0.66, alpha: 1), .font: NSFont.systemFont(ofSize: 20)])
            field.delegate = self
            v.addSubview(field); p.contentView = v
            panel = p
            return p
        }()
        field.stringValue = ""
        if let s = NSScreen.main { p.setFrameOrigin(NSPoint(x: s.visibleFrame.midX - 310, y: s.visibleFrame.minY + s.visibleFrame.height * 0.62)) }
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
    }

    func close() { panel?.orderOut(nil) }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            let t = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            close()
            if !t.isEmpty { onSubmit?(t) }
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) { close(); return true }
        return false
    }
}
