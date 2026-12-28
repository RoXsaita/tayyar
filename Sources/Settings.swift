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

// MARK: the look of the window

private let paper = Color(cgColor: Brand.paper), cardC = Color(cgColor: Brand.card), ink = Color(cgColor: Brand.ink), red = Color(cgColor: Brand.red), soft = Color(cgColor: Brand.soft), hair = Color(cgColor: Brand.line)
private func type(_ s: CGFloat, _ bold: Bool = false) -> Font { Font(Brand.font(s, bold: bold) as CTFont) }

struct PlaneShape: Shape {
    var fold = false
    func path(in r: CGRect) -> Path { let p = Brand.plane(min(r.width, r.height)); return Path(fold ? p.fold : p.wings) }
}
/// The red tile with the plane, or with another sign.
private struct Sign: View {
    var name: String? = nil, size: CGFloat = 44, filled = true
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size > 30 ? 10 : 8).fill(filled ? red : cardC)
            if !filled { RoundedRectangle(cornerRadius: size > 30 ? 10 : 8).strokeBorder(ink, style: StrokeStyle(lineWidth: 1.5, dash: name == nil ? [4, 3] : [])) }
            if let name { Image(systemName: name).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(filled ? .white : ink) }
            else if filled { ZStack { PlaneShape().fill(.white); PlaneShape(fold: true).fill(.white.opacity(0.62)) }.frame(width: size * 0.62, height: size * 0.62) }
        }.frame(width: size, height: size)
    }
}
private struct Press: ButtonStyle {
    var main = true
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(type(14, true)).foregroundStyle(main ? .white : ink).padding(.horizontal, 16).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(main ? red : cardC)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(main ? .clear : ink, lineWidth: 1.5))
            .scaleEffect(c.isPressed ? 0.95 : 1).animation(.spring(duration: 0.18), value: c.isPressed)
    }
}
private extension View {
    func card(_ pad: CGFloat = 16) -> some View {
        padding(pad).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 12).fill(cardC)).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hair))
    }
}

private struct Check: View {
    let on: Bool, name: String, why: String, button: String, go: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            // A tick on a red tile, or an empty dashed tile: the shape tells the state.
            Sign(name: on ? "checkmark" : nil, size: 34, filled: on)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(type(15, true))
                Text(why).font(type(13)).foregroundStyle(soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if on { Text("Ready").font(type(13, true)) } else { Button(button, action: go).buttonStyle(Press()) }
        }.card(12)
    }
}

struct Panel: View {
    @ObservedObject var m: Model
    let models: [(String, String)]
    static let size = CGSize(width: 640, height: 640)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Sign()
                VStack(alignment: .leading, spacing: 0) {
                    Text("Tayyar").font(type(22, true))
                    Text(m.ready ? "Hold \(TalkKey(m.cfg.talkKey)?.label ?? "the talk key") and talk, or tap it to keep Tayyar open." : "Not ready yet").font(type(13)).foregroundStyle(soft)
                }
                Spacer()
            }.padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 14)
            HStack(spacing: 6) {
                ForEach(["Setup", "Settings", "History", "Help"], id: \.self) { p in
                    Button { withAnimation(.spring(duration: 0.25)) { m.pane = p } } label: {
                        Text(p).font(type(14, true)).foregroundStyle(m.pane == p ? .white : ink).frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(m.pane == p ? ink : .clear)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(4).background(RoundedRectangle(cornerRadius: 11).fill(Color(cgColor: Brand.rgb(0xE8E1D5)))).padding(.horizontal, 24)
            Group {
                switch m.pane {
                case "Settings": settings
                case "History": history
                case "Help": help
                default: setup
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: Panel.size.width, height: Panel.size.height).background(paper).foregroundStyle(ink).tint(red).environment(\.colorScheme, .light)
    }

    static func open(_ pane: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!) }

    var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(m.ready ? "Everything is switched on" : "Switch on these four things").font(type(19, true))
            Check(on: m.mic, name: "Microphone", why: "To hear you while you hold the key. Speech stays on this Mac.", button: "Allow") {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in m.refresh() } } } else { Panel.open("Privacy_Microphone") }
            }
            Check(on: m.access, name: "Accessibility", why: "To read what is in the window, click and type.", button: "Allow") {
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary); Panel.open("Privacy_Accessibility")
            }
            Check(on: m.screen, name: "Screen recording", why: "Only for apps that cannot be read as text. Needs one restart of Tayyar.", button: "Allow") {
                if !CGRequestScreenCaptureAccess() { Panel.open("Privacy_ScreenCapture") }
            }
            Check(on: m.signedIn, name: "Claude sign-in", why: "The ant sign-in on this Mac. Uses your Console credit.", button: "How") { m.pane = "Help" }
            Spacer()
            HStack {
                Toggle("Open Tayyar when I log in", isOn: Binding(get: { m.login }, set: { m.setLogin($0) })).font(type(14))
                Spacer()
                Button("Check again") { m.refresh() }.buttonStyle(Press(main: false))
            }
        }.padding(24)
    }

    private func row<V: View>(_ name: String, @ViewBuilder _ v: () -> V) -> some View {
        HStack { Text(name).font(type(14)); Spacer(minLength: 20); v() }
    }
    private func flip(_ name: String, _ b: Binding<Bool>) -> some View { row(name) { Toggle("", isOn: b).labelsHidden().toggleStyle(.switch).controlSize(.small) } }
    private func pick<T: Hashable>(_ name: String, _ b: Binding<T>, _ all: [(String, T)]) -> some View {
        row(name) { Picker("", selection: b) { ForEach(all, id: \.1) { Text($0.0).tag($0.1) } }.labelsHidden().fixedSize() }
    }

    var settings: some View {
        ScrollView {
            VStack(spacing: 12) {
                VStack(spacing: 11) {
                    pick("Talk key: hold it, or tap it", m.bind("talkKey", \.talkKey), [("Right Command ⌘", "right-command"), ("Right Shift ⇧", "right-shift"), ("Right Option ⌥", "right-option"), ("fn", "fn")])
                    Divider()
                    pick("Language I speak", m.bind("locale", \.locale), [("English (US)", "en-US"), ("English (UK)", "en-GB"), ("Arabic", "ar-SA")])
                    Divider()
                    pick("Model", m.bind("model", \.model), models)
                    Divider()
                    pick("Countdown before it sends or deletes", m.bind("countdownSeconds", \.countdownSeconds), [("2 seconds", 2.0), ("3 seconds", 3.0), ("5 seconds", 5.0)])
                }.card()
                VStack(spacing: 11) {
                    flip("A tap keeps Tayyar open", m.bind("stayOpen", \.stayOpen)); Divider()
                    flip("Start before I finish talking", m.bind("early", \.early)); Divider()
                    flip("Run simple commands without AI", m.bind("instant", \.instant)); Divider()
                    flip("Read answers aloud", m.bind("speak", \.speak)); Divider()
                    flip("Practice mode: no clicks or keys", m.bind("dryRun", \.dryRun))
                }.card()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Names I say often").font(type(14, true))
                    TextField("", text: Binding(get: { m.cfg.words.joined(separator: ", ") }, set: { m.set("words", \.words, $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }), prompt: Text("names, apps, places; put a comma between them"))
                        .textFieldStyle(.plain).font(type(14)).padding(9).background(RoundedRectangle(cornerRadius: 8).fill(.white)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(hair))
                    Text("Things Tayyar should know about me").font(type(14, true)).padding(.top, 4)
                    TextEditor(text: m.bind("about", \.about)).font(type(14)).scrollContentBackground(.hidden).padding(6).frame(height: 74)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.white)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(hair))
                }.card()
            }.padding(24)
        }
    }

    var history: some View {
        let tasks = m.history.filter { $0.how != "instant" }.map(\.seconds).sorted()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                figure("\(m.history.count)", "requests")
                figure(tasks.isEmpty ? "0 s" : String(format: "%.1f s", tasks[tasks.count / 2]), "middle time")
                figure("$" + String(format: "%.2f", m.history.reduce(0) { $0 + $1.cost }), "in total")
                Button("Clear") { m.history = []; m.saveHistory() }.buttonStyle(Press(main: false)).disabled(m.history.isEmpty)
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(m.history) { p in
                        HStack(alignment: .top, spacing: 12) {
                            Sign(name: ["done": "checkmark", "instant": "bolt.fill", "stopped": "stop.fill", "failed": "exclamationmark", "ask": "questionmark"][p.how] ?? "checkmark", size: 28, filled: p.how == "done" || p.how == "instant")
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.words).font(type(14, true))
                                Text(p.reply).font(type(13)).foregroundStyle(soft)
                            }.textSelection(.enabled)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(String(format: "%.1f s", p.seconds)).font(type(14, true)).monospacedDigit()
                                Text(p.at.formatted(date: .abbreviated, time: .shortened)).font(type(12)).foregroundStyle(soft)
                            }
                        }.card(12)
                    }
                }.padding(.bottom, 24)
            }
        }.padding(.horizontal, 24).padding(.top, 18)
    }
    private func figure(_ n: String, _ w: String) -> some View {
        VStack(alignment: .leading, spacing: -2) { Text(n).font(type(22, true)).monospacedDigit(); Text(w).font(type(12)).foregroundStyle(soft) }.card(12)
    }

    private func help(_ keys: String, _ what: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(keys).font(type(14, true)).padding(.horizontal, 9).padding(.vertical, 3).background(RoundedRectangle(cornerRadius: 7).fill(.white)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(ink, lineWidth: 1.5)).frame(width: 128, alignment: .leading)
            Text(what).font(type(14)).fixedSize(horizontal: false, vertical: true)
        }
    }

    var help: some View {
        let key = TalkKey(m.cfg.talkKey)?.label ?? "talk key"
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 11) {
                    help("Hold \(key)", "Say what you want, then let go.")
                    help("Tap \(key)", "Then talk, or just start to type. Both happen in the same card.")
                    help("⌃⌥⌘ T", "Opens the typing card directly. The up arrow brings back your last requests.")
                    help("esc esc", "Stops everything. A click or a key of yours also stops it.")
                    help("esc", "Stops one step during its countdown, before it sends or deletes.")
                }.card()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Good to know").font(type(15, true))
                    Text("Say more while it works to correct it. While you talk, draw a circle with the mouse around \"this\".").font(type(14))
                    Text("Try: “Scroll down” · “Open Notes and write a list for the weekend” · “Put Chrome on the left and Notes on the right” · “What does this page say?”").font(type(14))
                }.card()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Claude sign-in").font(type(15, true))
                    Text("Tayyar uses the ant sign-in on this Mac. If it ran out, type this in Terminal and approve it in the browser:").font(type(14))
                    Text("ant auth login").font(.system(size: 14, design: .monospaced)).textSelection(.enabled).padding(8).background(RoundedRectangle(cornerRadius: 8).fill(.white)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(hair))
                }.card()
                Text("Some ideas come from the open source projects Tandem, Glidepath, Freefall and jev-use (all MIT). The letters are IBM Plex Sans Arabic (SIL Open Font License).").font(type(12)).foregroundStyle(soft)
            }.padding(24)
        }
    }
}
